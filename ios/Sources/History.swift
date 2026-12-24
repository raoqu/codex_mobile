import Foundation

struct Attachment: Codable, Equatable {
  let name: String
  let image: Bool
  let size: Int
  var ref: String?
  var batch: String?
  var sizeLabel: String { ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file) }
}

struct Project: Codable, Identifiable, Equatable {
  let id, group, name, mode: String
  let sourceGroup: String?
  let desktop, readOnly: Bool?
}
extension Snapshot {
  // An empty preference opts out. A missing or read-only destination must
  // never silently redirect a share to another project.
  func shareProject(preference: String?, recent: String?) -> Project? {
    if let id = preference ?? recent {
      guard !id.isEmpty else { return nil }
      return projects.first { $0.id == id && $0.readOnly != true }
    }
    guard syncIssue == nil else { return nil }
    return projects.first { $0.readOnly != true }
  }
}

struct Chat: Codable, Identifiable, Equatable {
  let id, project, title, mode, last: String
  let thread: String?
  let desktop, readOnly, busy, pinned: Bool?
  var completion: Completion?
  var active: Bool { running || busy == true }
  let running: Bool
  let waiting, compactions, used, window: Int

  // View-only placeholder. No identifier, subscription or persistent draft.
  static func draft(_ project: String) -> Chat {
    Chat(
      id: "", project: project, title: "新会话", mode: "inherit", last: "",
      thread: nil, desktop: nil, readOnly: nil, busy: nil, pinned: nil,
      running: false, waiting: 0, compactions: 0, used: 0, window: 0)
  }
}
struct Completion: Codable, Equatable {
  let id: String
  let at: Int64
}

// Keep the read marker after evicting a shortcut. Otherwise refreshing the
// same turn would make the eleventh read conversation look unread again.
struct CompletionHistory: Codable, Equatable {
  private var seen: [String: String] = [:]
  private(set) var recent: [String] = []

  static func key(_ pin: String) -> String { "completionHistory." + pin }

  static func load(_ pin: String) -> Self {
    guard let bytes = UserDefaults.standard.data(forKey: key(pin)),
      let history = try? JSONDecoder().decode(Self.self, from: bytes)
    else { return Self() }
    return history
  }

  func save(_ pin: String) {
    if let bytes = try? JSONEncoder().encode(self) {
      UserDefaults.standard.set(bytes, forKey: Self.key(pin))
    }
  }

  func unread(_ chat: Chat) -> Bool {
    guard let completion = chat.completion else { return false }
    return seen[chat.id] != completion.id
  }

  mutating func update(_ snapshot: Snapshot, indexChanged: Bool) {
    if indexChanged && snapshot.syncIssue == nil && !seen.isEmpty {
      // An unread replacement should not keep occupying a read shortcut.
      let visible = Set(snapshot.chats.filter { !self.unread($0) }.map(\.id))
      seen = seen.filter { visible.contains($0.key) }
      recent.removeAll { !visible.contains($0) }
    }
    // Selection alone may only have restored a stale cached page. Wait for
    // the matching completed result in a successful foreground subscription.
    let id = snapshot.selected
    guard !id.isEmpty, let chat = snapshot.chats.first(where: { $0.id == id }),
      let turn = chat.completion?.id,
      snapshot.jobs.contains(where: { $0.status == "completed" && ($0.turn ?? $0.id) == turn })
    else { return }
    seen[id] = turn
    recent.removeAll { $0 == id }
    recent.insert(id, at: 0)
    if recent.count > 10 { recent.removeLast() }
  }
}

struct SessionLists {
  var active: [Chat] = []
  var queued: [Chat] = []
  var unread: [Chat] = []
  var read: [Chat] = []

  init(chats: [Chat] = [], history: CompletionHistory = CompletionHistory()) {
    var completed: [String: Chat] = [:]
    for chat in chats {
      if chat.active { active.append(chat) }
      if chat.waiting > 0 { queued.append(chat) }
      guard !chat.active, chat.waiting == 0, chat.completion != nil else { continue }
      if history.unread(chat) {
        unread.append(chat)
      } else {
        completed[chat.id] = chat
      }
    }
    unread.sort { ($0.completion?.at ?? 0) > ($1.completion?.at ?? 0) }
    read = history.recent.compactMap { completed[$0] }
  }
}

