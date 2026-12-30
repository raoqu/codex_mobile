import Foundation

// All originals use one index. Automatic media follows conversation windows.
// Other explicitly opened documents have their own small LRU.
actor ViewedFileCache {
  struct Key: Codable, Hashable {
    let host, chat, job, ref: String
  }

  enum Media: String, Codable { case image, pdf }

  struct Scope: Equatable {
    let images, pdfs: Set<String>

    func contains(_ chat: String, _ media: Media) -> Bool {
      (media == .pdf ? pdfs : images).contains(chat)
    }
  }

  private struct Entry: Codable, Equatable {
    let key: Key
    let id: UUID
    let name: String
    let size: Int
    var media: Media?
  }

  private let directory: URL
  private let manualCapacity = 10
  private var scopes = [String: Scope]()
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
      entries = limited(saved.filter(valid))
    }
    // A purge or interrupted write can leave a partial cache. Never use
    // the original filename or any host-supplied path as an on-disk key.
    let keep = Set(entries.map { $0.id.uuidString })
    for name in (try? manager.contentsOfDirectory(atPath: directory.path)) ?? []
    where UUID(uuidString: name) != nil && !keep.contains(name) {
      try? manager.removeItem(at: directory.appending(component: name))
    }
  }

  private func limited(_ candidates: [Entry]) -> [Entry] {
    var manual = 0
    return candidates.reversed().filter { entry in
      if entry.media != nil { return true }
      manual += 1
      return manual <= manualCapacity
    }.reversed()
  }

  private func update(_ next: [Entry]) {
    guard next != entries else { return }
    let retained = Set(next.map(\.id))
    let removed = entries.filter { !retained.contains($0.id) }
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
    if !preview && entry.media == nil && i != entries.count - 1 {
      update(entries.filter { $0.key != key } + [entry])
    }
    return result
  }

  func contains(_ key: Key, as media: Media) -> Bool {
    load()
    guard let i = entries.firstIndex(where: { $0.key == key }), valid(entries[i]) else {
      return false
    }
    // Promote a previously opened original without another download.
    if entries[i].media == nil, scopes[key.host]?.contains(key.chat, media) == true {
      var next = entries
      next[i].media = media
      update(next)
    }
    return true
  }

  func store(_ source: URL, for key: Key, as media: Media? = nil) {
    load()
    guard !Task.isCancelled else { return }
    if let media {
      guard scopes[key.host]?.contains(key.chat, media) == true,
        !contains(key, as: media)
      else { return }
    }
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
      let prior = entries.first { $0.key == key }
      let entry = Entry(
        key: key, id: id, name: source.lastPathComponent, size: size,
        media: media ?? prior?.media)
      update(limited(entries.filter { $0.key != key } + [entry]))
    } catch {
      try? manager.removeItem(at: target)
    }
  }

  func retainHosts(_ hosts: Set<String>) {
    load()
    scopes = scopes.filter { hosts.contains($0.key) }
    update(entries.filter { hosts.contains($0.key.host) })
  }

  func retainChats(_ chats: Set<String>, on host: String, scope: Scope? = nil) {
    load()
    if let scope { scopes[host] = scope }
    update(
      entries.filter { entry in
        guard entry.key.host == host else { return true }
        guard chats.contains(entry.key.chat) else { return false }
        guard let media = entry.media, let scope else { return true }
        return scope.contains(entry.key.chat, media)
      })
  }
}
