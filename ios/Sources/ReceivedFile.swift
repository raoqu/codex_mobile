import CryptoKit
import ImageIO
import Photos
import QuickLook
import SwiftUI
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

// The system viewers need a real file with its original extension. Keep each
// download in a separate temporary directory, including same-name attachments.
final class ReceivedFile {
  let url: URL
  let isPhoto: Bool
  let text: String?
  let cached: Bool

  init(source: URL, name: String, length: Int64, preview: Bool, cached: Bool) throws {
    let manager = FileManager.default
    let folder = URL.temporaryDirectory.appending(
      path: UUID().uuidString, directoryHint: .isDirectory)
    self.cached = cached
    guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\\"),
      let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize,
      size <= 128 * 1024 * 1024,
      length == -1 || length == Int64(size)
    else { throw Failure("文件接收不完整，请重试") }
    url = folder.appending(component: name)
    try manager.createDirectory(at: folder, withIntermediateDirectories: false)
    do {
      if cached {
        try manager.copyItem(at: source, to: url)
      } else {
        try manager.moveItem(at: source, to: url)
      }
    } catch {
      try? manager.removeItem(at: folder)
      throw error
    }
    if !preview, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let kind = CGImageSourceGetType(source) as String?, UTType(kind)?.conforms(to: .image) == true
    {
      isPhoto = true
    } else {
      isPhoto = false
    }
    let type = UTType(filenameExtension: url.pathExtension)
    if !preview && size <= MarkdownDocument.previewLimit
      && (type?.conforms(to: .plainText) == true || type?.conforms(to: .sourceCode) == true
        || MarkdownDocument.supports(name)
        || ["json", "yaml", "yml", "log"].contains(url.pathExtension.lowercased()))
    {
      text = try? String(contentsOf: url, encoding: .utf8)
    } else {
      text = nil
    }
  }

  deinit { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

  func thumbnail() throws -> UIImage {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
      throw Failure("无法读取缩略图")
    }
    return try DraftFile.thumbnail(source, limit: 960)
  }

  func addToPhotos() async throws {
    let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
    guard status == .authorized || status == .limited else {
      throw Failure("请在系统设置中允许「二狗子」添加照片，或选择「存储到文件」。")
    }
    try await PHPhotoLibrary.shared().performChanges {
      PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: self.url, options: nil)
    }
  }
}

private struct QuickPreview: UIViewControllerRepresentable {
  let file: ReceivedFile
  final class Source: NSObject, QLPreviewControllerDataSource {
    let file: ReceivedFile
    init(_ file: ReceivedFile) { self.file = file }
    func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
    func previewController(_ controller: QLPreviewController, previewItemAt index: Int)
      -> QLPreviewItem
    { file.url as NSURL }
  }
  func makeCoordinator() -> Source { Source(file) }
  func makeUIViewController(context: Context) -> QLPreviewController {
    let controller = QLPreviewController()
    controller.dataSource = context.coordinator
    return controller
  }
  func updateUIViewController(_ controller: QLPreviewController, context: Context) {}
}

private struct ExportFile: UIViewControllerRepresentable {
  let file: ReceivedFile
  func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
    UIDocumentPickerViewController(forExporting: [file.url], asCopy: true)
  }
  func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
}

struct FileViewer: View {
  let file: ChatFile
  @EnvironmentObject private var client: Client
  @Environment(\.dismiss) private var dismiss
  @State private var received: ReceivedFile?
  @State private var failure: String?
  @State private var attempt = 0
  @State private var progress = FileProgress("正在读取文件")
  @State private var showPermissionHint = false
  @State private var exporting = false
  @State private var saving = false
  @State private var saved = false
  @State private var photoError: String?

  var body: some View {
    NavigationStack {
      Group {
        if let received {
          VStack(spacing: 0) {
            preview(received).frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack(spacing: 20) {
              if received.isPhoto {
                Button {
                  save(received)
                } label: {
                  Label(
                    saved ? "已保存" : "保存到相册", systemImage: saved ? "checkmark" : "photo.badge.plus")
                }.disabled(saving || saved)
              }
              Button {
                exporting = true
              } label: {
                Label("存储到文件", systemImage: "folder.badge.plus")
              }
            }.font(.callout.weight(.medium)).padding().frame(maxWidth: .infinity).background(.bar)
          }
          .sheet(isPresented: $exporting) { ExportFile(file: received).ignoresSafeArea() }
          .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
              if received.cached {
                Button {
                  self.received = nil
                  saved = false
                  attempt += 1
                } label: {
                  Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("从 Mac 重新下载")
                .disabled(saving || !client.online)
              }
              ShareLink(item: received.url) {
                Image(systemName: "square.and.arrow.up")
              }.accessibilityLabel("分享或用其他应用打开")
            }
          }
        } else if let failure {
          ContentUnavailableView {
            Label("无法接收文件", systemImage: "doc.badge.ellipsis")
          } description: {
            Text(failure)
          } actions: {
            Button("重试") { attempt += 1 }
          }
        } else {
          VStack(spacing: 12) {
            FileProgress.Bar(step: progress).frame(maxWidth: 360)
            if showPermissionHint, progress.kind == .download,
              (progress.task?.countOfBytesReceived ?? 0) == 0
            {
              Text("如果 Mac 弹出文件夹访问请求，请在 Mac 上允许 host 读取该文件夹。")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
          }.padding()
            .task {
              showPermissionHint = false
              try? await Task.sleep(for: .seconds(3))
              if !Task.isCancelled { showPermissionHint = true }
            }
        }
      }
      .navigationTitle(received?.url.lastPathComponent ?? file.name)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) { Button("完成") { dismiss() }.disabled(saving) }
      }
      .alert(
        "保存失败",
        isPresented: Binding(get: { photoError != nil }, set: { if !$0 { photoError = nil } })
      ) {
        Button("好") { photoError = nil }
      } message: {
        Text(photoError ?? "")
      }
    }
    .interactiveDismissDisabled(saving)
    // Sharing a file back to this app may open a different chat behind the viewer.
    .onChange(of: client.data.selected) { _, _ in dismiss() }
    .task(id: attempt) {
      guard received == nil else { return }
      failure = nil
      do {
        received = try await client.receive(file, preview: false, reload: attempt > 0) {
          progress = $0
        }
      } catch {
        if !Task.isCancelled { failure = error.localizedDescription }
      }
    }
  }

  @ViewBuilder
  private func preview(_ received: ReceivedFile) -> some View {
    if let text = received.text, MarkdownDocument.supports(received.url.lastPathComponent) {
      MarkdownPreview(text: text).accessibilityIdentifier("markdown-file")
    } else if let text = received.text {
      ScrollView {
        Text(verbatim: text).font(.body).textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading).padding()
      }
    } else if QLPreviewController.canPreview(received.url as NSURL) {
      QuickPreview(file: received)
    } else {
      ContentUnavailableView {
        Label("已接收文件", systemImage: file.symbol)
      } description: {
        Text("此格式暂不支持预览。点右上角分享，选择其他应用打开，或存储到「文件」。")
      }
    }
  }

  private func save(_ received: ReceivedFile) {
    saving = true
    Task {
      defer { saving = false }
      do {
        try await received.addToPhotos()
        saved = true
      } catch {
        photoError = error.localizedDescription
      }
    }
  }
}
