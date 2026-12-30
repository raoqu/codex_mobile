import CryptoKit
import Security
import SwiftUI

final class Pinned: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
  let expected: String
  let progress: FileProgress?
  init(_ pin: String, progress: FileProgress? = nil) {
    expected = pin
    self.progress = progress
  }

  // Async downloads own their completion handler. Track their task directly
  // and keep the same certificate and redirect checks on the task delegate.
  func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
    guard let progress else { return }
    Task { @MainActor in progress.task = task }
  }

  func urlSession(
    _ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
      let trust = challenge.protectionSpace.serverTrust,
      let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let cert = chain.first,
      SHA256.hash(data: SecCertificateCopyData(cert) as Data).map({ String(format: "%02x", $0) })
        .joined() == expected
    else {
      completionHandler(.cancelAuthenticationChallenge, nil)
      return
    }
    SecTrustSetAnchorCertificates(trust, [cert] as CFArray)
    SecTrustSetAnchorCertificatesOnly(trust, true)
    SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, "codex-mobile.local" as CFString))
    guard SecTrustEvaluateWithError(trust, nil) else {
      completionHandler(.cancelAuthenticationChallenge, nil)
      return
    }
    completionHandler(.useCredential, URLCredential(trust: trust))
  }
  func urlSession(
    _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    self.urlSession(session, didReceive: challenge, completionHandler: completionHandler)
  }
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) { completionHandler(nil) }
}
@MainActor
final class Client: ObservableObject {
  @Published private(set) var hosts: [Pair] = []
  var pair: Pair? { hosts.first }
  @Published private(set) var data = Snapshot()
  @Published private(set) var online = false
  @Published private(set) var endpoint: String?
  var viaRelay: Bool { online && endpoint != nil && endpoint == pair?.relay }
  @Published private(set) var issue: String?
  @Published var alert: String?
  @Published private(set) var loadingHistory = false
  private var stream: Task<Void, Never>?
  private var session: URLSession?
  private var tunnel: Tunnel?
  private var history = HistoryCache()
  private let viewedFiles = ViewedFileCache()
  private var completionHistory = CompletionHistory()
  @Published private(set) var sessions = SessionLists()
  @Published private(set) var replaying = false
  var canLoadMore: Bool { data.older && limit < 500 }
  private var limit = 20
  private var managingQueue = false
  private var foreground = true
  #if !SHARE_EXTENSION
    private var notifications = CompletionTracker()
    private var delivery: Task<Void, Never>?
    private let reception = ResultReception()
    private var visits = ChatVisits()
    private var cachePlan: CachePlan?
    private var cacheVisible = Set<String>()
    private var cacheTask: Task<Void, Never>?
    private var refreshingInBackground = false
    private var retryProtectedData = false
  #endif
  private var preferSharedRelay = false
  private var discovering = Set<String>()
  private var resolvingShares = Set<String>()
  @Published private(set) var shareProjectID: String?
  @Published private(set) var shareTemplates = [ShareTemplate]()
  private var shareProjects = [String: Project]()
  // Missing preference follows recent projects. An empty value disables sharing.
  @Published private(set) var sharePreference: String?
  private let sharing: Bool

  // A temporary client only probes another paired host’s catalog.
  init(sharing pair: Pair) {
    sharing = true
    hosts = [pair]
  }

  func sendShare(
    _ input: IncomingShare, prompt: String, id: String, files: [DraftFile],
    progress: @escaping (FileProgress) -> Void
  ) async throws -> String {
    let target = input.destination
    guard !sharing, pair?.fileCacheID == target.pair.fileCacheID else {
      throw Failure("分享主机已更改，请重新分享。")
    }
    progress(FileProgress("正在连接 Mac"))
    if !online || replaying { await refresh() }
    try Task.checkCancellation()
    guard online, !replaying else { throw Failure(issue ?? "暂时无法连接主机，请稍后重试。") }
    guard pair?.fileCacheID == target.pair.fileCacheID,
      let project = data.projects.first(where: { $0.id == target.project.id }),
      project.readOnly != true, try input.isCurrent()
    else { throw Failure("分享设置已更改或项目不可用，请重新分享。") }
    if project.desktop == true, let issue = data.syncIssue { throw Failure(issue) }
    if files.isEmpty { progress(FileProgress("正在发送")) }
    let result = try await create(
      project: project.id, prompt: prompt, id: id, files: files, progress: progress)
    guard result.queued else { throw Failure("主机未确认任务，请在应用中检查会话。") }
    return result.chat
  }

  private func withShareConnection<T>(_ action: () async throws -> T) async throws -> T {
    connect()
    defer {
      stream?.cancel()
      tunnel?.stop()
      session?.invalidateAndCancel()
    }
    await refresh()
    guard online else { throw Failure(issue ?? "暂时无法连接主机，请稍后重试") }
    return try await action()
  }

  func templateCatalog(for host: Pair) async throws -> Snapshot {
    guard !sharing, hosts.contains(host) else { throw Failure("主机已更改，请重新选择。") }
    if host == pair && online { return data }
    let probe = Client(sharing: host)
    let catalog = try await probe.withShareConnection { probe.data }
    try Task.checkCancellation()
    guard hosts.contains(host) else { throw Failure("主机已更改，请重新选择。") }
    let preference = UserDefaults.standard.string(
      forKey: ShareDestination.preference(for: host.pin))
    try publishShareProject(preference: preference, for: host, from: catalog)
    return catalog
  }

  // Reuse the menu we already read at startup and when switching hosts.
  private func applyShareMenu(_ menu: ShareMenu) {
    if shareTemplates != menu.templates { shareTemplates = menu.templates }
    shareProjects = Dictionary(
      uniqueKeysWithValues: menu.defaults.map { ($0.pair.pin, $0.project) })
  }

  func controlDraftTarget(for host: Pair) -> ControlDraftTarget {
    let recent = UserDefaults.standard.string(forKey: ShareDestination.recent(for: host.pin))
    let current = data.shareProject(preference: sharePreference, recent: recent)
    return ControlDraftTarget(
      preference: sharePreference, recent: recent,
      cached: current ?? shareProjects[host.pin])
  }

  private func updateShareMenu(_ edit: (inout ShareMenu) -> Void) throws {
    let previous = try ShareMenu.read()
    var menu = previous
    edit(&menu)
    if menu != previous { try menu.save() }
    applyShareMenu(menu)
  }

  func saveShareTemplates(_ templates: [ShareTemplate]) throws {
    guard !sharing, try Vault.read() == hosts else { throw Failure("主机列表已更改，请重新打开应用。") }
    try updateShareMenu { menu in
      menu.templates = templates
      if online, let pair { menu.refreshTemplates(for: pair.pin, from: data) }
      menu.sync(hosts)
    }
  }

