import CryptoKit
import Foundation

struct Attachment: Codable, Equatable {
  let name: String
  let image: Bool
  let size: Int
  var ref: String?
  var batch: String?
  var digest: String?
  var sizeLabel: String { ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file) }
}

struct Project: Codable, Identifiable, Equatable {
  let id, group, name, mode: String
  let sourceGroup: String?
  let desktop, readOnly: Bool?

  static let pinnedGroup = "置顶项目"

  // Older clients could select the desktop-only group as a mobile override.
  var displayGroup: String {
    group == Self.pinnedGroup ? sourceGroup ?? group : group
  }
}

// Freeze the intended ID when the control opens. A cached label is never
// evidence that a project is still present or writable.
struct ControlDraftTarget: Hashable {
  let id: String?
  let previewName: String?

  init(preference: String?, recent: String?, cached: Project?) {
    // Turning off sharing leaves the control on the most recent project.
    id = preference == "" ? recent : preference ?? recent
    previewName = cached?.id == id && cached?.readOnly != true ? cached?.name : nil
  }

  func resolve(in catalog: Snapshot, selected: Project?, ready: Bool) -> Project? {
    guard ready else { return nil }
    return catalog.writableProject(selected?.id ?? id)
  }
}

struct ArchiveStatus: Codable, Equatable {
  let enabled: Bool
  let keep: Int
  let counts: [String: Int]
  let retry: Bool?

  func preview(keeping limit: Int) -> (projects: Int, chats: Int) {
    let excess = counts.values.filter { $0 > limit }
    return (excess.count, excess.reduce(0) { $0 + ($1 - limit) })
  }
}
extension Snapshot {
  func writableProject(_ id: String?) -> Project? {
    let project = shareProject(preference: id, recent: nil)
    if project?.desktop == true && syncIssue != nil { return nil }
    return project
  }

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
  var needsInput: Bool?
  var desktopResult: Bool {
    // Older hosts did not specify the origin of the latest completed turn.
    completion?.desktop ?? (desktop == true && last.isEmpty)
  }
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
  var desktop: Bool?
}

