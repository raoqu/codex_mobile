import ImageIO
import Photos
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

// The system viewers need a real file with its original extension. Keep each
// download in a separate temporary directory, including same-name attachments.
final class ReceivedFile {
  let url: URL
  let photoResource: PHAssetResourceType?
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
    let type = UTType(filenameExtension: url.pathExtension)
    if !preview, type?.conforms(to: .movie) == true {
      photoResource = .video
    } else if !preview, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let kind = CGImageSourceGetType(source) as String?, UTType(kind)?.conforms(to: .image) == true
    {
      photoResource = .photo
    } else {
      photoResource = nil
    }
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

  convenience init(draft: DraftFile) throws {
    let source = URL.temporaryDirectory.appending(component: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: source) }
    try draft.data.write(to: source, options: .withoutOverwriting)
    try self.init(
      source: source, name: draft.name, length: Int64(draft.data.count), preview: false,
      cached: false)
  }

  deinit { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

  func matches(_ media: ViewedFileCache.Media) -> Bool {
    if media == .image { return photoResource == .photo }
    guard url.pathExtension.lowercased() == "pdf", let file = try? FileHandle(forReadingFrom: url)
    else { return false }
    defer { try? file.close() }
    return (try? file.read(upToCount: 5)) == Data("%PDF-".utf8)
  }

  func thumbnail() throws -> UIImage {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
      throw Failure("无法读取缩略图")
    }
    return try DraftFile.thumbnail(source, limit: 960)
  }

  func addToPhotos() async throws {
    guard let photoResource else { throw Failure("此文件不支持保存到相册。") }
    let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
    guard status == .authorized || status == .limited else {
      throw Failure("请在系统设置中允许「二狗子」添加照片和视频，或选择「存储到文件」。")
    }
    do {
      try await PHPhotoLibrary.shared().performChanges {
        PHAssetCreationRequest.forAsset().addResource(
          with: photoResource, fileURL: self.url, options: nil)
      }
    } catch {
      throw Failure("无法存入相册。请检查文件格式和剩余空间，或选择「存储到文件」。\n\(error.localizedDescription)")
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

struct ExportFile: UIViewControllerRepresentable {
  let file: ReceivedFile
  func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
    UIDocumentPickerViewController(forExporting: [file.url], asCopy: true)
  }
  func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
}

struct SaveToPhotos: View {
  let file: ReceivedFile
  @Binding var saving: Bool
  @Binding var saved: Bool
  @State private var photoError: String?

  var body: some View {
    Button {
      saving = true
      Task {
        defer { saving = false }
        do {
          try await file.addToPhotos()
          saved = true
        } catch { photoError = error.localizedDescription }
      }
    } label: {
      Label(saved ? "已保存" : "保存到相册", systemImage: saved ? "checkmark" : "arrow.down.to.line")
    }
    .disabled(saving || saved)
    .alert(
      "保存失败",
      isPresented: Binding(get: { photoError != nil }, set: { if !$0 { photoError = nil } })
    ) {
      Button("好") { photoError = nil }
    } message: {
      Text(photoError ?? "")
    }
  }
}

struct FileViewer: View {
  let file: ChatFile
  var image = false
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

  var body: some View {
    Group {
      if image, let received, received.photoResource == .photo {
        PhotoPreview(file: received, online: client.online, reload: reload)
      } else if image, received == nil {
        ZStack(alignment: .topTrailing) {
          Color.black.ignoresSafeArea()
          waiting.frame(maxWidth: .infinity, maxHeight: .infinity)
          Button("完成") { dismiss() }.padding()
        }.preferredColorScheme(.dark).tint(.white).statusBarHidden()
      } else {
        document
      }
    }
    .presentationBackground(image ? Color.clear : Color(uiColor: .systemBackground))
    .onOpenURL { url in
      if IncomingShare.identifier(url) != nil { dismiss() }
    }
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

  private func reload() {
    received = nil
    saved = false
    attempt += 1
  }

  private var document: some View {
    NavigationStack {
      Group {
        if let received {
          VStack(spacing: 0) {
            preview(received).frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack(spacing: 20) {
              if received.photoResource != nil {
                SaveToPhotos(file: received, saving: $saving, saved: $saved)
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
                  reload()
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
        } else {
          waiting
        }
      }
      .navigationTitle(received?.url.lastPathComponent ?? file.name)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) { Button("完成") { dismiss() }.disabled(saving) }
      }
    }
    .interactiveDismissDisabled(saving)
  }

  @ViewBuilder private var waiting: some View {
    if let failure {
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
}
