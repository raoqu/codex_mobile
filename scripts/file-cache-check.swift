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

  // Media capacity is measured in conversations, not files. Verify a
  // transition from latest to clicked-only, then removal of that visit.
  let latest = ViewedFileCache.Scope(images: ["c"], pdfs: ["c"])
  await cache.retainChats(["c"], on: "A", scope: latest)
  try Data("原件".utf8).write(to: source, options: .atomic)
  for n in 1...12 { await cache.store(source, for: key(n), as: .image) }
  await cache.store(source, for: key(13), as: .pdf)
  for n in 14...24 { try await store(key(n), "手动") }
  await check(key(14), nil)
  await check(key(15), "手动")
  cache = ViewedFileCache(directory: directory)
  await check(key(13), "原件")
  let clicked = ViewedFileCache.Scope(images: ["c"], pdfs: [])
  await cache.retainChats(["c"], on: "A", scope: clicked)
  await cache.store(source, for: key(13), as: .pdf)
  await check(key(13), nil)
  for n in 1...12 { await check(key(n), "原件") }
  let promoted = await cache.contains(key(24), as: .image)
  precondition(promoted)
  await cache.retainChats(["c"], on: "A", scope: .init(images: [], pdfs: []))
  await cache.store(source, for: key(1), as: .image)
  await check(key(1), nil)
  await check(key(24), nil)
  await check(key(15), "手动")
  await cache.retainChats(["c"], on: "A", scope: latest)
  await cache.store(source, for: key(1), as: .image)
  await cache.retainHosts(["B"])
  await check(key(1), nil)
  await check(key(15), nil)
  let empty = try files()
  precondition(empty.isEmpty)
}

try await checkViewedFiles()
print("文件 LRU、缩略图顺序、重启、主机隔离、淘汰与损坏恢复检查通过")

// File providers can report fractional progress before a whole item arrives.
func checkFileProgress() {
  let first = FileProgress("读取", .reading(0, 2), total: 1)
  precondition(first.fraction(0, 1) == nil)
  let source = Progress.discreteProgress(totalUnitCount: 4)
  first.units.addChild(source, withPendingUnitCount: 1)
  source.completedUnitCount = 2
  precondition(first.fraction(0, 1) == 0.25)
  let second = FileProgress("读取", .reading(1, 2), total: 100)
  precondition(second.fraction(0, 100) == 0.5)
  second.units.completedUnitCount = 100
  precondition(second.fraction(100, 100) == 1)
  for kind in [FileProgress.Kind.upload, .download] {
    let step = FileProgress("传输", kind)
    precondition(step.fraction(120, -1) == nil && step.fraction(0, 0) == nil)
    precondition(step.fraction(0, 400) == 0 && step.fraction(100, 400) == 0.25)
    precondition(step.fraction(410, 400) == 1)
  }
}
checkFileProgress()
print("文件读取和传输进度检查通过")