  func chooseShareProject(_ project: Project?, automatic: Bool = false) throws {
    guard !sharing, let pair else { throw Failure("请先连接主机") }
    let preference = automatic ? nil : (project?.id ?? "")
    try publishShareProject(preference: preference, for: pair, from: data)
    UserDefaults.standard.set(preference, forKey: ShareDestination.preference(for: pair.pin))
    sharePreference = preference
  }

  private func publishShareProject(preference: String?, for host: Pair, from catalog: Snapshot)
    throws
  {
    let recentKey = ShareDestination.recent(for: host.pin)
    let recent = UserDefaults.standard.string(forKey: recentKey)
    let project = catalog.shareProject(preference: preference, recent: recent)
    try updateShareMenu { menu in
      if preference != "" { menu.refreshTemplates(for: host.pin, from: catalog) }
      menu.sync(hosts, updating: host.pin, project: project, enabled: preference != "")
    }
    if preference == nil, recent == nil, let project {
      // Keep the initial choice stable across catalog reordering and reconnects.
      UserDefaults.standard.set(project.id, forKey: recentKey)
    }
    if host == pair { shareProjectID = project?.id }
  }

  // Upgrades and bulk pairing can leave inactive hosts without a cached
  // destination. Read just the first catalog frame, without switching the app.
  private func discoverShareProjects() {
    guard hosts.count > 1 else { return }
    for host in hosts.dropFirst() where shareProjects[host.pin] == nil {
      let key = ShareDestination.preference(for: host.pin)
      guard UserDefaults.standard.string(forKey: key) != "",
        resolvingShares.insert(host.pin).inserted
      else { continue }
      Task {
        defer { resolvingShares.remove(host.pin) }
        let probe = Client(sharing: host)
        guard let catalog = try? await probe.withShareConnection({ probe.data }),
          foreground,
          hosts.dropFirst().contains(where: { $0.pin == host.pin && $0.token == host.token }),
          let current = try? ShareMenu.read().defaults,
          !current.contains(where: { $0.id == host.pin })
        else { return }
        let preference = UserDefaults.standard.string(forKey: key)
        do {
          try publishShareProject(preference: preference, for: host, from: catalog)
        } catch { alert = error.localizedDescription }
      }
    }
  }

  func openedProject(_ id: String) {
    guard !sharing, let pair,
      let project = data.projects.first(where: { $0.id == id && $0.readOnly != true }),
      project.desktop != true || data.syncIssue == nil
    else { return }
    UserDefaults.standard.set(id, forKey: ShareDestination.recent(for: pair.pin))
    if sharePreference == nil && shareProjectID != id { syncShareProject() }
  }

  private func syncShareProject() {
    guard !sharing, let pair else { return }
    do {
      try publishShareProject(preference: sharePreference, for: pair, from: data)
    } catch { alert = error.localizedDescription }
  }

  init() {
    sharing = false
    #if !SHARE_EXTENSION
      foreground = UIApplication.shared.applicationState != .background
      BackgroundReception.shared.reportIfRequested()
    #endif
    do {
      let saved = try Vault.read()
      hosts = saved
      applyShareMenu(try ShareMenu.read())
      pruneFiles()
      #if targetEnvironment(simulator)
        // Simulator deployments replace their isolated fixture list.
        let file = URL.documentsDirectory.appending(path: "pair.json")
        if FileManager.default.fileExists(atPath: file.path) {
          defer { try? FileManager.default.removeItem(at: file) }
          try switchTo(Vault.decode(Data(contentsOf: file)))
          return
        }
      #else
        // Only a paired developer Mac can stage a file and request this launch.
        if ProcessInfo.processInfo.arguments.contains("--import-hosts") {
          let file = URL.cachesDirectory.appending(path: "codex-hosts.json")
          defer { try? FileManager.default.removeItem(at: file) }
          try addHosts(Vault.decode(Data(contentsOf: file)))
          return
        }
      #endif
    } catch {
      #if !SHARE_EXTENSION
        if !foreground {
          retryProtectedData = true
          return
        }
      #endif
      alert = error.localizedDescription
    }
    connect()
    if ProcessInfo.processInfo.arguments.contains("--verify-relays") {
      Task { await verifyRelays() }
    }
  }