// Keep the read marker after evicting a shortcut. Otherwise refreshing the
// same turn would make the eleventh read conversation look unread again.
struct CompletionHistory: Codable, Equatable {
  private var seen: [String: String] = [:]
  // Absent in 1.19/1.20. Migrate only after a successful catalog sync.
  private var desktopSince: Int64?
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
    if let turn = seen[chat.id] { return turn != completion.id }
    if !chat.desktopResult { return true }
    // Old threads can appear later when a desktop project is restored.
    guard let desktopSince else { return false }
    return completion.at >= desktopSince
  }

  mutating func markAllRead(_ unread: [Chat]) {
    // The batch is sorted newest first. Keep its order for simultaneous reads.
    for chat in unread { seen[chat.id] = chat.completion?.id }
    let ids = unread.prefix(10).map(\.id)
    recent = Array((ids + recent.filter { !ids.contains($0) }).prefix(10))
  }

  mutating func update(
    _ snapshot: Snapshot, indexChanged: Bool, now: Int64 = Int64(Date().timeIntervalSince1970)
  ) {
    if snapshot.syncIssue == nil && (indexChanged || desktopSince == nil) {
      if desktopSince == nil {
        desktopSince = now
        // Suppress imported history without simulating a visit. Preserve
        // previously viewed versions so a new reply still gets a green dot.
        for chat in snapshot.chats where chat.desktopResult && seen[chat.id] == nil {
          seen[chat.id] = chat.completion?.id
        }
      }
      let visible = Set(snapshot.chats.map(\.id))
      seen = seen.filter { visible.contains($0.key) }
      let replaced = Set(snapshot.chats.filter { self.unread($0) && seen[$0.id] != nil }.map(\.id))
      recent.removeAll { !visible.contains($0) || replaced.contains($0) }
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

struct InputQuestion: Codable, Identifiable, Hashable {
  struct Option: Codable, Hashable {
    let label: String
    var description: String?
  }

  let id, question: String
  var header: String?
  var options: [Option]?
  var isOther: Bool?
}

struct Item: Codable, Identifiable, Equatable {
  let id, kind: String
  var text: String
  var detail: String?
  let attachments: [Attachment]?
  var status: String?
  var questions: [InputQuestion]?

  var groupKind: OutputGroup.Kind? {
    if kind == "files" { return .files }
    if kind == "command" || kind == "failed" { return .command }
    guard kind == "tool" else { return nil }
    // Older mobile turns shared "tool" with web searches and MCP calls.
    if detail != nil || text.contains(" -lc ") || text.contains(" -c ") { return .command }
    return .tool
  }
}

// Keep expansion state as a run grows. Ungrouped items always break the run.
struct OutputGroup: Identifiable {
  enum Kind { case command, tool, files }

  let items: ArraySlice<Item>
  var first: Item { items[items.startIndex] }
  var id: String { first.id }

  static func split(_ items: ArraySlice<Item>) -> [Self] {
    var groups: [Self] = []
    var start = items.startIndex
    while start < items.endIndex {
      var end = start + 1
      if let kind = items[start].groupKind {
        while end < items.endIndex && items[end].groupKind == kind { end += 1 }
      }
      groups.append(Self(items: items[start..<end]))
      start = end
    }
    return groups
  }

  // Only the expanded list deduplicates paths. Keep the original events for
  // stream updates and for replay, which may expose only part of this group.
  var filePaths: [String] {
    var seen = Set<String>()
    var paths: [String] = []
    for item in items where item.kind == "files" {
      guard let detail = item.detail else { continue }
      for line in detail.split(whereSeparator: \.isNewline) where !line.allSatisfy(\.isWhitespace) {
        let path = String(line)
        if seen.insert(path).inserted { paths.append(path) }
      }
    }
    return paths
  }

  func label(jobStatus: String) -> String? {
    guard let kind = first.groupKind else { return nil }
    let live = jobStatus == "running" || jobStatus == "desktop"
    let running = live && items.contains { $0.status == "running" || $0.status == "inProgress" }
    switch kind {
    case .files: return "文件变更"
    case .command: return (running ? "正在执行" : "执行了") + " \(items.count) 条命令"
    case .tool: return running ? "正在调用工具 · \(items.count) 次" : "调用了 \(items.count) 次工具"
    }
  }
}

struct Job: Codable, Identifiable, Equatable {
  let id, chat, prompt, status: String
  let compact: Bool
  let created: Double
  var finished: Int64?
  let turn, error: String?
  var summary: String?
  var waitingForFolder: String?
  let writerRetries: Int?
  var goal: Bool?
  var retry: String?
  var branch: String?
  var items: [Item]?
  let attachments: [Attachment]?
  var waiting: Bool { status == "queued" || status == "steering" }

  var retryMessage: String {
    let reason = id.hasPrefix("retry-") ? "重试时 Mac 仍占用会话，消息未发送。" : "Mac 仍占用会话，消息未发送。"
    let guidance =
      retry == "fork"
      ? "可在分支中保留上下文继续，或完全退出桌面应用后重试。"
      : "切换会话可能不会释放占用，请完全退出桌面应用后重试。"
    return reason + guidance
  }

  // A missing turn alone is ambiguous. Require a pre-submit rejection.
  var retryID: String? {
    guard status == "failed", !compact, turn == nil, branch == nil,
      retry == "original" || retry == "fork"
        || (retry == nil && (writerRetries ?? 0) > 0
          && error?.hasPrefix("其他窗口仍占用这个会话，本条消息尚未发送。") == true)
    else { return nil }
    // One successor per failed attempt, even across devices and lost replies.
    let digest = SHA256.hash(data: Data(id.utf8))
    return "retry-" + digest.map { String(format: "%02x", $0) }.joined()
  }

  func sameInput(as other: Job) -> Bool {
    guard chat == other.chat, prompt == other.prompt, !compact, !other.compact else { return false }
    return (attachments ?? []).elementsEqual(other.attachments ?? []) { a, b in
      a.name == b.name && a.image == b.image && a.size == b.size
        && (a.digest?.isEmpty == false
          ? a.digest == b.digest : a.batch != nil && a.batch == b.batch)
    }
  }
}

struct QueueMove {
  let original: [String]
  let result: [Job]
  let steps: [Int]

  init?(_ jobs: [Job], from offsets: IndexSet, to destination: Int) {
    guard offsets.count == 1, let source = offsets.first, jobs.indices.contains(source),
      (0...jobs.count).contains(destination),
      jobs.allSatisfy({ $0.status == "queued" && $0.chat == jobs[source].chat })
    else { return nil }
    // onMove counts the source row when specifying the insertion point.
    let target = destination > source ? destination - 1 : destination
    guard source != target else { return nil }
    original = jobs.map(\.id)
    // The host can only promote a job one place. Moving down promotes each
    // crossed job once, while moving up promotes the same job repeatedly.
    steps =
      source < target ? Array((source + 1)...target) : Array(((target + 1)...source).reversed())
    var moved = jobs
    for index in steps { moved.swapAt(index, index - 1) }
    result = moved
  }
}

extension Array where Element == Job {
  var transcriptTurns: [Job] {
    // Older hosts can have distinct failed requests for the same input.
    // Never hide queued jobs: the user must be able to cancel every one.
    let ids = Set(map(\.id))
    return indices.compactMap { index in
      let job = self[index]
      if job.waiting { return nil }
      guard let key = job.retryID else { return job }
      if ids.contains(key) { return nil }
      if job.retry == nil
        && self[(index + 1)...].contains(where: {
          $0.status != "canceled" && job.sameInput(as: $0)
        })
      {
        return nil
      }
      return job
    }
  }
}
struct WeeklyQuota: Decodable, Equatable {
  let remainingPercent: Int
  let resetsAt, updatedAt: TimeInterval

  func timeFraction(at now: Date) -> Double {
    min(1, max(0, (resetsAt - now.timeIntervalSince1970) / (7 * 24 * 3600)))
  }

  func countdown(at now: Date) -> String {
    let minutes = Int(ceil(max(0, resetsAt - now.timeIntervalSince1970) / 60))
    if minutes < 60 { return "\(minutes)分钟" }
    let hours = (minutes + 59) / 60
    if hours < 24 { return "\(hours)小时" }
    return "\(hours / 24)天" + (hours % 24 == 0 ? "" : "\(hours % 24)小时")
  }
}

struct PlanSummary: Decodable, Equatable, Identifiable {
  let id, project, status: String
  private let title: String
  // Translate system titles from older hosts without changing a template name.
  var displayTitle: String {
    for (old, new) in [("项目体检", "多阶段任务"), ("增量体检", "多阶段任务 · 增量")] {
      for prefix in ["", "定期 · "] where title.hasPrefix(prefix + old) {
        return (prefix.isEmpty ? "" : "定时 · ") + new + title.dropFirst(prefix.count + old.count)
      }
    }
    return title
  }
  let version, pending, accepted: Int
  let planningVersion, reviewDesigns: Int?
  let head, base: String?
  let rejected, deferred, delivered, filtered: Int?
  let scanFocus: String?
  let created: Int64
  var subtitle: String {
    switch status {
    case "executing": return "正在执行目标"
    case "blocked": return "执行受阻"
    case "paused": return "后续已暂停"
    case "verify": return "待核验发布"
    case "scan": return "正在生成提案"
    case "design": return "正在完善设计"
    case "discuss": return "正在分析问题"
    case "review" where (reviewDesigns ?? 0) > 0: return "\(reviewDesigns ?? 0) 项设计待确认"
    case "failed": return "分析未完成"
    default: return "\(pending) 项待评审 · \(accepted) 项已采纳"
    }
  }
  var decisions: String {
    [("已交付", delivered), ("暂缓", deferred), ("拒绝", rejected)].compactMap { title, count -> String? in
      guard let count, count > 0 else { return nil }
      return title + " " + String(count)
    }.joined(separator: " · ")
  }
  var needsReview: Bool {
    ["blocked", "paused", "verify", "failed"].contains(status)
      || (status == "review" && (pending > 0 || (reviewDesigns ?? 0) > 0))
  }
}

struct ReviewTemplate: Codable, Equatable, Identifiable {
  var id = UUID().uuidString
  var name = ""
  var review = ""
  var design = ""
  var goal = ""
}
struct TaskSchedule: Decodable, Equatable, Identifiable {
  let id, project, prompt: String
  let days: Int
  let next: Int64
  var nextDate: Date { Date(timeIntervalSince1970: TimeInterval(next)) }
}

struct ReviewSchedule: Decodable, Equatable, Identifiable {
  let id, project, focus: String
  let days, limit: Int
  let next: Int64
  let template: ReviewTemplate?
  var nextDate: Date { Date(timeIntervalSince1970: TimeInterval(next)) }
}

struct ProjectPlan: Decodable, Identifiable {
  let template: ReviewTemplate?
  let id, project, status, focus: String
  let version: Int
  let features: [PlanFeature]
  let error, task: String?
  let current: String?
  let sequence: [String]?
  let pause: Bool?
  var locked: Bool { current != nil || sequence?.isEmpty == false }
}

struct FeatureDesign: Decodable {
  let scenario, scope, excluded, interaction, edgeCases, implementation, criteria: String
  let requires: [String]
  let screens: [PreviewScreen]
}
struct PreviewScreen: Decodable {
  let title, body, action: String
}
struct FeatureDiscussion: Decodable { let question, answer: String }
struct PlanFeature: Decodable, Identifiable {
  let id, title, category, problem, evidence, value, effort, dependencies, criteria,
    decision: String
  let note: String?
  let approved, stale: Bool?
  let chat, goalState, report: String?
  let delivered: Bool?
  let tokens, seconds: Int?
  var goalLabel: String {
    switch goalState {
    case "queued": return "排队中"
    case "active": return "正在执行 /goal"
    case "complete": return "原生目标已完成"
    case "blocked": return "目标受阻"
    case "paused": return "目标已暂停"
    case "usageLimited", "budgetLimited": return "额度或预算已用尽"
    default: return "请核对执行结果"
    }
  }
  let designs: [FeatureDesign]?
  let discussion: [FeatureDiscussion]?
  var label: String {
    switch decision {
    case "accepted": return "已采纳"
    case "rejected": return "已拒绝"
    case "later": return "已暂缓"
    default: return "待评审"
    }
  }
}

struct Snapshot: Decodable, Equatable {
  var plans: [PlanSummary]?
  var reviews: [ReviewSchedule]?
  var scheduledTasks: [TaskSchedule]?
  var projects: [Project] = []
  var groups: [String]?
  var chats: [Chat] = []
  var jobs: [Job] = []
  var selected = ""
  var older = false
  var order: [String] = []
  var reuseIndex: Bool?
  var syncIssue: String?
  var autoArchive: ArchiveStatus?
  var weeklyQuota: WeeklyQuota?
  var queueVersion: String?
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
      plans = previous.plans
      reviews = previous.reviews
      scheduledTasks = previous.scheduledTasks
      autoArchive = previous.autoArchive
      projects = previous.projects
      groups = previous.groups
      chats = previous.chats
    }
    reuseIndex = nil

    if queueVersion != nil {
      guard selected.isEmpty, !older, appends == nil else { throw HistoryError.invalidDelta }
    }
    if reuse, jobs.isEmpty, appends == nil, order == previous.order,
      queueVersion == previous.queueVersion, queueVersion == nil || chats == previous.chats
    {
      jobs = previous.jobs
      versions = previous.versions
      return
    }

    let base = reuse ? previous.jobs : []
    var byID = Dictionary(uniqueKeysWithValues: base.map { ($0.id, $0) })
    var tokens = reuse ? previous.versions ?? [:] : [:]
    var changed = Set<String>()
    for job in jobs {
      guard queueVersion != nil || job.chat == selected, changed.insert(job.id).inserted else {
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
    if queueVersion != nil {
      var expected = Dictionary(
        uniqueKeysWithValues: chats.filter { $0.waiting > 0 }.map { ($0.id, $0.waiting) })
      for job in jobs {
        guard job.waiting, let count = expected[job.chat] else { throw HistoryError.invalidDelta }
        expected[job.chat] = count == 1 ? nil : count - 1
      }
      guard expected.isEmpty else { throw HistoryError.invalidDelta }
    }
    versions =
      indexVersion == nil && queueVersion == nil ? nil : tokens.filter { retained.contains($0.key) }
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

  func page(_ chat: String) -> Page? { pages.first { $0.chat == chat } }

  // A refresh is not a user visit. Keep a deeper page, and don't demote
  // the selected conversation or the ten explicitly opened conversations.
  mutating func receive(_ snapshot: Snapshot, limit: Int, protecting: Set<String>) {
    let id = snapshot.selected
    guard !id.isEmpty, snapshot.syncIssue == nil, snapshot.queueVersion == nil,
      snapshot.chats.contains(where: { $0.id == id }),
      !snapshot.jobs.isEmpty, snapshot.jobs.allSatisfy({ $0.chat == id })
    else { return }
    let page = Page(
      chat: id, jobs: snapshot.jobs, older: snapshot.older, limit: limit,
      versions: snapshot.versions)
    if let i = pages.firstIndex(where: { $0.chat == id }) {
      if pages[i].limit <= limit { pages[i] = page }
      return
    }
    if pages.count >= 30 {
      guard let i = pages.firstIndex(where: { !protecting.contains($0.chat) }) else { return }
      pages.remove(at: i)
    }
    pages.append(page)
  }

  mutating func select(_ chat: String, in data: inout Snapshot) -> Int {
    var page: Page?
    if let index = pages.firstIndex(where: { $0.chat == chat }) {
      let hit = pages.remove(at: index)
      pages.append(hit)
      page = hit
    }
    data.selected = chat
    data.queueVersion = nil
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
