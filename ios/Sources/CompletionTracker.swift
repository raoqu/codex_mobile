import Foundation

// A result can be read while it arrives, or remain unread across many reconnects.
// Notification delivery must therefore be independent of the read markers.
struct CompletionTracker: Codable, Equatable {
  private var turns = [String: Completion]()
  private var since: Int64?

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

  mutating func update(
    _ chats: [Chat], now: Int64 = Int64(Date().timeIntervalSince1970)
  ) -> [Chat] {
    let visible = Set(chats.map(\.id))
    let priorCount = turns.count
    turns = turns.filter { visible.contains($0.key) }
    let removed = priorCount > turns.count
    var results = [Chat]()
    for chat in chats {
      // The host temporarily omits completion while a new message is queued.
      // Keep the previous ID so canceling the queue can't replay that result.
      guard !chat.active, chat.waiting == 0, let done = chat.completion, !done.id.isEmpty else {
        continue
      }
      let previous = turns[chat.id]
      guard done.id != previous?.id, done.at >= (previous?.at ?? 0) else { continue }
      turns[chat.id] = done
      // First sync establishes a baseline. Ignore older imports, including
      // archived desktop threads that later reappear in the catalog.
      if let since, previous != nil || done.at >= since { results.append(chat) }
    }
    if since == nil || removed { since = now }
    return results
  }
}
