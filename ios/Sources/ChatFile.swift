import CryptoKit
import Foundation
import UniformTypeIdentifiers

struct ChatFile: Identifiable, Equatable {
  let chat, job, ref, name: String
  let hasCitation: Bool
  var id: String { ref }
  var type: UTType { UTType(filenameExtension: (name as NSString).pathExtension) ?? .data }
  var symbol: String { Self.symbol(for: name) }
  static func symbol(for name: String) -> String {
    let type = UTType(filenameExtension: (name as NSString).pathExtension) ?? .data
    if type.conforms(to: .image) { return "photo" }
    if type.conforms(to: .pdf) { return "doc.richtext" }
    if type.conforms(to: .archive) { return "doc.zipper" }
    if type.conforms(to: .movie) { return "film" }
    if type.conforms(to: .audio) { return "waveform" }
    if type.conforms(to: .spreadsheet) { return "tablecells" }
    if type.conforms(to: .presentation) { return "rectangle.on.rectangle" }
    return "doc.text"
  }

  init?(job: Job, attachment: Attachment, index: Int) {
    guard let key = attachment.ref ?? attachment.batch.map({ "\($0)-\(index)" }) else { return nil }
    self.job = job.id
    chat = job.chat
    ref = key
    name = attachment.name
    hasCitation = false
  }

  init?(job: Job, url: URL) {
    let scheme = url.scheme?.lowercased()
    guard scheme == nil || scheme == "file" || scheme == "sandbox",
      (url.host ?? "").isEmpty || (scheme == "file" && url.host == "localhost"),
      !url.path.isEmpty
    else { return nil }
    self.job = job.id
    chat = job.chat
    let path = url.path(percentEncoded: false)
    hasCitation = url.fragment == "codex-file-citation"
    ref = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
    name = url.lastPathComponent.replacingOccurrences(
      of: #":[0-9]+(:[0-9]+)?$"#, with: "", options: .regularExpression)
  }

  init(job: Job, visualization: Visualization) {
    self.job = job.id
    chat = job.chat
    let digest = SHA256.hash(data: Data(visualization.path.utf8))
    ref = "visualize-" + digest.map { String(format: "%02x", $0) }.joined()
    name = (visualization.path as NSString).lastPathComponent
    hasCitation = false
  }

  var isVisualization: Bool { ref.hasPrefix("visualize-") }
}

extension ChatFile {
  func cacheKey(host: String) -> ViewedFileCache.Key {
    ViewedFileCache.Key(host: host, chat: chat, job: job, ref: ref)
  }
}
