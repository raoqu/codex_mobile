import Foundation

// Only the two signed targets can publish or claim a batch. The wake-up URL
// carries a UUID, never a file path, a prompt, a destination or a send flag.
final class IncomingShare: Hashable {
  let id: UUID
  let destination: ShareDestination
  let text: String
  let hasLinks: Bool
  let files: [DraftFile]
  @MainActor private(set) var automatic: Bool

  static func == (lhs: IncomingShare, rhs: IncomingShare) -> Bool { lhs.id == rhs.id }
  func hash(into hasher: inout Hasher) { hasher.combine(id) }

  private struct Item: Codable {
    let name: String
    let originalName: String?
    let size: Int
  }

  private struct Ticket: Codable {
    let created: Date
    let host: String
    let action: String
    let project: String
    let prompt: String?
    let links: [URL]
    let items: [Item]
    let automatic: Bool

    func target() throws -> ShareDestination {
      guard
        let target = try ShareDestination.readAll().first(where: {
          $0.id == action && $0.pair.fileCacheID == host && $0.project.id == project
            && $0.template?.prompt == prompt
        })
      else { throw Failure("分享设置已更改，请重新选择主机或快捷功能。") }
      return target
    }
  }

  private init(id: UUID, ticket: Ticket, destination: ShareDestination, files: [DraftFile]) {
    self.id = id
    self.destination = destination
    self.files = files
    text = ticket.links.map { $0.absoluteString + " " }.joined() + (ticket.prompt ?? "")
    hasLinks = !ticket.links.isEmpty
    automatic = ticket.automatic
  }

  @MainActor func consumeSend() -> Bool {
    defer { automatic = false }
    return automatic
  }

  func isCurrent() throws -> Bool {
    try ShareDestination.readAll().contains {
      $0.id == destination.id && $0.pair.fileCacheID == destination.pair.fileCacheID
        && $0.project.id == destination.project.id
        && $0.template?.prompt == destination.template?.prompt
    }
  }

  private static let lifetime: TimeInterval = 1800
  private static let manager = FileManager.default

  private static func inbox() throws -> URL {
    guard let group = Bundle.main.object(forInfoDictionaryKey: "ShareContainer") as? String,
      let container = manager.containerURL(forSecurityApplicationGroupIdentifier: group)
    else { throw Failure("无法打开本机分享目录，请检查应用和扩展的签名。") }
    let root = container.appending(
      path: "Library/Caches/IncomingShares", directoryHint: .isDirectory)
    try manager.createDirectory(
      at: root, withIntermediateDirectories: true,
      attributes: [.protectionKey: FileProtectionType.complete])
    return root
  }

  static func cleanExpired() {
    guard let root = try? inbox(),
      let entries = try? manager.contentsOfDirectory(
        at: root, includingPropertiesForKeys: [.contentModificationDateKey])
    else { return }
    for entry in entries {
      if let date = try? entry.resourceValues(forKeys: [.contentModificationDateKey])
        .contentModificationDate,
        -date.timeIntervalSinceNow > lifetime
      {
        try? manager.removeItem(at: entry)
      }
    }
  }

  private static func url(_ id: UUID) -> URL {
    SharedChat.url.appending(path: id.uuidString)
  }

  static func identifier(_ url: URL) -> UUID? {
    guard let id = UUID(uuidString: url.lastPathComponent), url == Self.url(id) else { return nil }
    return id
  }

  static func stage(
    _ destination: ShareDestination, links: [URL], files: [DraftFile], automatic: Bool
  ) throws -> URL {
    cleanExpired()
    let id = UUID()
    let root = try inbox()
    let writing = root.appending(path: id.uuidString + ".writing")
    defer { try? manager.removeItem(at: writing) }
    try manager.createDirectory(
      at: writing, withIntermediateDirectories: false,
      attributes: [.protectionKey: FileProtectionType.complete])
    let ticket = Ticket(
      created: Date(), host: destination.pair.fileCacheID, action: destination.id,
      project: destination.project.id, prompt: destination.template?.prompt, links: links,
      items: files.map { Item(name: $0.name, originalName: $0.originalName, size: $0.data.count) },
      automatic: automatic)
    _ = try ticket.target()
    for (index, file) in files.enumerated() {
      try Task.checkCancellation()
      try file.data.write(
        to: writing.appending(path: String(index)), options: .completeFileProtection)
    }
    try JSONEncoder().encode(ticket).write(
      to: writing.appending(path: "manifest"), options: .completeFileProtection)
    try manager.moveItem(at: writing, to: root.appending(path: id.uuidString))
    return url(id)
  }

  static func discard(_ url: URL) {
    guard let id = identifier(url), let root = try? inbox() else { return }
    try? manager.removeItem(at: root.appending(path: id.uuidString))
  }

  // Rename before reading so duplicate scene events cannot dispatch twice.
  static func take(_ id: UUID) throws -> IncomingShare? {
    let root = try inbox()
    let pending = root.appending(path: id.uuidString)
    let reading = root.appending(path: id.uuidString + ".reading")
    do {
      try manager.moveItem(at: pending, to: reading)
    } catch {
      if !manager.fileExists(atPath: pending.path) { return nil }
      throw error
    }
    defer { try? manager.removeItem(at: reading) }
    let ticket = try JSONDecoder().decode(
      Ticket.self, from: Data(contentsOf: reading.appending(path: "manifest")))
    guard (0...lifetime).contains(-ticket.created.timeIntervalSinceNow) else {
      throw Failure("分享内容已过期，请重新分享。")
    }
    let destination = try ticket.target()
    guard (1...DraftFile.maximumCount).contains(ticket.items.count + ticket.links.count),
      ticket.links.allSatisfy(\.isWebLink)
    else { throw Failure("分享内容无效，请重新分享。") }
    var total = 0
    var files = [DraftFile]()
    for (index, item) in ticket.items.enumerated() {
      guard (0...DraftFile.maximumSize).contains(item.size),
        total + item.size <= DraftFile.maximumTotal
      else { throw Failure("分享的附件超出大小限制。") }
      let data = try Data(contentsOf: reading.appending(path: String(index)))
      guard data.count == item.size else { throw Failure("附件不完整，请重新分享。") }
      var file = try DraftFile.document(data, named: item.name)
      file.originalName = item.originalName
      files.append(file)
      total += item.size
    }
    return IncomingShare(id: id, ticket: ticket, destination: destination, files: files)
  }
}
