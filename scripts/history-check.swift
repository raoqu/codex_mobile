// Run together with History.swift, GroupOrder.swift and ReplyPrompt.swift on synthetic data.
import Foundation

func testPinnedGroups() {
  let pinned = Project.pinnedGroup
  func project(_ id: String, _ group: String, source: String? = nil) -> Project {
    Project(
      id: id, group: group, name: id, mode: "parallel", sourceGroup: source, desktop: true,
      readOnly: false)
  }
  let moved = project("a", "工作", source: pinned)
  let original = project("b", pinned)
  let other = project("c", "工作", source: "Codex 项目")
  let order = GroupOrder(
    groups: ["工作", "空组", pinned], projects: [moved, original, other], preferred: [])
  precondition(order.visible == [pinned, "工作"] && order.destinations == ["工作", "空组"])
  precondition(
    order.members[pinned] == [moved, original] && order.members["工作"] == [moved, other])
  precondition(order.sections(for: .group(pinned), favorites: [])[0].1 == [moved, original])
  let favorites = order.sections(for: .favorites, favorites: ["a", "b", "c"])
  precondition(favorites[0].1 == [moved, original, other])

  let reordered = GroupOrder(
    groups: nil, projects: [moved], preferred: ["工作", pinned])
  precondition(reordered.visible == ["工作", pinned])
  precondition(reordered.sections(for: nil, favorites: []).map { $0.1 } == [[moved], [moved]])
  let legacy = project("d", pinned, source: "Codex 项目")
  let unpinned = GroupOrder(
    groups: [pinned, "工作"], projects: [other, legacy], preferred: [pinned])
  precondition(unpinned.all == ["工作", "Codex 项目"])
  precondition(unpinned.members["工作"] == [other] && unpinned.members["Codex 项目"] == [legacy])
}

testPinnedGroups()
print("桌面置顶、手机分组、收藏去重与旧版分组兼容检查通过")

func testQueueMove() {
  func task(_ id: String, _ status: String = "queued", chat: String = "chat") -> Job {
    Job(
      id: id, chat: chat, prompt: "同一条消息", status: status, compact: false, created: 0,
      turn: nil, error: nil, writerRetries: nil, attachments: nil)
  }
  let rows = ["a", "b", "c", "d"].map { task($0) }
  for source in rows.indices {
    for destination in 0...rows.count {
      let offsets = IndexSet(integer: source)
      var expected = rows
      expected.move(fromOffsets: offsets, toOffset: destination)
      let move = QueueMove(rows, from: offsets, to: destination)
      if expected == rows {
        precondition(move == nil)
      } else {
        let plan = move!
        precondition(plan.original == rows.map(\.id) && plan.result == expected)
        var order = rows
        for step in plan.steps { order.swapAt(step, step - 1) }
        precondition(order == expected)
      }
    }
  }
  let first = IndexSet(integer: 0)
  precondition(QueueMove(rows, from: first, to: 5) == nil)
  precondition(QueueMove(rows, from: IndexSet(integer: 4), to: 0) == nil)
  precondition(QueueMove(rows, from: IndexSet([0, 1]), to: 3) == nil)
  precondition(QueueMove([rows[0], task("b", "steering")], from: first, to: 2) == nil)
  precondition(QueueMove([rows[0], task("b", chat: "other")], from: first, to: 2) == nil)
}

testQueueMove()
print("队列上下跨行拖动、首尾位置与失效操作检查通过")

func testManagedQueue() throws {
  let chats = ["a", "b"].map {
    Chat(
      id: $0, project: "p", title: $0, mode: "inherit", last: "queued", thread: nil,
      desktop: nil, readOnly: nil, busy: nil, pinned: nil, running: true, waiting: 1,
      compactions: 0, used: 0, window: 0)
  }
  func task(_ chat: String, _ text: String, status: String = "queued") -> Job {
    Job(
      id: "task-" + chat, chat: chat, prompt: text, status: status, compact: false, created: 0,
      turn: nil, error: nil, writerRetries: nil, attachments: nil)
  }
  let a = task("a", "one")
  let b = task("b", "two")
  let index = Snapshot(chats: chats, indexVersion: "catalog")
  var queue = Snapshot(
    jobs: [a, b], order: [a.id, b.id], reuseIndex: true, queueVersion: "original",
    indexVersion: "catalog", versions: [a.id: "first", b.id: "second"])
  try queue.merge(with: index, first: true, resumed: true)
  var reordered = Snapshot(
    order: [b.id, a.id], reuseIndex: true, queueVersion: "moved", indexVersion: "catalog")
  try reordered.merge(with: queue, first: false, resumed: true)
  precondition(reordered.jobs == [b, a] && reordered.resumeTokens == "second,first")
  let edited = task("b", "new")
  var update = Snapshot(
    jobs: [edited], order: reordered.order, reuseIndex: true, queueVersion: "edited",
    indexVersion: "catalog", versions: [b.id: "third"])
  try update.merge(with: reordered, first: true, resumed: true)
  precondition(update.jobs == [edited, a] && update.resumeTokens == "third,first")
  for jobs in [
    [a], [a, task("b", "active", status: "running")], [a, task("invisible", "hidden")],
  ] {
    var invalid = Snapshot(
      chats: chats, jobs: jobs, order: jobs.map(\.id), queueVersion: "bad",
      versions: Dictionary(uniqueKeysWithValues: jobs.map { ($0.id, "version") }))
    do {
      try invalid.merge(with: index, first: true, resumed: false)
      preconditionFailure("Accepted an incomplete or invalid queue")
    } catch HistoryError.invalidDelta {}
  }
  var cache = HistoryCache()
  cache.update(update, limit: 20, indexChanged: true)
  _ = cache.select("", in: &update)
  precondition(update.queueVersion == nil && update.jobs.isEmpty && update.versions == nil)
  _ = cache.select("a", in: &update)
  precondition(update.jobs.isEmpty)
}