  // A paired development Mac can request a read-only check after upgrading.
  // Verify the saved identities over WSS even when the LAN is working.
  private func verifyRelays() async {
    let receipt = URL.cachesDirectory.appending(path: "codex-relay-check.json")
    try? FileManager.default.removeItem(at: receipt)
    guard let saved = try? Vault.read() else { return }
    var passed = 0
    for p in saved {
      guard let route = p.relay, route.hasPrefix("wss://") else { continue }
      do {
        let tunnel = try Tunnel(route: route, token: p.token)
        let test = URLSession(
          configuration: .ephemeral, delegate: Pinned(p.pin), delegateQueue: nil)
        defer {
          test.invalidateAndCancel()
          tunnel.stop()
        }
        let local = try await tunnel.start()
        guard let url = URL(string: local + "/v1/stream?delta=1") else { continue }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue("Bearer " + p.token, forHTTPHeaderField: "Authorization")
        let (bytes, response) = try await test.bytes(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { continue }
        for try await line in bytes.lines where line.hasPrefix("data: ") {
          _ = try JSONDecoder().decode(Snapshot.self, from: Data(line.dropFirst(6).utf8))
          passed += 1
          break
        }
      } catch { continue }
    }
    let totals = [
      "paired": saved.count,
      "checked": saved.filter { $0.relay?.hasPrefix("wss://") == true }.count,
      "passed": passed, "timestamp": Int(Date().timeIntervalSince1970),
    ]
    try? JSONEncoder().encode(totals).write(to: receipt, options: .atomic)
  }
  private func addHosts(_ added: [Pair]) throws {
    let pins = Set(added.map(\.pin))
    try switchTo(added + hosts.filter { !pins.contains($0.pin) })
  }
  func addHost(_ string: String) throws {
    let pairs = try Vault.decode(Data(string.utf8))
    guard pairs.count == 1 else { throw Failure("请一次添加一台主机") }
    try addHosts(pairs)
  }
  func activate(_ host: Pair) throws {
    try addHosts([host])
  }
  func cycleHost() throws {
    guard hosts.count > 1, let current = pair else { return }
    // Moving the next host to the front would alternate between just two hosts.
    try switchTo(Array(hosts.dropFirst()) + [current])
  }
  func forget(_ host: Pair) throws {
    try switchTo(hosts.filter { $0.pin != host.pin })
  }
  private func switchTo(_ list: [Pair]) throws {
    // Never overwrite a vault that could not be read at launch.
    guard try Vault.read() == hosts else { throw Failure("主机列表有变化，请重新打开应用") }
    let changed = list.first != pair
    try updateShareMenu { $0.sync(list) }
    try Vault.replace(list)
    #if !SHARE_EXTENSION
      for old in hosts where !list.contains(where: { $0.fileCacheID == old.fileCacheID }) {
        UserDefaults.standard.removeObject(forKey: ChatVisits.key(old.fileCacheID))
      }
    #endif
    for host in hosts where !list.contains(where: { $0.pin == host.pin }) {
      UserDefaults.standard.removeObject(forKey: host.groupFilterKey)
      UserDefaults.standard.removeObject(forKey: host.favoritesKey)
      UserDefaults.standard.removeObject(forKey: ShareDestination.preference(for: host.pin))
      UserDefaults.standard.removeObject(forKey: CompletionHistory.key(host.pin))
      #if !SHARE_EXTENSION
        PushDelivery.shared.forget(host)
        UserDefaults.standard.removeObject(forKey: CompletionTracker.key(host.pin))
      #endif
      UserDefaults.standard.removeObject(forKey: ShareDestination.recent(for: host.pin))
    }
    hosts = list
    pruneFiles()
    if changed || session == nil { connect() }
  }
  private func pruneFiles() {
    let paired = Set(hosts.map(\.fileCacheID))
    Task { await viewedFiles.retainHosts(paired) }
  }
  // Update only the route of an existing pair. Keep its credentials,
  // selection, any open conversation and the other hosts intact.
  private func learnRoute(_ raw: String, for p: Pair) {
    guard foreground, !sharing else { return }
    let route = raw.isEmpty ? nil : raw
    guard
      let index = hosts.firstIndex(where: {
        $0.pin == p.pin && $0.token == p.token && $0.url == p.url
      }),
      hosts[index].relay != route
    else { return }
    var updated = hosts
    updated[index].relay = route
    guard updated[index].valid else { return }
    do {
      guard try Vault.read() == hosts else { return }
      try Vault.replace(updated)
      hosts = updated
      try updateShareMenu { $0.sync(updated) }
    } catch {
      alert = error.localizedDescription
    }
  }
  // A 1.5 installation may never open its second host while still on LAN.
  // Bootstrap both without subscribing to inactive hosts' conversations.
  private func discoverRoutes() {
    for p in hosts where p.relay == nil && !discovering.contains(p.pin) {
      guard let url = URL(string: p.url + "/v1/relay") else { continue }
      discovering.insert(p.pin)
      Task {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        let discovery = URLSession(
          configuration: config, delegate: Pinned(p.pin), delegateQueue: nil)
        defer {
          discovery.invalidateAndCancel()
          discovering.remove(p.pin)
        }
        var request = URLRequest(url: url, timeoutInterval: 5)
        request.setValue("Bearer " + p.token, forHTTPHeaderField: "Authorization")
        guard let (bytes, response) = try? await discovery.data(for: request),
          (response as? HTTPURLResponse)?.statusCode == 200,
          let value = try? JSONDecoder().decode([String: String].self, from: bytes),
          let relay = value["relay"], !relay.isEmpty
        else { return }
        learnRoute(relay, for: p)
      }
    }
  }
  private func connect() {
    #if !SHARE_EXTENSION
      cancelCache()
      cancelDelivery()
      reception.finish()
    #endif
    stream?.cancel()
    tunnel?.stop()
    tunnel = nil
    session?.invalidateAndCancel()
    online = false
    endpoint = nil
    issue = nil
    session = nil
    loadingHistory = false
    data = Snapshot()
    preferSharedRelay = false
    managingQueue = false
    replaying = false
    history = HistoryCache()
    sessions = SessionLists()
    completionHistory = CompletionHistory()
    limit = 20
    shareProjectID = nil
    guard let p = pair, p.valid else { return }
    let cfg = URLSessionConfiguration.ephemeral
    cfg.timeoutIntervalForRequest = 45
    cfg.timeoutIntervalForResource = 86400
    cfg.urlCache = nil
    session = URLSession(configuration: cfg, delegate: Pinned(p.pin), delegateQueue: nil)
    guard !sharing else { return }
    completionHistory = CompletionHistory.load(p.pin)
    #if !SHARE_EXTENSION
      notifications = CompletionTracker.load(p.pin)
      visits = ChatVisits(
        saved: UserDefaults.standard.stringArray(forKey: ChatVisits.key(p.fileCacheID)) ?? [])
    #endif
    sharePreference = UserDefaults.standard.string(forKey: ShareDestination.preference(for: p.pin))
    guard foreground else { return }
    discoverRoutes()
    discoverShareProjects()
    watch()
  }
  #if !SHARE_EXTENSION
    // A system refresh can launch us before the keychain is accessible.
    // Keep the original when-unlocked protection and retry after unlock.
    private func restoreIfNeeded() {
      guard retryProtectedData else { return }
      do {
        let saved = try Vault.read()
        applyShareMenu(try ShareMenu.read())
        hosts = saved
        retryProtectedData = false
        pruneFiles()
        connect()
      } catch {
        if foreground { alert = error.localizedDescription }
      }
    }

    func visible(_ value: Bool) {
      foreground = value
      BackgroundReception.shared.check()
      if value {
        reception.foreground()
        if retryProtectedData {
          restoreIfNeeded()
          return
        }
        discoverRoutes()
        discoverShareProjects()
        watch()
      } else {
        if pair != nil { BackgroundReception.shared.schedule() }
        if !BackgroundReception.shared.available { cancelCache() }
        reception.background { [weak self] in
          self?.cancelDelivery()
          self?.cancelCache()
          self?.stream?.cancel()
          self?.online = false
        }
      }
    }

    private func submitted() {
      guard !sharing else { return }
      reception.submitted()
      #if !targetEnvironment(simulator)
        Task {
          let alerts = CompletionAlerts.shared
          if !alerts.allowed { await alerts.refresh() }
          if alerts.status == .notDetermined && foreground { await alerts.request() }
        }
      #endif
    }
  #endif
  func select(_ chat: String, queue: Bool = false, preferRelay: Bool = false) {
    if data.selected == chat && managingQueue == queue { return }
    #if !SHARE_EXTENSION
      if !sharing, !queue, !chat.isEmpty, let pair {
        visits.open(chat)
        UserDefaults.standard.set(visits.ids, forKey: ChatVisits.key(pair.fileCacheID))
      }
    #endif
    managingQueue = queue
    preferSharedRelay = preferRelay
    limit = history.select(chat, in: &data)
    replaying = !data.jobs.isEmpty
    loadingHistory = queue || (!chat.isEmpty && !replaying)
    watch()
  }
  func markAllRead() {
    guard let pair, !sharing, !sessions.unread.isEmpty else { return }
    completionHistory.markAllRead(sessions.unread)
    completionHistory.save(pair.pin)
    sessions = SessionLists(chats: data.chats, history: completionHistory)
  }

  func discardHistory() {
    #if !SHARE_EXTENSION
      cancelCache()
      reception.settle()
    #endif
    history = HistoryCache()
  }
  func more() {
    guard canLoadMore, !loadingHistory, !replaying, online else { return }
    loadingHistory = true
    limit += 20
    watch()
  }
  private func transport(_ route: String, token: String) async throws -> String {
    guard route.hasPrefix("wss://") else { return route }
    if let tunnel, tunnel.route == route, let local = tunnel.local { return local }
    tunnel?.stop()
    let connection = try Tunnel(route: route, token: token)
    tunnel = connection
    return try await connection.start()
  }
  private func reachable(_ base: String, session: URLSession) async -> Bool {
    guard let url = URL(string: base + "/health") else { return false }
    // Keep the short connect deadline separate from the long-lived SSE request.
    let request = URLRequest(url: url, timeoutInterval: base == tunnel?.local ? 8 : 2.5)
    guard let (_, response) = try? await session.data(for: request) else { return false }
    return (response as? HTTPURLResponse)?.statusCode == 200
  }
  func refresh() async {
    await withCheckedContinuation { done in
      watch { done.resume() }
    }
  }
  func watch(onRefresh: (() -> Void)? = nil) {
    stream?.cancel()
    var canReceive = foreground
    #if !SHARE_EXTENSION
      canReceive = canReceive || reception.receiving || refreshingInBackground
    #endif
    guard let session, canReceive else {
      onRefresh?()
      return
    }
    let key = data.selected
    let queue = managingQueue
    let path = "/v1/stream?chat=\(key)&limit=\(limit)&delta=1" + (queue ? "&queue=1" : "")
    stream = Task {
      var finish = onRefresh
      defer { finish?() }
      #if DEBUG && targetEnvironment(simulator)
        if !sharing, !online, pair?.relay == "https://127.0.0.1:18762",
          ProcessInfo.processInfo.arguments.contains("--slow-control")
        {
          try? await Task.sleep(for: .seconds(5))
        }
      #endif
      // The extension just established a working route. On a cellular
      // handoff, avoid another LAN timeout before opening the same chat.
      var next = online ? endpoint : (preferSharedRelay ? pair?.relay : nil)
      var triedAlternate = false
      var allowResume = !sharing
      while !Task.isCancelled, let pair, session === self.session {
        let base = next ?? pair.url
        do {
          let address = try await transport(base, token: pair.token)
          let suffix = allowResume ? "&resume=1" : ""
          guard !Task.isCancelled, let url = URL(string: address + path + suffix) else { return }
          var req = URLRequest(url: url)
          if allowResume {
            req.setValue(data.indexVersion, forHTTPHeaderField: "X-Codex-Index")
            req.setValue(data.resumeTokens, forHTTPHeaderField: "X-Codex-Jobs")
          }
          req.setValue("Bearer " + pair.token, forHTTPHeaderField: "Authorization")
          if !online, pair.relay != nil, !(await reachable(address, session: session)) {
            throw Failure("线路暂不可用")
          }
          try Task.checkCancellation()
          let (bytes, resp) = try await session.bytes(for: req)
          try Task.checkCancellation()
          if allowResume, (resp as? HTTPURLResponse)?.statusCode == 431 {
            allowResume = false
            continue
          }
          guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw Failure("主机拒绝连接，请检查配对信息")
          }
          if let route = http.value(forHTTPHeaderField: "X-Codex-Mobile-Relay") {
            learnRoute(route, for: pair)
          }
          var first = true
          for try await line in bytes.lines where line.hasPrefix("data: ") {
            try Task.checkCancellation()
            var snapshot = try JSONDecoder().decode(
              Snapshot.self, from: Data(line.dropFirst(6).utf8))
            guard session === self.session, key == data.selected, queue == managingQueue else {
              return
            }
            guard queue || snapshot.queueVersion == nil else { throw HistoryError.invalidDelta }
            let indexChanged = snapshot.reuseIndex != true
            try snapshot.merge(with: data, first: first, resumed: allowResume)
            // A failed desktop read is not evidence that the history was deleted.
            let stale =
              snapshot.syncIssue != nil && snapshot.order.isEmpty && !data.jobs.isEmpty
              && snapshot.chats.contains { $0.id == key }
            if stale {
              snapshot.jobs = data.jobs
              snapshot.order = data.order
              snapshot.versions = data.versions
              snapshot.older = data.older
            }
            let catalogChanged = first || indexChanged || data.syncIssue != snapshot.syncIssue
            let initial = first
            if !sharing && foreground && catalogChanged {
              let previous = completionHistory
              if !stale { completionHistory.update(snapshot, indexChanged: first || indexChanged) }
              if completionHistory != previous { completionHistory.save(pair.pin) }
              if first || indexChanged || completionHistory != previous {
                sessions = SessionLists(chats: snapshot.chats, history: completionHistory)
              }
            }
            preferSharedRelay = false
            first = false
            history.update(
              snapshot, limit: limit, indexChanged: indexChanged && snapshot.syncIssue == nil)
            if replaying != stale { replaying = stale }
            if loadingHistory { loadingHistory = false }
            let refreshProject =
              !online || data.projects != snapshot.projects
              || data.syncIssue != snapshot.syncIssue
            if !online {
              endpoint = base
              triedAlternate = false
              online = true
              issue = nil
              #if !SHARE_EXTENSION
                if foreground && !sharing && CompletionAlerts.shared.allowed {
                  PushDelivery.shared.sync(hosts)
                }
              #endif
            }
            if data != snapshot { data = snapshot }
            #if !SHARE_EXTENSION
              if !sharing, catalogChanged, snapshot.syncIssue == nil {
                let previous = notifications
                notifications.update(snapshot.chats)
                if notifications != previous { notifications.save(pair.pin) }
                cacheCatalog(pair, force: initial)
                deliverNotifications()
                reception.update(snapshot.chats)
                try Task.checkCancellation()
              } else if !sharing, snapshot.syncIssue != nil {
                cancelCache()
              } else if !sharing {
                // Retry a pending handoff after a transient page/notification error.
                deliverNotifications()
              }
            #endif
            if refreshProject && foreground { syncShareProject() }
            finish?()
            finish = nil
            if sharing { return }
          }
          throw Failure("主机断开，正在重连")
        } catch {
          if Task.isCancelled || session !== self.session { return }
          #if !SHARE_EXTENSION
            if !sharing { cancelCache() }
          #endif
          if allowResume && (error is HistoryError || error is DecodingError) {
            // Keep the last complete view while requesting a full legacy frame.
            allowResume = false
            continue
          }
          preferSharedRelay = false
          online = false
          endpoint = nil
          if base == tunnel?.route {
            tunnel?.stop()
            tunnel = nil
          }
          if !triedAlternate, let relay = self.pair?.relay {
            next = base == relay ? pair.url : relay
            triedAlternate = true
            continue
          }
          next = nil
          triedAlternate = false
          issue = pair.relay == nil ? error.localizedDescription : "直连和中继均不可用，请检查网络或主机状态"
          finish?()
          finish = nil
          try? await Task.sleep(for: .seconds(3))
        }
      }
    }
  }
  @discardableResult
  func perform(
    _ op: String, project: String = "", chat: String = "", job: String = "", text: String = "",
    id: String = "", queued: String = "", files: [DraftFile] = [],
    progress: ((FileProgress) -> Void)? = nil
  ) async throws -> String {
    let reply = try await post(
      [
        "op": op, "project": project, "chat": chat, "job": job, "text": text,
        "id": id.isEmpty ? UUID().uuidString : id, "queued": queued,
      ], files: files, progress: progress)
    #if !SHARE_EXTENSION
      if ["enqueue", "compact", "retry", "forkRetry"].contains(op) { submitted() }
    #endif
    return reply["id"] ?? ""
  }
  func create(
    project: String, prompt: String, id: String, files: [DraftFile] = [],
    progress: ((FileProgress) -> Void)? = nil
  ) async throws
    -> (chat: String, queued: Bool)
  {
    // Older hosts require a title and ignore prompt. Keep it within 256 bytes.
    let line = prompt.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    let title = String(line.unicodeScalars.prefix(60))
    let reply = try await post(
      [
        "op": "new", "project": project, "text": title, "prompt": prompt, "id": id,
      ], files: files, progress: progress)
    guard let chat = reply["id"], !chat.isEmpty else { throw Failure("未收到会话编号") }
    if let job = reply["job"], job != id { throw Failure("主机返回的任务编号不匹配") }
    #if !SHARE_EXTENSION
      if reply["job"] != nil { submitted() }
    #endif
    return (chat, reply["job"] != nil)
  }
  func answer(_ item: String, in job: Job, answers: [String: String]) async throws {
    _ = try await post(
      ["op": "answer", "chat": job.chat, "job": job.id, "request": item],
      files: [], answers: answers)
  }