struct Item: Codable, Identifiable, Equatable {
  let id, kind: String
  var text: String
  var detail: String?
  let attachments: [Attachment]?
}
struct Job: Codable, Identifiable, Equatable {
  let id, chat, prompt, status: String
  let compact: Bool
  let created: Double
  let turn, error: String?
  var summary: String?
  let writerRetries: Int?
  var items: [Item]?
  let attachments: [Attachment]?
  var waiting: Bool { status == "queued" || status == "steering" }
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
  var indexVersion: String?
  var versions: [String: String]?
  var appends: [JobAppend]?

  var resumeTokens: String? {
    guard let versions, !versions.isEmpty else { return nil }
    return jobs.suffix(500).compactMap { versions[$0.id] }.joined(separator: ",")
  }

  // A legacy host sends a complete first frame. Never silently fill holes
  // in that frame with jobs from an earlier subscription.
  mutating func merge(with previous: Snapshot, first: Bool, resumed: Bool) throws {
    let reuse = !first || (resumed && indexVersion != nil && previous.indexVersion != nil)
    guard selected == previous.selected else { throw HistoryError.invalidDelta }
    if reuseIndex == true {
      guard reuse, indexVersion == previous.indexVersion else { throw HistoryError.invalidDelta }
      projects = previous.projects
      groups = previous.groups
      chats = previous.chats
    }
    reuseIndex = nil

    if reuse, jobs.isEmpty, appends == nil, order == previous.order {
      jobs = previous.jobs
      versions = previous.versions
      return
    }

    let base = reuse ? previous.jobs : []
    var byID = Dictionary(uniqueKeysWithValues: base.map { ($0.id, $0) })
    var tokens = reuse ? previous.versions ?? [:] : [:]
    var changed = Set<String>()
    for job in jobs {
      guard job.chat == selected, changed.insert(job.id).inserted else {
        throw HistoryError.invalidDelta
      }
      byID[job.id] = job
      tokens[job.id] = versions?[job.id]
    }
    for patch in appends ?? [] {
      guard changed.insert(patch.id).inserted, tokens[patch.id] == patch.base,
        let version = versions?[patch.id], var job = byID[patch.id],
        var items = job.items, var last = items.popLast()
      else { throw HistoryError.invalidDelta }
      if let text = patch.text { last.text += text }
      if let detail = patch.detail { last.detail = (last.detail ?? "") + detail }
      if patch.summaryFromLast == true { job.summary = last.text }
      items.append(last)
      if let more = patch.items { items.append(contentsOf: more) }
      job.items = items
      byID[patch.id] = job
      tokens[patch.id] = version
    }
    appends = nil
    let retained = Set(order)
    guard retained.count == order.count, changed.isSubset(of: retained) else {
      throw HistoryError.invalidDelta
    }
    jobs = try order.map {
      guard let job = byID[$0] else { throw HistoryError.invalidDelta }
      return job
    }
    versions = indexVersion == nil ? nil : tokens.filter { retained.contains($0.key) }
    if let versions, versions.count != jobs.count { throw HistoryError.invalidDelta }
  }
}

struct JobAppend: Decodable, Equatable {
  let id, base: String
  let text, detail: String?
  let items: [Item]?
  let summaryFromLast: Bool?
}

enum HistoryError: LocalizedError {
  case invalidDelta
  var errorDescription: String? { "历史记录有变化，正在重新同步" }
}

// In-memory only. Entries share Swift's copy-on-write arrays with the
// current view, never a copy of the full workspace or any attachment bytes.
struct HistoryCache {
  struct Page {
    let chat: String
    let jobs: [Job]
    let older: Bool
    let limit: Int
    let versions: [String: String]?
  }
  private var pages: [Page] = []

  mutating func select(_ chat: String, in data: inout Snapshot) -> Int {
    var page: Page?
    if let index = pages.firstIndex(where: { $0.chat == chat }) {
      let hit = pages.remove(at: index)
      pages.append(hit)
      page = hit
    }
    data.selected = chat
    data.jobs = page?.jobs ?? []
    data.order = data.jobs.map(\.id)
    data.older = page?.older ?? false
    data.versions = page?.versions
    return page?.limit ?? 20
  }

  mutating func update(_ data: Snapshot, limit: Int, indexChanged: Bool) {
    if indexChanged {
      let visible = Set(data.chats.map(\.id))
      pages.removeAll { !visible.contains($0.chat) }
    }
    guard !data.selected.isEmpty, data.chats.contains(where: { $0.id == data.selected }) else {
      return
    }
    pages.removeAll { $0.chat == data.selected }
    pages.append(
      Page(
        chat: data.selected, jobs: data.jobs, older: data.older, limit: limit,
        versions: data.versions))
    if pages.count > 30 { pages.removeFirst() }
  }
}