try testManagedQueue()
print("跨会话队列增量、可见范围和缓存隔离检查通过")

func testRetryUnsent() {
  func failed(
    id: String = "original", status: String = "failed", compact: Bool = false,
    turn: String? = nil, retries: Int? = 7, attachments: [Attachment]? = nil,
    error: String = "其他窗口仍占用这个会话，本条消息尚未发送。请关闭 Mac 上的该会话后重发。"
  ) -> Job {
    Job(
      id: id, chat: "chat", prompt: "两行\n原文", status: status, compact: compact, created: 0,
      turn: turn, error: error, writerRetries: retries, attachments: attachments)
  }
  let first = failed()
  let key = first.retryID!
  precondition(key != first.id && key == failed().retryID && key.utf8.count <= 128)
  for status in ["interrupted", "queued", "running", "completed", "canceled"] {
    precondition(failed(status: status).retryID == nil)
  }
  precondition(failed(compact: true).retryID == nil && failed(turn: "started").retryID == nil)
  precondition(failed(retries: nil).retryID == nil)
  precondition(failed(error: "Codex 在 90 秒内未确认任务。消息可能已送达，请先核对会话，避免重复执行。").retryID == nil)
  precondition(failed(error: "当时有其他窗口占用此会话。请先核对历史。").retryID == nil)
  let second = failed(id: key)
  precondition(second.retryID != nil && second.retryID != key)
  precondition([first, failed(id: key, status: "queued")].transcriptTurns.isEmpty)
  precondition([first, second].transcriptTurns == [second])
  let latest = failed(id: second.retryID!, status: "completed")
  precondition([first, second, latest].transcriptTurns == [latest])
  let duplicate = failed(id: "other")
  precondition([first, duplicate].transcriptTurns == [duplicate])
  precondition([first, duplicate, failed(id: key, status: "queued")].transcriptTurns.isEmpty)
  let canceled = failed(id: key, status: "canceled")
  let remaining = failed(id: duplicate.retryID!)
  precondition([first, duplicate, remaining, canceled].transcriptTurns == [remaining, canceled])
  let file = Attachment(name: "a", image: false, size: 1, batch: "a", digest: "abc")
  var copy = file
  copy.batch = "b"
  let withFile = failed(id: "file", attachments: [file])
  precondition(withFile.sameInput(as: failed(attachments: [copy])))
  copy.digest = "def"
  precondition(!withFile.sameInput(as: failed(attachments: [copy])))
  precondition([first, withFile].transcriptTurns == [first, withFile])
  var offered = failed(retries: nil)
  offered.retry = "fork"
  precondition(offered.retryID == key)
  offered.branch = "child"
  precondition(offered.retryID == nil)
}

testRetryUnsent()
print("会话占用重试、重复提交与不确定送达状态检查通过")

