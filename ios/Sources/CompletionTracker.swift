import Foundation

// The catalog announces only the final turn of an idle chat. A queue can
// contain several successful turns in that chat, even across a reconnect.
struct CompletionWindow: Codable, Equatable {
  let chat: String
  let previous: String?
  let since: Int64
  var results: [Completion] = []

  private func timestamp(_ job: Job) -> Int64 {
    job.finished ?? Int64(exactly: job.created.rounded(.down)) ?? 0
  }

  func successes(in jobs: [Job]) -> [Completion] {
    var catalog: [String: Completion] = [:]
    for result in results { catalog[result.id] = result }
    var known = Set<String>()
    var found = [Completion]()
    for job in jobs.reversed() where job.chat == chat {
      let id = job.turn ?? job.id
      if id == previous { break }
      let at = catalog[id]?.at ?? timestamp(job)
      guard job.status == "completed", !id.isEmpty, at >= since, known.insert(id).inserted
      else { continue }
      found.append(catalog[id] ?? Completion(id: id, at: at))
    }
    // Timeline order breaks ties when multiple turns share one timestamp.
    found.reverse()
    found.append(contentsOf: results.filter { known.insert($0.id).inserted })
    return found.sorted { $0.at < $1.at }
  }

  func needsOlder(_ jobs: [Job]) -> Bool {
    !jobs.contains {
      ($0.turn ?? $0.id) == previous
        || ($0.status == "completed" && timestamp($0) < since)
    }
  }
}

struct CompletionRoute: Equatable {
  let pin: String
  enum Target: Equatable {
    case chat(String)
    case queue([String])
  }
  let target: Target

  init(pin: String, target: Target) {
    self.pin = pin
    self.target = target
  }

  init?(_ info: [AnyHashable: Any]) {
    guard let pin = info["host"] as? String, !pin.isEmpty else { return nil }
    self.pin = pin
    if let chat = info["chat"] as? String, !chat.isEmpty {
      target = .chat(chat)
    } else if let chats = info["queue"] as? [String], !chats.isEmpty {
      target = .queue(chats)
    } else {
      return nil
    }
  }

  var info: [String: Any] {
    switch target {
    case .chat(let chat): return ["host": pin, "chat": chat]
    case .queue(let chats): return ["host": pin, "queue": chats]
    }
  }
}

struct CompletionNotice {
  let route: CompletionRoute
  let title, body, key: String

  init?(pin: String, results: [String: [Completion]], chats: [Chat]) {
    let ids = results.keys.filter { results[$0]?.isEmpty == false }.sorted()
    let count = results.values.reduce(0) { $0 + $1.count }
    guard let id = ids.first, let chat = chats.first(where: { $0.id == id }) else { return nil }
    key = ([pin] + ids.flatMap { id in (results[id] ?? []).map { id + ":" + $0.id }.sorted() })
      .joined(separator: "\n")
    if count == 1 {
      let line = chat.title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
      title = line.isEmpty ? "未命名会话" : String(line.prefix(32)) + (line.count > 32 ? "……" : "")
      body = "任务已完成，轻点查看会话。"
      route = CompletionRoute(pin: pin, target: .chat(id))
    } else {
      title = "已完成 \(count) 个任务"
      body = "队列已清空，轻点查看任务列表。"
      route = CompletionRoute(pin: pin, target: .queue(ids))
    }
  }
}

// A result can be read while it arrives, or remain unread across many reconnects.
// Notification delivery must therefore be independent of the read markers.
struct CompletionTracker: Codable, Equatable {
  private var turns = [String: Completion]()
  private var since: Int64?
  // Optional for upgrades from the original two-field tracker. No titles,
  // prompts or replies are stored. Only acknowledge after notification handoff.
  private var pending: [String: CompletionWindow]?
  private var active: Set<String>?

  static func key(_ pin: String) -> String { "completionNotifications." + pin }

  static func load(_ pin: String) -> Self {
    guard let data = UserDefaults.standard.data(forKey: key(pin)),
      let tracker = try? JSONDecoder().decode(Self.self, from: data)
    else { return Self() }
    return tracker
  }

  func save(_ pin: String) {
    if let data = try? JSONEncoder().encode(self) {
      UserDefaults.standard.set(data, forKey: Self.key(pin))
    }
  }

  // Keep the same baseline if a Mac switches back to local notifications.
  mutating func discardPending() -> Bool {
    guard let pending, !pending.isEmpty else { return false }
    self.pending = [:]
    return true
  }

  func next(merge: Bool) -> [CompletionWindow] {
    if merge, let active, !active.isEmpty { return [] }
    guard let pending, !pending.isEmpty else { return [] }
    let windows = pending.values.sorted { $0.chat < $1.chat }
    return merge ? windows : Array(windows.prefix(1))
  }

  mutating func acknowledge(_ windows: [CompletionWindow], results: [String: [Completion]]) {
    for window in windows {
      guard let current = pending?[window.chat], current.results.starts(with: window.results)
      else { continue }
      let added = current.results.dropFirst(window.results.count)
      if let last = results[window.chat]?.last, !added.isEmpty {
        // A new result arrived while iOS was accepting the older notification.
        pending?[window.chat] = CompletionWindow(
          chat: window.chat, previous: last.id, since: last.at, results: Array(added))
      } else {
        pending?[window.chat] = nil
        // A failed final task can hide earlier successful tasks in the catalog.
        if let last = results[window.chat]?.last, last.id != turns[window.chat]?.id {
          turns[window.chat] = last
        }
      }
    }
  }

  @discardableResult
  mutating func update(
    _ chats: [Chat], now: Int64 = Int64(Date().timeIntervalSince1970)
  ) -> [Chat] {
    let visible = Set(chats.map(\.id))
    let priorCount = turns.count
    turns = turns.filter { visible.contains($0.key) }
    pending = (pending ?? [:]).filter { visible.contains($0.key) }
    let removed = priorCount > turns.count
    let running = Set(chats.lazy.filter { $0.active || $0.waiting > 0 }.map(\.id))
    var results = [Chat]()
    for chat in chats where !running.contains(chat.id) {
      // Keep the previous ID while busy so canceling a queued task can't
      // replay the old success. Inspect history if the final task failed.
      let previous = turns[chat.id]
      if let done = chat.completion, !done.id.isEmpty {
        guard done.id != previous?.id, done.at >= (previous?.at ?? 0) else { continue }
        turns[chat.id] = done
        guard let since, previous != nil || done.at >= since else { continue }
        results.append(chat)
      } else if active?.contains(chat.id) != true {
        continue
      }
      guard let since else { continue }
      var window =
        pending?[chat.id]
        ?? CompletionWindow(
          chat: chat.id, previous: previous?.id, since: previous?.at ?? since)
      if let done = chat.completion, !done.id.isEmpty { window.results.append(done) }
      pending?[chat.id] = window
    }
    active = running
    if since == nil || removed { since = now }
    return results
  }
}