  func updateQueue(
    _ op: String, job: Job, version: String, text: String = "", position: Int? = nil
  ) async throws {
    let changed = Failure("排队任务已变化，请核对最新列表后重试。")
    let before = data.queueVersion
    // A conversation has per-job versions, but no global queue order token.
    let editingHere =
      !managingQueue && op == "editQueued" && position == nil
      && !job.chat.isEmpty && data.selected == job.chat
    guard online, !replaying, editingHere || (managingQueue && before != nil),
      (position == nil ? data.versions?[job.id] : before) == version
    else { throw changed }
    _ = try await post(
      ["op": op, "chat": job.chat, "job": job.id, "version": version, "text": text],
      files: [], position: position)
    // Hold the optimistic order until the subscription catches up. The scheduler
    // may already have started one or more tasks after accepting the move.
    if position != nil && data.queueVersion == before {
      let updates = $data.combineLatest($online)
        .first { $0.queueVersion != before || !$1 }
        .timeout(.seconds(5), scheduler: RunLoop.main)
      for await _ in updates.values { break }
      if data.queueVersion == before { throw Failure("未能确认队列顺序，请刷新后核对。") }
    }
  }

  func moveQueued(_ move: QueueMove, chat: String) async throws {
    let changed = Failure("未能确认队列顺序，请核对主机返回的列表。")
    guard let origin = session else { throw changed }
    func matches(_ snapshot: Snapshot, _ order: [String]) -> Bool {
      snapshot.selected == chat
        && snapshot.jobs.lazy.filter(\.waiting).elementsEqual(order) {
          $0.status == "queued" && $0.id == $1
        }
    }
    var order = move.original
    guard online, !replaying, matches(data, order) else { throw changed }
    for index in move.steps {
      let previous = order
      try await perform("up", chat: chat, job: order[index])
      order.swapAt(index, index - 1)
      // "up" is relative. Wait for the actual swap before sending the next one.
      let updates = $data.combineLatest($online, $replaying)
        .first { snapshot, online, replaying in
          !online || replaying || !matches(snapshot, previous)
        }
        .timeout(.seconds(5), scheduler: RunLoop.main)
      for await _ in updates.values { break }
      guard origin === session, online, !replaying, matches(data, order) else { throw changed }
    }
  }

