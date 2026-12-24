import CryptoKit
import Security
import SwiftUI

struct Project: Codable, Identifiable, Equatable {
  let id, group, name, mode: String
  let sourceGroup: String?
  let desktop, readOnly: Bool?
}
struct Chat: Codable, Identifiable, Equatable {
  let id, project, title, mode, last: String
  let thread: String?
  let desktop, readOnly, busy, pinned: Bool?
  var active: Bool { running || busy == true }
  let running: Bool
  let waiting, compactions, used, window: Int
}
struct Item: Codable, Identifiable, Equatable {
  let id, kind, text: String
  let detail: String?
}
struct Job: Codable, Identifiable, Equatable {
  let id, chat, prompt, status: String
  let compact: Bool
  let created: Double
  let turn, summary, error: String?
  let items: [Item]?
}
struct Snapshot: Decodable, Equatable {
  var projects: [Project] = []
  var groups: [String]?
  var chats: [Chat] = []
  var jobs: [Job] = []
  var selected = ""
  var older = false
  var order: [String] = []
  var reuseIndex: Bool?
  var syncIssue: String?
}
struct Pair: Codable, Identifiable, Equatable {
  let url, pin, token: String
  let name: String?
  var id: String { pin }
  var label: String {
    if let name, !name.isEmpty { return name }
    return URL(string: url)?.host ?? url
  }
  var valid: Bool {
    guard let parts = URLComponents(string: url), parts.scheme == "https", parts.host != nil,
      parts.user == nil, parts.password == nil, parts.path.isEmpty,
      parts.query == nil, parts.fragment == nil
    else { return false }
    return [pin, token].allSatisfy { $0.count == 64 && $0.allSatisfy(\.isHexDigit) }
  }
}
enum Vault {
  static let query: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: "cc.raoqu.codex-mobile",
    kSecAttrAccount as String: "host.v1",
  ]
  // The first entry is the active host. Also accept the single pair saved by 1.2.
  static func decode(_ data: Data) throws -> [Pair] {
    let decoder = JSONDecoder()
    let pairs: [Pair]
    if let one = try? decoder.decode(Pair.self, from: data) {
      pairs = [one]
    } else if let list = try? decoder.decode([Pair].self, from: data) {
      pairs = list
    } else {
      throw Failure("无法识别配对信息")
    }
    guard !pairs.isEmpty, pairs.allSatisfy(\.valid), Set(pairs.map(\.pin)).count == pairs.count
    else {
      throw Failure("配对信息无效或包含重复主机")
    }
    return pairs
  }
  static func read() throws -> [Pair] {
    var q = query
    q[kSecReturnData as String] = true
    var value: CFTypeRef?
    let status = SecItemCopyMatching(q as CFDictionary, &value)
    if status == errSecItemNotFound { return [] }
    guard status == errSecSuccess, let data = value as? Data else {
      throw Failure("无法读取钥匙串，请解锁设备后重试")
    }
    return try decode(data)
  }
  static func replace(_ pairs: [Pair]) throws {
    if !pairs.isEmpty {
      var q = query
      let data = try JSONEncoder().encode(pairs)
      q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      q[kSecValueData as String] = data
      var status = SecItemAdd(q as CFDictionary, nil)
      if status == errSecDuplicateItem {
        status = SecItemUpdate(
          query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
      }
      guard status == errSecSuccess else { throw Failure("无法写入钥匙串") }
    } else {
      let status = SecItemDelete(query as CFDictionary)
      guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure("无法清除配对") }
    }
  }
}
struct Failure: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}
final class Pinned: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
  let expected: String
  init(_ pin: String) { expected = pin }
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
  @Published private(set) var issue: String?
  @Published var alert: String?
  @Published private(set) var loadingHistory = false
  private var stream: Task<Void, Never>?
  private var session: URLSession?
  private var selected = ""
  private var limit = 20
  private var foreground = true
  init() {
    do {
      let saved = try Vault.read()
      hosts = saved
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
    } catch { alert = error.localizedDescription }
    connect()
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
  func forget(_ host: Pair) throws {
    try switchTo(hosts.filter { $0.pin != host.pin })
  }
  private func switchTo(_ list: [Pair]) throws {
    // Never overwrite a vault that could not be read at launch.
    guard try Vault.read() == hosts else { throw Failure("主机列表有变化，请重新打开应用") }
    try Vault.replace(list)
    let changed = list.first != pair
    hosts = list
    if changed || session == nil { connect() }
  }
  private func connect() {
    stream?.cancel()
    session?.invalidateAndCancel()
    online = false
    issue = nil
    session = nil
    loadingHistory = false
    data = Snapshot()
    selected = ""
    limit = 20
    guard let p = pair, p.valid else { return }
    let cfg = URLSessionConfiguration.ephemeral
    cfg.timeoutIntervalForRequest = 45
    cfg.timeoutIntervalForResource = 86400
    cfg.urlCache = nil
    session = URLSession(configuration: cfg, delegate: Pinned(p.pin), delegateQueue: nil)
    watch()
  }
  func visible(_ value: Bool) {
    foreground = value
    if value {
      watch()
    } else {
      stream?.cancel()
      online = false
    }
  }
  func select(_ chat: String) {
    if selected == chat { return }
    selected = chat
    limit = 20
    loadingHistory = !chat.isEmpty
    data.jobs = []
    data.older = false
    watch()
  }
  func more() {
    loadingHistory = true
    limit += 20
    watch()
  }
  func watch() {
    stream?.cancel()
    guard let session, let pair, foreground else { return }
    let key = selected
    guard let url = URL(string: "\(pair.url)/v1/stream?chat=\(key)&limit=\(limit)&delta=1") else {
      return
    }
    var req = URLRequest(url: url)
    req.setValue("Bearer " + pair.token, forHTTPHeaderField: "Authorization")
    stream = Task {
      while !Task.isCancelled {
        do {
          let (bytes, resp) = try await session.bytes(for: req)
          guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            throw Failure("主机拒绝连接，请检查配对信息")
          }
          var jobs = [String: Job]()
          for try await line in bytes.lines where line.hasPrefix("data: ") {
            try Task.checkCancellation()
            var snapshot = try JSONDecoder().decode(
              Snapshot.self, from: Data(line.dropFirst(6).utf8))
            guard session === self.session, key == selected else { return }
            if snapshot.reuseIndex == true {
              snapshot.projects = data.projects
              snapshot.groups = data.groups
              snapshot.chats = data.chats
            }
            snapshot.reuseIndex = nil
            for job in snapshot.jobs { jobs[job.id] = job }
            snapshot.jobs = snapshot.order.compactMap { jobs[$0] }
            if snapshot.jobs.count != snapshot.order.count { throw Failure("历史记录有变化，正在重新同步") }
            if jobs.count > snapshot.jobs.count {
              let retained = Set(snapshot.order)
              jobs = jobs.filter { retained.contains($0.key) }
            }
            if loadingHistory { loadingHistory = false }
            if !online {
              online = true
              issue = nil
            }
            if data != snapshot { data = snapshot }
          }
          throw Failure("主机断开，正在重连")
        } catch {
          if Task.isCancelled { return }
          online = false
          issue = error.localizedDescription
          try? await Task.sleep(for: .seconds(3))
        }
      }
    }
  }
  @discardableResult
  func perform(
    _ op: String, project: String = "", chat: String = "", job: String = "", text: String = "",
    id: String = ""
  ) async throws -> String {
    guard let pair, let session, let url = URL(string: pair.url + "/v1/action") else {
      throw Failure("请先连接主机")
    }
    var r = URLRequest(url: url, timeoutInterval: 22)
    r.httpMethod = "POST"
    r.setValue("application/json", forHTTPHeaderField: "Content-Type")
    r.setValue("Bearer " + pair.token, forHTTPHeaderField: "Authorization")
    r.httpBody = try JSONEncoder().encode([
      "op": op, "project": project, "chat": chat, "job": job, "text": text,
      "id": id.isEmpty ? UUID().uuidString : id,
    ])
    let (bytes, resp) = try await session.data(for: r)
    guard session === self.session else { throw CancellationError() }
    guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
      throw Failure(String(decoding: bytes, as: UTF8.self))
    }
    return try JSONDecoder().decode([String: String].self, from: bytes)["id"] ?? ""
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
