import Foundation

// Exercise the on-disk cache without a paired device or a live host.
func checkViewedFiles() async throws {
  let manager = FileManager.default
  let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
  try manager.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? manager.removeItem(at: root) }
  let directory = root.appending(path: "Cache")
  let source = root.appending(component: "同名 文件.txt")
  var cache = ViewedFileCache(directory: directory)
  typealias Key = ViewedFileCache.Key
  func key(_ n: Int, host: String = "A", chat: String = "c", job: String = "j") -> Key {
    Key(host: host, chat: chat, job: job, ref: String(n))
  }
  func store(_ key: Key, _ text: String) async throws {
    try Data(text.utf8).write(to: source, options: .atomic)
    await cache.store(source, for: key)
  }
  func check(_ key: Key, _ text: String?, preview: Bool = false) async {
    let value = await cache.read(key, preview: preview) { url, name, size in
      precondition(name == source.lastPathComponent)
      let bytes = try Data(contentsOf: url)
      precondition(bytes.count == size)
      return String(decoding: bytes, as: UTF8.self)
    }
    precondition(value == text, "错误的缓存内容 \(key)")
  }
  func files() throws -> [URL] {
    try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
      .filter { $0.lastPathComponent != "index.json" }
  }

  for n in 1...10 { try await store(key(n), "文件 \(n)") }
  await check(key(1), "文件 1")
  await check(key(2), "文件 2", preview: true)
  cache = ViewedFileCache(directory: directory)
  try await store(key(11, host: "B"), "B")
  await check(key(2), nil)
  await check(key(1), "文件 1")
  for n in 3...10 { await check(key(n), "文件 \(n)") }
  let count = try files().count
  precondition(count == 10)
  await check(key(11), nil)
  await check(key(1, chat: "other"), nil)
  await check(key(1, job: "other"), nil)
  try await store(key(1), "新内容")
  await cache.store(root.appending(component: "missing"), for: key(1))
  await check(key(1), "新内容")
  await check(key(11, host: "B"), "B")
  await cache.retainChats([], on: "A")
  await check(key(1), nil)
  await check(key(11, host: "B"), "B")
  let remaining = try files()
  precondition(remaining.count == 1)
  try Data().write(to: remaining[0])
  await check(key(11, host: "B"), nil)
  try await store(key(1), "重试")
  try manager.removeItem(at: directory)
  await check(key(1), nil)
  try await store(key(1), "恢复")
  await check(key(1), "恢复")
  try Data("broken".utf8).write(to: directory.appending(component: "index.json"))
  cache = ViewedFileCache(directory: directory)
  await check(key(1), nil)
  try await store(key(1), "主机 A")
  try await store(key(1, host: "B"), "主机 B")
  await cache.retainHosts(["B"])
  cache = ViewedFileCache(directory: directory)
  await check(key(1), nil)
  await check(key(1, host: "B"), "主机 B")
  let final = try files()
  precondition(final.count == 1)
}

try await checkViewedFiles()
print("文件 LRU、缩略图顺序、重启、主机隔离、淘汰与损坏恢复检查通过")