  func retry(_ job: Job, fork: Bool, progress: @escaping (FileProgress) -> Void) async throws
    -> String?
  {
    guard let key = job.retryID, let origin = session, data.selected == job.chat,
      !replaying, data.jobs.transcriptTurns.contains(job), !fork || job.retry == "fork"
    else { throw CancellationError() }
    if job.retry != nil {
      let chat = try await perform(
        fork ? "forkRetry" : "retry", chat: job.chat, job: job.id, id: key)
      guard !chat.isEmpty, (chat != job.chat) == fork else { throw Failure("请刷新后核对重试结果") }
      return fork ? chat : nil
    }
    // Compatibility with hosts that only support enqueue.
    let attachments = job.attachments ?? []
    var files: [DraftFile] = []
    if !attachments.isEmpty {
      files = try await DraftFile.batch(Array(attachments.enumerated())) { index, attachment in
        guard origin === session, data.selected == job.chat else { throw CancellationError() }
        guard let file = ChatFile(job: job, attachment: attachment, index: index) else {
          throw Failure("无法找回原附件「\(attachment.name)」，消息未重发。")
        }
        let original = try await download(file, preview: false, progress: progress)
        return try await Task.detached {
          let data = try Data(contentsOf: original.url)
          guard data.count == attachment.size, data.count <= DraftFile.maximumSize else {
            throw Failure("原附件「\(attachment.name)」不完整，消息未重发。")
          }
          return DraftFile(
            name: attachment.name, data: data, thumbnail: nil, isModelImage: attachment.image)
        }.value
      }
    }
    guard origin === session, data.selected == job.chat, online, !replaying,
      data.jobs.transcriptTurns.contains(job), !data.order.contains(key)
    else { throw CancellationError() }
    try await perform(
      "enqueue", chat: job.chat, text: job.prompt, id: key, files: files, progress: progress)
    return nil
  }

  func setAutoArchive(enabled: Bool, keep: Int) async throws {
    _ = try await post(
      ["op": "autoArchive"], files: [],
      autoArchive: ["enabled": enabled, "keep": keep])
  }

