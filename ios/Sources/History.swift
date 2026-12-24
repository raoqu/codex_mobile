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
struct Chat: Codable, Identifiable, Equatable {
  let id, project, title, mode, last: String
  let thread: String?
  let desktop, readOnly, busy, pinned: Bool?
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
