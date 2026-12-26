import Foundation

// One ordered index for the app's paired hosts. Only the viewer promotes
// entries. Scrolling through a transcript can reuse an original without
// displacing the files the user actually opened.
actor ViewedFileCache {
  struct Key: Codable, Equatable {
    let host, chat, job, ref: String
  }

  private struct Entry: Codable, Equatable {
    let key: Key
    let id: UUID
    let name: String
    let size: Int
  }

  private let directory: URL
  private let capacity = 10
  private let manager = FileManager.default
  private var entries: [Entry] = []
  private var loaded = false
  private var index: URL { directory.appending(component: "index.json") }

  init(directory: URL = URL.cachesDirectory.appending(path: "ViewedFiles-v1")) {
    self.directory = directory
  }

  private func location(_ entry: Entry) -> URL {
    directory.appending(component: entry.id.uuidString)
  }

  private func valid(_ entry: Entry) -> Bool {
    guard
      let info = try? location(entry).resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
    else { return false }
    return info.isRegularFile == true && info.fileSize == entry.size
  }

  private func load() {
    guard !loaded else { return }
    loaded = true
    if let bytes = try? Data(contentsOf: index),
      let saved = try? JSONDecoder().decode([Entry].self, from: bytes)
    {
      entries = Array(saved.filter(valid).suffix(capacity))
    }
    // A purge or interrupted write can leave a partial cache. Never use
    // the original filename or any host-supplied path as an on-disk key.
    let keep = Set(entries.map { $0.id.uuidString })
    for name in (try? manager.contentsOfDirectory(atPath: directory.path)) ?? []
    where UUID(uuidString: name) != nil && !keep.contains(name) {
      try? manager.removeItem(at: directory.appending(component: name))
    }
  }

  private func update(_ next: [Entry]) {
    guard next != entries else { return }
    let removed = entries.filter { !next.contains($0) }
    entries = next
    do {
      try JSONEncoder().encode(entries).write(to: index, options: .atomic)
    } catch {
      // A full disk must not block opening a file or resurrect an old index.
      try? manager.removeItem(at: index)
    }
    for entry in removed { try? manager.removeItem(at: location(entry)) }
  }

  // Materialize an independent viewer file before another lookup can evict it.
  func read<T>(
    _ key: Key, preview: Bool, materialize: (URL, String, Int) throws -> T
  ) -> T? {
    load()
    guard !Task.isCancelled, let i = entries.firstIndex(where: { $0.key == key }) else {
      return nil
    }
    let entry = entries[i]
    guard valid(entry) else {
      update(entries.filter { $0.key != key })
      return nil
    }
    guard let result = try? materialize(location(entry), entry.name, entry.size), !Task.isCancelled
    else { return nil }
    if !preview && i != entries.count - 1 {
      update(entries.filter { $0.key != key } + [entry])
    }
    return result
  }

  func store(_ source: URL, for key: Key) {
    load()
    guard !Task.isCancelled else { return }
    let id = UUID()
    let target = directory.appending(component: id.uuidString)
    do {
      try manager.createDirectory(at: directory, withIntermediateDirectories: true)
      try manager.copyItem(at: source, to: target)
      try Task.checkCancellation()
      // The source URL may have cached attributes from an earlier download.
      let info = try target.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
      guard info.isRegularFile == true, let size = info.fileSize else {
        throw CocoaError(.fileReadCorruptFile)
      }
      let entry = Entry(key: key, id: id, name: source.lastPathComponent, size: size)
      let other = entries.filter { $0.key != key && valid($0) }
      update(Array((other + [entry]).suffix(capacity)))
    } catch {
      try? manager.removeItem(at: target)
    }
  }

  func retainHosts(_ hosts: Set<String>) {
    load()
    update(entries.filter { hosts.contains($0.key.host) })
  }

  func retainChats(_ chats: Set<String>, on host: String) {
    load()
    update(entries.filter { $0.key.host != host || chats.contains($0.key.chat) })
  }
}