  @discardableResult
  func planAction(
    _ kind: String, project: String, id: String, version: Int = 0,
    ids: [String] = [], text: String = "", limit: Int = 5, base: String = "",
    template: ReviewTemplate? = nil, days: Int = 0, previous: String = ""
  ) async throws -> String {
    guard !replaying, data.plans != nil else { throw Failure("请等待主机同步计划") }
    var command: [String: Any] = [
      "kind": kind, "id": id, "version": version, "ids": ids, "text": text, "limit": limit,
      "base": base,
    ]
    if (kind == "scheduleTask" || kind == "unscheduleTask") && data.scheduledTasks == nil {
      throw Failure("定时普通任务需要 1.65 或更高版本的主机")
    }
    if days > 0 || template != nil {
      guard data.reviews != nil else { throw Failure("定时多阶段任务和多阶段模板需要 1.60 或更高版本的主机") }
      command["days"] = days
      command["previous"] = previous
      if let template {
        command["template"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(template))
      }
    }
    let result = try await post(["op": "plan", "project": project], files: [], plan: command)
    guard let resultID = result["id"], resultID == id else { throw Failure("计划编号不匹配") }
    return resultID
  }

  func fetchPlan(_ id: String) async throws -> ProjectPlan {
    guard online, let endpoint, let pair, let session,
      let base = endpoint.hasPrefix("wss://") ? tunnel?.local : endpoint,
      var parts = URLComponents(string: base + "/v1/plan")
    else { throw Failure("主机未连接") }
    parts.queryItems = [URLQueryItem(name: "id", value: id)]
    guard let url = parts.url else { throw Failure("地址无效") }
    var request = URLRequest(url: url, timeoutInterval: 22)
    request.setValue("Bearer " + pair.token, forHTTPHeaderField: "Authorization")
    let (bytes, response) = try await session.data(for: request)
    guard session === self.session else { throw CancellationError() }
    guard (response as? HTTPURLResponse)?.statusCode == 200 else {
      throw Failure(String(decoding: bytes, as: UTF8.self))
    }
    let detail = try JSONDecoder().decode(ProjectPlan.self, from: bytes)
    guard detail.id == id else { throw Failure("计划编号不匹配") }
    return detail
  }

  private func post(
    _ fields: [String: String], files: [DraftFile], progress: ((FileProgress) -> Void)? = nil,
    answers: [String: String]? = nil,
    autoArchive: [String: Any]? = nil, position: Int? = nil, plan: [String: Any]? = nil
  ) async throws -> [String: String] {
    // Never retry a POST on a second path. The first may already have arrived.
    guard online, let endpoint, let pair, let session,
      let address = endpoint.hasPrefix("wss://") ? tunnel?.local : endpoint,
      let url = URL(string: address + (files.isEmpty ? "/v1/action" : "/v1/action/attachments"))
    else {
      throw Failure("正在连接主机，请稍后重试")
    }
    var r = URLRequest(url: url, timeoutInterval: files.isEmpty ? 22 : 120)
    r.httpMethod = "POST"
    r.setValue("Bearer " + pair.token, forHTTPHeaderField: "Authorization")
    let (bytes, resp): (Data, URLResponse)
    if files.isEmpty {
      r.setValue("application/json", forHTTPHeaderField: "Content-Type")
      var payload: [String: Any] = fields
      payload["answers"] = answers
      payload["plan"] = plan
      payload["autoArchive"] = autoArchive
      payload["position"] = position
      r.httpBody = try JSONSerialization.data(withJSONObject: payload)
      (bytes, resp) = try await session.data(for: r)
    } else {
      progress?(FileProgress("正在准备附件"))
      let boundary = "Mobile-" + UUID().uuidString
      r.setValue("multipart/form-data; boundary=" + boundary, forHTTPHeaderField: "Content-Type")
      let body = try await Task.detached {
        try DraftFile.body(fields, files: files, boundary: boundary)
      }.value
      guard session === self.session else { throw CancellationError() }
      try Task.checkCancellation()
      let step = FileProgress("正在上传", .upload, total: body.count)
      progress?(step)
      (bytes, resp) = try await session.upload(
        for: r, from: body, delegate: Pinned(pair.pin, progress: step))
    }
    guard session === self.session else { throw CancellationError() }
    if !files.isEmpty, (resp as? HTTPURLResponse)?.statusCode == 404 {
      throw Failure("当前 Mac 主机不支持附件，请先升级主机。消息尚未发送。")
    }
    guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
      throw Failure(String(decoding: bytes, as: UTF8.self))
    }
    return try JSONDecoder().decode([String: String].self, from: bytes)
  }
  func receive(
    _ file: ChatFile, preview: Bool, reload: Bool = false,
    progress: @escaping (FileProgress) -> Void
  ) async throws -> ReceivedFile {
    guard let pair, let origin = session, !sharing else { throw Failure("请先连接主机") }
    let key = file.cacheKey(host: pair.fileCacheID)
    func checkAccess() throws {
      guard !Task.isCancelled, origin === session,
        data.chats.contains(where: { $0.id == file.chat })
      else { throw CancellationError() }
    }
    try checkAccess()
    if !reload {
      progress(FileProgress("正在读取文件"))
      let hit = await viewedFiles.read(key, preview: preview) { url, name, size in
        try ReceivedFile(
          source: url, name: name, length: Int64(size), preview: preview, cached: true)
      }
      try checkAccess()
      if let hit { return hit }
    }
    let result = try await download(file, preview: preview, progress: progress)
    try checkAccess()
    if !preview {
      await viewedFiles.store(result.url, for: key)
      try checkAccess()
    }
    return result
  }

  // Inline diagrams are temporary, like thumbnails. Never evict a file the
  // user opened or serve an ordinary cached HTML attachment as a script.
  func visualization(_ file: ChatFile, progress: @escaping (FileProgress) -> Void) async throws
    -> String
  {
    guard file.isVisualization, !sharing, let origin = session else { throw Failure("请先连接主机") }
    let received = try await download(file, preview: false, progress: progress)
    let html = try await Task.detached {
      guard let size = try received.url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
        size <= 1024 * 1024, let text = try? String(contentsOf: received.url, encoding: .utf8),
        text.contains(where: { !$0.isWhitespace })
      else { throw Failure("图表内容为空、编码有误或超过 1 MiB。") }
      return text
    }.value
    guard !Task.isCancelled, session === origin, data.chats.contains(where: { $0.id == file.chat })
    else { throw CancellationError() }
    return html
  }

  private func download(_ file: ChatFile, preview: Bool, progress: (FileProgress) -> Void)
    async throws -> ReceivedFile
  {
    guard online, let endpoint, let pair, let session,
      let address = endpoint.hasPrefix("wss://") ? tunnel?.local : endpoint,
      var parts = URLComponents(string: address + "/v1/file")
    else { throw Failure("正在连接主机，请稍后重试") }
    parts.queryItems = [
      URLQueryItem(name: "chat", value: file.chat), URLQueryItem(name: "job", value: file.job),
      URLQueryItem(name: "ref", value: file.ref),
      URLQueryItem(name: "preview", value: preview ? "1" : "0"),
    ]
    guard let url = parts.url else { throw Failure("文件链接无效") }
    var request = URLRequest(url: url, timeoutInterval: preview ? 30 : 180)
    request.setValue("Bearer " + pair.token, forHTTPHeaderField: "Authorization")
    try Task.checkCancellation()
    let step = FileProgress(preview ? "正在加载缩略图" : "正在下载", .download)
    progress(step)
    let (temp, response) = try await session.download(
      for: request, delegate: Pinned(pair.pin, progress: step))
    defer { try? FileManager.default.removeItem(at: temp) }
    guard session === self.session, !Task.isCancelled else { throw CancellationError() }
    guard let http = response as? HTTPURLResponse else { throw Failure("无法连接主机") }
    switch http.statusCode {
    case 200: break
    case 401: throw Failure("请重新配对主机")
    case 403:
      throw Failure("Mac 拒绝读取文件。请检查文件权限，并在 Mac「系统设置」→「隐私与安全性」→「文件与文件夹」中允许 host 访问对应目录后重试。")
    case 404:
      if file.isVisualization && http.value(forHTTPHeaderField: "X-Codex-Mobile-Visualize") == nil {
        throw Failure("请将 Mac 主机升级到 1.54 或更高版本，然后重试。")
      }
      if file.hasCitation && http.value(forHTTPHeaderField: "X-Codex-Mobile-File-Citations") == nil
      {
        throw Failure("Mac 未能提供文件。此类引用需要 1.28 或更新版本的 Mac 主机，请核对主机版本和原文件后重试。")
      }
      if file.name.lowercased().hasSuffix(".app") {
        throw Failure("Mac 上的 .app 是应用目录。请在主机上构建同名 .ipa，或直接打开 .ipa 链接。")
      }
      throw Failure("已连接 Mac，但找不到此文件或没有读取权限。请检查原文件和共享目录。")
    case 413: throw Failure(file.isVisualization ? "图表超过 1 MiB。" : "单个文件最多接收 128 MiB")
    default: throw Failure("主机无法提供此文件，请稍后重试")
    }
    progress(FileProgress("正在打开文件"))
    let result = try await Task.detached {
      try ReceivedFile(
        source: temp, name: preview ? "preview" : http.suggestedFilename ?? file.name,
        length: http.expectedContentLength, preview: preview, cached: false)
    }.value
    guard session === self.session, !Task.isCancelled else { throw CancellationError() }
    return result
  }
  func act(
    _ op: String, project: String = "", chat: String = "", job: String = "", text: String = ""
  ) {
    let origin = session
    Task {
      guard origin === session else { return }
      do { try await perform(op, project: project, chat: chat, job: job, text: text) } catch {
        guard origin === session else { return }
        alert = error.localizedDescription
      }
    }
  }
}