func testAutoArchive() throws {
  let frame = #"""
    {"selected":"","projects":[],"chats":[],"indexVersion":"catalog",
     "older":false,"order":[],"jobs":[],
     "autoArchive":{"enabled":true,"keep":20,"counts":{"a":23,"b":2,"c":20,"d":21}}}
    """#
  let initial = try JSONDecoder().decode(Snapshot.self, from: Data(frame.utf8))
  let rule = initial.autoArchive!
  precondition(rule.preview(keeping: rule.keep) == (2, 4))
  precondition(rule.preview(keeping: 23) == (0, 0))
  var resumed = Snapshot(reuseIndex: true, indexVersion: "catalog")
  try resumed.merge(with: initial, first: true, resumed: true)
  precondition(resumed.autoArchive == rule)
  var legacy = Snapshot()
  try legacy.merge(with: resumed, first: true, resumed: false)
  precondition(legacy.autoArchive == nil)
}

try testAutoArchive()
print("统一自动归档规则、各项目独立计数、目录复用与旧主机兼容检查通过")

func testWeeklyQuota() throws {
  let now = Date(timeIntervalSince1970: 1000)
  let frame = #"""
    {"selected":"","projects":[],"chats":[],"reuseIndex":true,"indexVersion":"same",
     "older":false,"order":[],"jobs":[],
     "weeklyQuota":{"remainingPercent":61,"resetsAt":303400,"updatedAt":1000}}
    """#
  var data = try JSONDecoder().decode(Snapshot.self, from: Data(frame.utf8))
  try data.merge(with: Snapshot(indexVersion: "same"), first: true, resumed: true)
  let quota = data.weeklyQuota!
  precondition(quota.remainingPercent == 61 && quota.timeFraction(at: now) == 0.5)
  precondition(quota.countdown(at: now) == "3天12小时")
  precondition(quota.countdown(at: now.addingTimeInterval(302399)) == "1分钟")
  precondition(quota.timeFraction(at: now.addingTimeInterval(302400)) == 0)
  var reset = Snapshot(reuseIndex: true, indexVersion: "same")
  try reset.merge(with: data, first: false, resumed: true)
  precondition(reset.weeklyQuota == nil)
}

try testWeeklyQuota()
print("周额度、重置倒计时与目录复用检查通过")

func testControlHosts() throws {
  let first = ControlHost.updating([], with: [("one", "Mac"), ("two", "Mac")])
  precondition(first.map(\.title) == ["1 · Mac", "2 · Mac"])
  precondition(first[0].symbol != first[1].symbol)
  precondition(ControlHost.kind(for: 1) == "NewSessionControl")
  precondition(ControlHost.kind(for: 2) != ControlHost.kind(for: 1))
  precondition(ControlHost.button(1, in: first) == first[0])
  precondition(ControlHost.button(2, in: first) == first[1])
  precondition(ControlHost.resolve("choose", in: first) == first[0])
  let data = try JSONEncoder().encode(first)
  let saved = try JSONDecoder().decode([ControlHost].self, from: data)
  let changed = ControlHost.updating(saved, with: [("two", "Notebook"), ("one", "Mac")])
  precondition(changed.map(\.id) == first.map(\.id))
  precondition(changed.map(\.title) == ["1 · Mac", "2 · Notebook"])
  let single = ControlHost.updating(changed, with: [("two", "Notebook")])
  precondition(ControlHost.button(2, in: single) == changed[1])
  precondition(ControlHost.button(1, in: single).id != single[0].id)
  let replaced = ControlHost.updating(changed, with: [("two", "Notebook"), ("three", nil)])
  precondition(replaced[1] == changed[1] && replaced[0].number == 1)
  let stale = ControlHost.resolve(first[0].id, in: replaced)
  precondition(stale.number < 0 && stale.id == first[0].id && stale.id != replaced[0].id)
  precondition(ControlHost.resolve(first[1].id, in: replaced) == changed[1])
  precondition(ControlHost.updating(replaced, with: []).isEmpty)
}

try testControlHosts()
print("控制中心独立按钮、旧入口、同名主机、顺序、改名、移除和替换检查通过")

func testShareProject() {
  func project(_ id: String, readOnly: Bool = false) -> Project {
    Project(
      id: id, group: "g", name: id, mode: "inherit", sourceGroup: nil, desktop: true,
      readOnly: readOnly)
  }
  var data = Snapshot(projects: [project("r", readOnly: true), project("a"), project("b")])
  precondition(data.shareProject(preference: nil, recent: nil)?.id == "a")
  precondition(data.shareProject(preference: nil, recent: "b")?.id == "b")
  precondition(data.shareProject(preference: "a", recent: "b")?.id == "a")
  for id in ["", "r", "removed"] {
    precondition(data.shareProject(preference: id, recent: "a") == nil)
    precondition(data.shareProject(preference: nil, recent: id) == nil)
  }

  let first = ControlDraftTarget(preference: nil, recent: nil, cached: nil)
  let recent = ControlDraftTarget(preference: "", recent: "b", cached: nil)
  let fixed = ControlDraftTarget(preference: "a", recent: "b", cached: project("a"))
  let missing = ControlDraftTarget(preference: "removed", recent: "a", cached: project("a"))
  let locked = ControlDraftTarget(
    preference: nil, recent: "r", cached: project("r", readOnly: true))
  precondition(first.previewName == nil && recent.previewName == nil)
  precondition(fixed.previewName == "a" && missing.previewName == nil && locked.previewName == nil)
  precondition(fixed.resolve(in: data, selected: nil, ready: false) == nil)
  precondition(first.resolve(in: data, selected: nil, ready: true)?.id == "a")
  precondition(recent.resolve(in: data, selected: nil, ready: true)?.id == "b")
  precondition(fixed.resolve(in: data, selected: nil, ready: true)?.id == "a")
  precondition(missing.resolve(in: data, selected: nil, ready: true) == nil)
  precondition(locked.resolve(in: data, selected: nil, ready: true) == nil)
  let chosen = project("b")
  precondition(missing.resolve(in: data, selected: chosen, ready: true) == chosen)
  precondition(missing.resolve(in: data, selected: chosen, ready: false) == nil)
  data.projects = [project("b"), project("a", readOnly: true)]
  precondition(fixed.resolve(in: data, selected: nil, ready: true) == nil)
  precondition(first.resolve(in: data, selected: project("a"), ready: true) == nil)
  data.projects = [project("a")]
  precondition(first.resolve(in: data, selected: chosen, ready: true) == nil)
  data.syncIssue = "offline"
  precondition(fixed.resolve(in: data, selected: nil, ready: true) == nil)
  precondition(data.shareProject(preference: nil, recent: nil) == nil)
}

testShareProject()
print("分享项目自动选择、固定、关闭与失效检查通过")

func testHistoryCache() throws {
  var cache = HistoryCache()
  var data = Snapshot()
  let decoder = JSONDecoder()
  for i in 0...30 {
    let chat = try decoder.decode(
      Chat.self,
      from: Data(
        #"""
        {"id":"\#(i)","project":"p","title":"chat","mode":"inherit","last":"","running":false,
         "waiting":0,"compactions":0,"used":0,"window":0}
        """#.utf8))
    data.chats.append(chat)
  }
  func visit(_ i: Int) throws {
    let id = String(i)
    let job = try decoder.decode(
      Job.self,
      from: Data(
        #"""
        {"id":"j","chat":"\#(id)","prompt":"test","status":"running","created":0,"compact":false,
         "items":[{"id":"m","kind":"message","text":"原文"}]}
        """#.utf8))
    data.selected = id
    data.jobs = [job]
    data.order = ["j"]
    data.older = i == 0
    data.indexVersion = "catalog"
    data.versions = ["j": "v" + id]
    cache.update(data, limit: i == 0 ? 60 : 20, indexChanged: true)
  }
  for i in 0..<30 { try visit(i) }
  precondition(cache.select("0", in: &data) == 60)
  try visit(30)
  precondition(cache.select("1", in: &data) == 20)
  precondition(data.jobs.isEmpty && data.order.isEmpty && data.resumeTokens == nil)
  for i in 2...30 {
    _ = cache.select(String(i), in: &data)
    precondition(data.jobs.first?.chat == String(i) && !data.older)
  }
  _ = cache.select("", in: &data)
  precondition(data.jobs.isEmpty)
  precondition(cache.select("0", in: &data) == 60)
  precondition(data.older && data.resumeTokens == "v0" && data.jobs[0].items?[0].text == "原文")

  var update = try decoder.decode(
    Snapshot.self,
    from: Data(
      #"""
      {"selected":"0","projects":[],"chats":[],"reuseIndex":true,"indexVersion":"catalog",
       "older":false,"order":["older","j"],"versions":{"older":"old","j":"new"},
       "jobs":[{"id":"older","chat":"0","prompt":"earlier","status":"completed","created":0,"compact":false}],
       "appends":[{"id":"j","base":"v0","text":"🙂","summaryFromLast":true,
                   "items":[{"id":"t","kind":"tool","text":"Test"}]}]}
      """#.utf8))
  try update.merge(with: data, first: true, resumed: true)
  precondition(update.chats == data.chats && update.jobs.map(\.id) == ["older", "j"])
  precondition(update.jobs[1].items?.count == 2 && update.jobs[1].summary == "原文🙂")
  precondition(update.resumeTokens == "old,new" && !update.older)
  precondition(data.jobs[0].items?[0].text == "原文")
  var next = Snapshot(selected: "0", order: ["j"], reuseIndex: true, indexVersion: "catalog")
  try next.merge(with: update, first: false, resumed: true)
  precondition(next.jobs.count == 1 && next.resumeTokens == "new")
  for invalid in [
    Snapshot(selected: "0", order: ["missing"]),
    Snapshot(selected: "0", order: ["j", "j"], indexVersion: "catalog"),
    Snapshot(selected: "0", order: ["j"], reuseIndex: true, indexVersion: "stale"),
    Snapshot(
      selected: "0", order: ["j"], indexVersion: "catalog", versions: ["j": "v2"],
      appends: [
        JobAppend(id: "j", base: "v0", text: "again", detail: nil, items: nil, summaryFromLast: nil)
      ]),
    Snapshot(selected: "0", order: ["j"]),
    Snapshot(selected: "another"),
  ] {
    var frame = invalid
    do {
      try frame.merge(with: next, first: true, resumed: true)
      preconditionFailure("Accepted an invalid delta")
    } catch HistoryError.invalidDelta {}
  }
  var legacy = Snapshot(jobs: [data.jobs[0]], selected: "0", order: ["j"])
  try legacy.merge(with: next, first: true, resumed: true)
  precondition(legacy.resumeTokens == nil && legacy.jobs == data.jobs)
  data.chats.removeFirst()
  cache.update(data, limit: 60, indexChanged: true)
  _ = cache.select("0", in: &data)
  precondition(data.jobs.isEmpty && data.versions == nil)
}

try testHistoryCache()
print("Swift 会话 LRU、增量合并和失效检查通过")

func testSessionLists() throws {
  func chat(_ number: Int, waiting: Int = 0, running: Bool = false, busy: Bool = false) -> Chat {
    Chat(
      id: String(number), project: "p", title: "duplicate title", mode: "inherit", last: "",
      thread: nil, desktop: nil, readOnly: nil, busy: busy, pinned: nil,
      completion: Completion(id: "turn-\(number)", at: Int64(number)),
      running: running, waiting: waiting, compactions: 0, used: 0, window: 0)
  }

  var history = CompletionHistory()
  var data = Snapshot(chats: (0..<50).map { chat($0) })
  data.chats += [
    chat(50, waiting: 3, busy: true), chat(51, waiting: 2), chat(52, running: true),
    Chat.draft("p"),
  ]
  func lists() -> SessionLists { SessionLists(chats: data.chats, history: history) }
  precondition(lists().active.map(\.id) == ["50", "52"])
  precondition(lists().queued.map(\.waiting) == [3, 2])
  precondition(lists().unread.map(\.id) == (0..<50).reversed().map(String.init))
  func view(_ i: Int, turn: String? = nil) {
    let id = String(i)
    data.selected = id
    data.jobs = [
      Job(
        id: "job-\(i)", chat: id, prompt: "test", status: "completed", compact: false,
        created: 0, turn: turn ?? "turn-\(i)", error: nil, writerRetries: nil, attachments: nil)
    ]
    history.update(data, indexChanged: false)
  }
  for i in 0..<10 { view(i) }
  view(0)
  view(10)
  precondition(lists().read.map(\.id) == ["10", "0", "9", "8", "7", "6", "5", "4", "3", "2"])
  precondition(lists().unread.count == 39)
  let pin = UUID().uuidString
  defer { UserDefaults.standard.removeObject(forKey: CompletionHistory.key(pin)) }
  history.save(pin)
  precondition(CompletionHistory.load(pin) == history)
  precondition(CompletionHistory.load(UUID().uuidString) == CompletionHistory())
  history = CompletionHistory.load(pin)
  history.update(data, indexChanged: true)
  precondition(lists().unread.count == 39 && !lists().read.contains { $0.id == "1" })
  view(1)
  precondition(lists().read.first?.id == "1" && lists().read.count == 10)
  // A second turn may finish offline, even within the same second.
  data.chats[1].completion = Completion(id: "next", at: 1)
  history.update(data, indexChanged: true)
  precondition(lists().unread.count == 40 && !lists().read.contains { $0.id == "1" })
  view(1, turn: "next")
  precondition(lists().read.first?.id == "1" && lists().unread.count == 39)
  data.chats.remove(at: 1)
  history.update(data, indexChanged: true)
  precondition(!history.recent.contains("1"))
}

try testSessionLists()
print("会话分组、未读标记、已读 LRU、重启与主机隔离检查通过")

func testDesktopCompletionBaseline() throws {
  func desktop(_ number: Int, at: Int64 = 50) -> Chat {
    Chat(
      id: String(number), project: "p", title: "Desktop", mode: "inherit", last: "",
      thread: nil, desktop: true, readOnly: nil, busy: nil, pinned: nil,
      completion: Completion(id: "turn-\(number)", at: at, desktop: true),
      running: false, waiting: 0, compactions: 0, used: 0, window: 0)
  }
  // Upgrade a 1.19/1.20 device with two actual visits, one followed by a new reply.
  let previous = #"{"seen":{"0":"turn-0","1":"old"},"recent":["1","0"]}"#
  var history = try JSONDecoder().decode(CompletionHistory.self, from: Data(previous.utf8))
  var data = Snapshot(chats: (0..<30).map { desktop($0) }, syncIssue: "offline")
  data.chats[2].completion?.desktop = nil  // legacy desktop host
  data.chats.append(
    Chat(
      id: "mobile", project: "p", title: "Mobile", mode: "inherit", last: "completed",
      thread: nil, desktop: true, readOnly: nil, busy: nil, pinned: nil,
      completion: Completion(id: "phone", at: 70), running: false,
      waiting: 0, compactions: 0, used: 0, window: 0))
  func lists() -> SessionLists { SessionLists(chats: data.chats, history: history) }
  history.update(data, indexChanged: true, now: 10)
  data.syncIssue = nil
  history.update(data, indexChanged: false, now: 100)
  precondition(lists().unread.map(\.id) == ["mobile", "1"])
  precondition(lists().read.map(\.id) == ["0"])
  history.markAllRead(lists().unread)
  precondition(lists().unread.isEmpty && lists().read.map(\.id) == ["mobile", "1", "0"])
  data.chats.append(desktop(30, at: 90))  // late import
  data.chats[3].completion = Completion(id: "reply", at: 100, desktop: true)
  data.chats += (101...120).map { desktop($0, at: Int64($0)) }
  history.update(data, indexChanged: true, now: 125)
  precondition(lists().unread.count == 21 && lists().unread.last?.id == "3")
  history.markAllRead(lists().unread)
  history = try JSONDecoder().decode(CompletionHistory.self, from: JSONEncoder().encode(history))
  history.update(data, indexChanged: true, now: 130)
  precondition(lists().unread.isEmpty)
  precondition(lists().read.map(\.id) == (111...120).reversed().map(String.init))
  data.chats[3].completion = Completion(id: "next", at: 100, desktop: true)
  history.update(data, indexChanged: true, now: 131)
  precondition(lists().unread.map(\.id) == ["3"])
}

func testOutputGroups() {
  func item(_ id: String, _ kind: String, _ status: String? = nil) -> Item {
    Item(id: id, kind: kind, text: id, attachments: nil, status: status)
  }
  let items = [
    item("first", "command", "failed"), item("second", "command", "running"),
    item("message", "message"), item("third", "command", "completed"),
    item("search", "tool"), item("files", "files"), item("sh -lc echo", "tool"),
    item("legacy", "failed"),
  ]
  let groups = OutputGroup.split(items[...])
  precondition(groups.map { $0.items.count } == [2, 1, 1, 1, 1, 2])
  precondition(OutputGroup.split(items.prefix(1)).first?.id == groups[0].id)
  precondition(groups[0].label(jobStatus: "running") == "正在执行 2 条命令")
  precondition(groups[0].label(jobStatus: "desktop") == "正在执行 2 条命令")
  precondition(groups[0].label(jobStatus: "completed") == "执行了 2 条命令")
  precondition(groups[2].label(jobStatus: "running") == "执行了 1 条命令")
  precondition(groups[3].label(jobStatus: "running") == "调用了 1 次工具")

  var legacy = item("echo Hi", "tool")
  legacy.detail = "Hi"
  let calls = [
    item("a", "tool"), item("b", "tool", "inProgress"), item("c", "tool"),
    legacy, item("d", "tool"), item("question", "question"), item("e", "tool"),
    item("photo", "image"), item("plan", "plan"), item("f", "tool"),
  ]
  let mixed = OutputGroup.split(calls[...])
  precondition(mixed.map(\.id) == ["a", "echo Hi", "d", "question", "e", "photo", "plan", "f"])
  precondition(mixed.flatMap(\.items) == calls)
  precondition(mixed[0].label(jobStatus: "running") == "正在调用工具 · 3 次")
  precondition(mixed[0].label(jobStatus: "completed") == "调用了 3 次工具")
  precondition(mixed[1].label(jobStatus: "completed") == "执行了 1 条命令")
  precondition(mixed[3].label(jobStatus: "running") == nil)
  for step in 1...3 {
    let replay = OutputGroup.split(calls.prefix(step))
    precondition(replay.map(\.id) == ["a"] && replay[0].items.count == step)
  }
}

try testDesktopCompletionBaseline()
testOutputGroups()
print("桌面历史迁移、全部已读、跨轮次提醒与命令、工具分组检查通过")

func testFileChangeGroups() {
  func files(_ id: String, _ detail: String?) -> Item {
    Item(id: id, kind: "files", text: "文件变更", detail: detail, attachments: nil)
  }
  let first = files("a", "src/Chat.swift\nsrc/Chat.swift\r\n\n")
  let changes = [
    first, files("b", nil), files("c", "tests/Chat.swift\nsrc/Chat.swift"),
    files("d", " \t\ndocs/使用 说明.md\ntests/Chat.swift"),
  ]
  let expected = ["src/Chat.swift", "tests/Chat.swift", "docs/使用 说明.md"]
  for (index, count) in [1, 1, 2, 3].enumerated() {
    let visible = changes.prefix(index + 1)
    let replay = OutputGroup.split(visible)
    precondition(replay.count == 1 && replay[0].id == first.id)
    precondition(replay[0].label(jobStatus: "running") == "文件变更")
    precondition(replay[0].items == visible)
    precondition(replay[0].filePaths == Array(expected.prefix(count)))
  }
  precondition(OutputGroup.split(changes[1...1])[0].filePaths.isEmpty)
  for kind in ["message", "command", "tool", "question", "image", "plan", "activity"] {
    let separator = Item(id: "other", kind: kind, text: "说明", attachments: nil)
    let items = changes + [separator, files("next", "src/Chat.swift")]
    let groups = OutputGroup.split(items[...])
    precondition(groups.map(\.id) == ["a", "other", "next"])
    precondition(groups.flatMap(\.items) == items)
    precondition(groups[0].filePaths == expected && groups[2].filePaths == ["src/Chat.swift"])
  }
}

testFileChangeGroups()
print("连续文件变更分组、路径去重、同名文件和分步回放检查通过")

func testReplyPrompts() {
  let text = "请选择一个字母，我会告诉你它的下一个字母。\n- A\n- B\n- C"
  precondition(ReplyPrompt.choiceList(text)?.options?.map(\.label) == ["A", "B", "C"])
  for message in [
    "已完成\n- A\n- B", "请选择\n- A", "请选择\n- A\n- A", "请选择\n- A\n  - B",
    "请选择\n- [文件](a.txt)\n- B", "请选择\n- A\n- B\n附加说明", "请选择\n- `A`\n- B",
  ] {
    precondition(ReplyPrompt.choiceList(message) == nil)
  }

  func job(_ status: String, _ items: [Item]) -> Job {
    Job(
      id: "j", chat: "c", prompt: "letters", status: status, compact: false, created: 0,
      turn: "t", error: nil, summary: items.last?.text, writerRetries: nil, items: items,
      attachments: nil)
  }
  let plain = Item(id: "one", kind: "message", text: text, attachments: nil)
  let steer = Item(id: "two", kind: "steer", text: "B", attachments: nil)
  precondition(ReplyPrompt(job("completed", [plain]))?.replyText(["choice": "B"]) == "B")
  precondition(ReplyPrompt(job("running", [plain, steer])) == nil)
  for status in ["failed", "interrupted", "desktop"] {
    precondition(ReplyPrompt(job(status, [plain])) == nil)
  }
  let questions = [
    InputQuestion(id: "letter", question: "Letter?"),
    InputQuestion(id: "note", question: "Why?"),
  ]
  let progress = Item(id: "progress", kind: "message", text: "progress", attachments: nil)
  let async = Item(
    id: "ask", kind: "message", text: "context", attachments: nil, questions: questions)
  let prompt = ReplyPrompt(job("running", [async, progress]))
  precondition(prompt?.replacesMessage == false)
  precondition(prompt?.replyText(["note": "Hi", "letter": "B"]) == "Letter?\nB\n\nWhy?\nHi")
  precondition(ReplyPrompt(job("completed", [async, progress])) == nil)
  var native = Item(
    id: "request", kind: "question", text: "", attachments: nil, status: "pending",
    questions: questions)
  precondition(ReplyPrompt(job("running", [native, steer]))?.native == true)
  native.status = "expired"
  precondition(ReplyPrompt(job("running", [native])) == nil)
}

testReplyPrompts()
print("原生提问、异步回复、文字选择题与普通列表区分检查通过")

func testScheduleCatalog() throws {
  let frame = #"""
    {"selected":"","projects":[],"chats":[],"indexVersion":"catalog","older":false,"order":[],"jobs":[],
    "plans":[{"id":"p","project":"a","title":"定期 · 项目体检 · 示例","version":1,"created":1,"status":"scan","pending":0,"accepted":0}],
    "reviews":[{"id":"r","project":"a","focus":"保留要求","days":1,"limit":4,"next":2}],
    "scheduledTasks":[{"id":"t","project":"a","prompt":"普通任务","days":7,"next":1}]}
    """#
  let initial = try JSONDecoder().decode(Snapshot.self, from: Data(frame.utf8))
  var resumed = Snapshot(reuseIndex: true, indexVersion: "catalog")
  try resumed.merge(with: initial, first: true, resumed: true)
  precondition(resumed.plans?.first?.displayTitle == "定时 · 多阶段任务 · 示例")
  precondition(resumed.reviews?.first?.focus == "保留要求")
  precondition(resumed.scheduledTasks?.first?.prompt == "普通任务")
  var legacy = Snapshot()
  try legacy.merge(with: resumed, first: true, resumed: false)
  precondition(legacy.scheduledTasks == nil)
}
try testScheduleCatalog()
print("定时任务目录、旧版标题及增量恢复检查通过")

func testCompletionNotifications() throws {
  func chat(
    _ id: String, _ turn: String?, at: Int64 = 101, running: Bool = false,
    waiting: Int = 0, desktop: Bool = false
  ) -> Chat {
    Chat(
      id: id, project: "project", title: "Private title", mode: "parallel", last: "",
      thread: nil, desktop: desktop, readOnly: nil, busy: nil, pinned: nil,
      completion: turn.map { Completion(id: $0, at: at, desktop: desktop) },
      running: running, waiting: waiting, compactions: 0, used: 0, window: 0)
  }
  var tracker = CompletionTracker()
  let old = chat("a", "old", at: 80)
  let running = chat("b", nil, running: true)
  precondition(tracker.update([old, running], now: 100).isEmpty)
  let new = chat("b", "new")
  let desktop = chat("d", "new", desktop: true)
  let imported = chat("c", "late", at: 99, desktop: true)
  let frame = [old, new, imported, desktop]
  precondition(tracker.update(frame) == [new, desktop])
  let data = try JSONEncoder().encode(tracker)
  precondition(!String(decoding: data, as: UTF8.self).contains("Private title"))
  tracker = try JSONDecoder().decode(CompletionTracker.self, from: data)
  precondition(tracker.update(frame).isEmpty)
  precondition(tracker.update([old, chat("b", nil, waiting: 1)], now: 102).isEmpty)
  precondition(tracker.update([old, new, desktop], now: 103).isEmpty)  // restored thread
  precondition(tracker.update([old, new]).isEmpty)
  precondition(tracker.update([old, running]).isEmpty)
  let next = chat("b", "same-second")
  precondition(tracker.update([old, next]) == [next])
  precondition(tracker.update([old, chat("b", "older", at: 100)]).isEmpty)
  precondition(tracker.update([old, next]).isEmpty)
  precondition(CompletionTracker.key("one") != CompletionTracker.key("two"))
}

try testCompletionNotifications()
print("完成通知首次同步、历史导入、跨会话、取消排队、重连去重与同秒新轮次检查通过")

func testMergedNotifications() throws {
  func chat(
    _ id: String, _ turn: String? = nil, title: String = "任务 标题", running: Bool = false,
    waiting: Int = 0, busy: Bool = false
  ) -> Chat {
    Chat(
      id: id, project: "test", title: title, mode: "parallel", last: "",
      thread: nil, desktop: busy, readOnly: nil, busy: busy, pinned: nil,
      completion: turn.map { Completion(id: $0, at: 101) },
      running: running, waiting: waiting, compactions: 0, used: 0, window: 0)
  }
  func job(_ id: String, status: String = "completed", at: Int64 = 101) -> Job {
    Job(
      id: id, chat: "a", prompt: "private", status: status, compact: false, created: 95,
      finished: at, turn: id, error: nil, writerRetries: nil, attachments: nil)
  }
  let legacy = #"{"turns":{"a":{"id":"old","at":100}},"since":98}"#
  var tracker = try JSONDecoder().decode(CompletionTracker.self, from: Data(legacy.utf8))
  let a = chat("a", "last", title: "  单条\n  " + String(repeating: "🐶", count: 35))
  let b = chat("b", "last")
  tracker.update([chat("a", running: true, waiting: 3), chat("b", waiting: 1)])
  tracker.update([a, chat("b", waiting: 1)])
  precondition(tracker.next(merge: true).isEmpty)
  precondition(tracker.next(merge: false).map(\.chat) == ["a"])
  let data = try JSONEncoder().encode(tracker)
  precondition(!String(decoding: data, as: UTF8.self).contains("单条"))
  tracker = try JSONDecoder().decode(CompletionTracker.self, from: data)
  tracker.update([a, chat("b", busy: true)])
  precondition(tracker.next(merge: true).isEmpty)
  tracker.update([a, b])
  var remote = tracker
  precondition(remote.discardPending())
  remote.update([a, b])
  precondition(!remote.discardPending() && remote.next(merge: true).isEmpty)
  remote.update([chat("a", "next"), b])
  precondition(remote.next(merge: true).first?.previous == "last")
  let windows = tracker.next(merge: true)
  precondition(windows.map(\.chat) == ["a", "b"])
  let jobs = [
    job("older"), job("old"), job("first", at: 100), job("cancel", status: "canceled"),
    job("bad", status: "failed"), job("steer", status: "steered"), job("last"),
  ]
  precondition(!windows[0].needsOlder(jobs) && windows[0].needsOlder([job("last")]))
  let successes = windows[0].successes(in: jobs)
  precondition(successes.map(\.id) == ["first", "last"])
  let results = ["a": successes, "b": windows[1].results]
  let notice = CompletionNotice(pin: "pin", results: results, chats: [a, b])!
  precondition(notice.title == "已完成 3 个任务")
  precondition(notice.route.target == .queue(["a", "b"]))
  precondition(CompletionRoute(notice.route.info) == notice.route)
  precondition(CompletionRoute(["host": "pin", "queue": []]) == nil)
  precondition(CompletionRoute(["chat": "x"]) == nil)
  let single = CompletionNotice(pin: "pin", results: ["a": windows[0].results], chats: [a])!
  precondition(single.title == "单条 " + String(repeating: "🐶", count: 29) + "……")
  precondition(single.route.target == .chat("a"))
  precondition(CompletionRoute(["host": "pin", "chat": "a"]) == single.route)
  precondition(CompletionRoute(single.route.info) == single.route)
  for route in [single.route, notice.route] {
    var payload = route.info
    payload["aps"] = ["alert": ["title": "完成"], "sound": "default"] as [String: Any]
    let bytes = try JSONSerialization.data(withJSONObject: payload)
    let decoded = try JSONSerialization.jsonObject(with: bytes) as! [String: Any]
    precondition(CompletionRoute(decoded) == route)
  }
  precondition(CompletionNotice(pin: "pin", results: [:], chats: [a]) == nil)
  // No acknowledgement during an interrupted handoff. Rebuild the same request after launch.
  tracker = try JSONDecoder().decode(CompletionTracker.self, from: JSONEncoder().encode(tracker))
  tracker.update([b, a])
  precondition(windows == tracker.next(merge: true))
  tracker.acknowledge(windows, results: results)
  tracker.update([a, b])
  precondition(tracker.next(merge: true).isEmpty)
  tracker.update([chat("a", running: true), b])
  tracker.update([chat("a"), b])
  let failed = tracker.next(merge: true)
  let earlier = failed[0].successes(in: jobs + [job("also"), job("end", status: "failed")])
  precondition(earlier.map(\.id) == ["also"])
  tracker.acknowledge(failed, results: ["a": earlier])
  tracker.update([chat("a", "also"), b])
  precondition(tracker.next(merge: false).isEmpty)
  tracker.update([chat("a", "next"), b])
  let sending = tracker.next(merge: true)
  tracker.update([chat("a", "during"), b])
  tracker.acknowledge(sending, results: ["a": sending[0].results])
  let remaining = tracker.next(merge: true)
  precondition(remaining[0].previous == "next" && remaining[0].results.map(\.id) == ["during"])
  tracker.update([chat("a", "during"), chat("b", running: true)])
  tracker.update([b])
  precondition(tracker.next(merge: true).isEmpty)
}

try testMergedNotifications()
print("通知升级恢复、跨队列等待、同会话多任务计数、末项失败、标题截断及点击目标检查通过")