#if !SHARE_EXTENSION
  extension Client {
    private func cancelDelivery() {
      delivery?.cancel()
      delivery = nil
      reception.delivering = false
    }

    // Serialize handoff across rapid catalog updates. A canceled handoff
    // keeps the persisted windows for the next healthy sync of this host.
    func deliverNotifications() {
      let alerts = CompletionAlerts.shared
      if !sharing, let pair, PushDelivery.shared.registered.contains(pair.pin) {
        cancelDelivery()
        if notifications.discardPending() { notifications.save(pair.pin) }
        return
      }
      guard delivery == nil, !sharing, online, data.syncIssue == nil, let pair, let session,
        !notifications.next(merge: alerts.merge).isEmpty
      else { return }
      reception.delivering = true
      delivery = Task {
        defer {
          if !Task.isCancelled {
            delivery = nil
            reception.delivering = false
            reception.settle()
          }
        }
        await alerts.refresh()
        while !Task.isCancelled, session === self.session, online, data.syncIssue == nil {
          let merge = alerts.merge
          let windows = notifications.next(merge: merge)
          guard !windows.isEmpty else { return }
          var results: [String: [Completion]] = [:]
          if alerts.allowed {
            for window in windows {
              if merge {
                guard let jobs = await notificationJobs(window, pair: pair, session: session) else {
                  return
                }
                results[window.chat] = window.successes(in: jobs)
              } else if let last = window.results.last {
                results[window.chat] = [last]
              }
            }
            // New work may have arrived while counting earlier queue items.
            guard !Task.isCancelled, session === self.session, online, data.syncIssue == nil else {
              return
            }
            if merge != alerts.merge || windows != notifications.next(merge: merge) { continue }
            if let notice = CompletionNotice(pin: pair.pin, results: results, chats: data.chats),
              !(await alerts.send(notice))
            {
              return
            }
          }
          guard !Task.isCancelled, session === self.session else { return }
          notifications.acknowledge(windows, results: results)
          notifications.save(pair.pin)
        }
      }
    }

    // Count actual successful turns, not queue length (which can also
    // decrease on cancellation or steering). A page read never marks read.
    private func notificationJobs(
      _ window: CompletionWindow, pair: Pair, session: URLSession
    ) async -> [Job]? {
      let id = window.chat
      var depth = 20
      if let page = history.page(id), let last = window.results.last,
        data.chats.first(where: { $0.id == id })?.completion?.id == last.id,
        page.jobs.last.map({ $0.turn ?? $0.id }) == last.id,
        page.jobs.last?.status == "completed"
      {
        if !page.older || !window.needsOlder(page.jobs) || page.limit >= 500 { return page.jobs }
        depth = min(500, page.limit * 2)
      }
      while !Task.isCancelled, session === self.session, online, data.syncIssue == nil {
        guard let page = await readPage(id, depth: depth, session: session, pair: pair),
          let chat = page.chats.first(where: { $0.id == id }), !chat.active, chat.waiting == 0,
          chat == data.chats.first(where: { $0.id == id })
        else { return nil }
        if !page.older || !window.needsOlder(page.jobs) || depth >= 500 { return page.jobs }
        depth = min(500, depth * 2)
      }
      return nil
    }

    func backgroundSettingsChanged() {
      let settings = BackgroundReception.shared
      settings.check()
      if !settings.enabled || (!foreground && !settings.available) {
        cancelCache()
        if !CompletionAlerts.shared.allowed { reception.finish() }
      } else if foreground && online, let pair, data.syncIssue == nil {
        cacheCatalog(pair, force: true)
      }
    }

    private func cancelCache() {
      cacheTask?.cancel()
      cacheTask = nil
      cachePlan = nil
      reception.caching = false
    }

    // The system can grant a short refresh long after the live connection
    // stopped. Reuse its authenticated first frame without recording a visit.
    func refreshInBackground() async {
      let settings = BackgroundReception.shared
      settings.check()
      guard !foreground, settings.available, pair != nil || retryProtectedData else { return }
      settings.schedule()
      restoreIfNeeded()
      guard !retryProtectedData, pair != nil, !reception.receiving, !refreshingInBackground else {
        return
      }
      refreshingInBackground = true
      defer {
        refreshingInBackground = false
        if !foreground && !reception.receiving {
          stream?.cancel()
          cancelCache()
          online = false
        }
      }
      await withTaskCancellationHandler {
        await refresh()
        while !Task.isCancelled && !foreground, let worker = delivery ?? cacheTask {
          await worker.value
        }
      } onCancel: {
        Task { @MainActor in
          if self.refreshingInBackground && !self.foreground {
            self.cancelDelivery()
            self.stream?.cancel()
            self.cancelCache()
          }
        }
      }
    }

    private func cacheCatalog(_ pair: Pair, force: Bool) {
      guard !sharing, let session, data.syncIssue == nil else { return }
      let host = pair.fileCacheID
      let visible = Set(data.chats.map(\.id))
      let previous = visits
      visits.retain(visible)
      if previous != visits { UserDefaults.standard.set(visits.ids, forKey: ChatVisits.key(host)) }
      let plan = CachePlan(chats: data.chats, visits: visits)
      let changed = cachePlan != plan
      let prune = changed || cacheVisible != visible
      if prune { cacheVisible = visible }
      guard BackgroundReception.shared.enabled,
        foreground || BackgroundReception.shared.available,
        changed || (force && cacheTask == nil)
      else {
        if prune { Task { await viewedFiles.retainChats(visible, on: host, scope: plan.files) } }
        return
      }
      cacheTask?.cancel()
      cachePlan = plan
      reception.caching = true
      cacheTask = Task(priority: .utility) {
        defer {
          if !Task.isCancelled {
            cacheTask = nil
            reception.caching = false
            reception.settle()
          }
        }
        guard !Task.isCancelled, session === self.session else { return }
        await viewedFiles.retainChats(visible, on: host, scope: plan.files)
        // Finish reading message pages before transferring large originals.
        // A single worker bounds connection and disk pressure on the relay.
        var assets: [CacheAsset] = []
        for target in plan.pages {
          guard !Task.isCancelled, session === self.session, online else { return }
          guard let jobs = await cacheMessages(target, session: session, pair: pair),
            plan.files.images.contains(target.chat)
          else { continue }
          let pdfs = plan.files.pdfs.contains(target.chat)
          assets += await CacheAsset.scan(jobs, pdfs: pdfs)
        }
        for asset in assets {
          guard !Task.isCancelled, session === self.session, online else { return }
          let file = asset.file
          let key = file.cacheKey(host: host)
          guard !(await viewedFiles.contains(key, as: asset.kind)), !Task.isCancelled,
            let original = try? await download(file, preview: false, progress: { _ in }),
            session === self.session, data.chats.contains(where: { $0.id == file.chat }),
            original.matches(asset.kind)
          else { continue }
          await viewedFiles.store(original.url, for: key, as: asset.kind)
        }
      }
    }

    private func cacheMessages(_ target: CachePlan.Page, session: URLSession, pair: Pair) async
      -> [Job]?
    {
      let id = target.chat
      if data.selected == id { return !replaying && !loadingHistory ? data.jobs : nil }
      let stored = history.page(id)
      if !target.active, target.waiting == 0, let turn = target.turn, let stored,
        stored.jobs.last(where: { $0.status == "completed" }).map({ $0.turn ?? $0.id }) == turn,
        !stored.jobs.contains(where: {
          $0.status == "running" || $0.status == "desktop" || $0.waiting
        })
      {
        return stored.jobs
      }
      let depth = stored?.limit ?? 20
      guard
        let frame = await readPage(id, depth: depth, session: session, pair: pair, stored: stored),
        data.selected != id,
        let current = data.chats.first(where: { $0.id == id }),
        current.completion?.id == target.turn,
        frame.chats.first(where: { $0.id == id }) == current
      else { return nil }
      history.receive(frame, limit: depth, protecting: Set(visits.ids + [data.selected]))
      return frame.jobs
    }

    private func readPage(
      _ id: String, depth: Int, session: URLSession, pair: Pair, stored: HistoryCache.Page? = nil
    ) async -> Snapshot? {
      guard let endpoint, let base = endpoint.hasPrefix("wss://") ? tunnel?.local : endpoint,
        var parts = URLComponents(string: base + "/v1/stream")
      else { return nil }
      parts.queryItems = [
        URLQueryItem(name: "chat", value: id), URLQueryItem(name: "limit", value: String(depth)),
        URLQueryItem(name: "delta", value: "1"), URLQueryItem(name: "resume", value: "1"),
      ]
      guard let url = parts.url else { return nil }
      var request = URLRequest(url: url, timeoutInterval: 15)
      request.setValue("Bearer " + pair.token, forHTTPHeaderField: "Authorization")
      request.setValue(data.indexVersion, forHTTPHeaderField: "X-Codex-Index")
      var baseFrame = Snapshot(chats: data.chats, selected: id, indexVersion: data.indexVersion)
      if let stored {
        baseFrame.jobs = stored.jobs
        baseFrame.order = stored.jobs.map(\.id)
        baseFrame.versions = stored.versions
        request.setValue(baseFrame.resumeTokens, forHTTPHeaderField: "X-Codex-Jobs")
      }
      guard let frame = try? await Self.firstPage(session, request, baseFrame),
        !Task.isCancelled, session === self.session, data.syncIssue == nil
      else { return nil }
      return frame
    }

    private nonisolated static func firstPage(
      _ session: URLSession, _ request: URLRequest, _ base: Snapshot
    ) async throws -> Snapshot {
      try Task.checkCancellation()
      let (bytes, response) = try await session.bytes(for: request)
      defer { bytes.task.cancel() }
      guard (response as? HTTPURLResponse)?.statusCode == 200 else {
        throw HistoryError.invalidDelta
      }
      for try await line in bytes.lines where line.hasPrefix("data: ") {
        try Task.checkCancellation()
        var frame = try JSONDecoder().decode(Snapshot.self, from: Data(line.dropFirst(6).utf8))
        guard frame.queueVersion == nil, frame.syncIssue == nil else {
          throw HistoryError.invalidDelta
        }
        try frame.merge(with: base, first: true, resumed: true)
        return frame
      }
      throw HistoryError.invalidDelta
    }
  }
#endif
