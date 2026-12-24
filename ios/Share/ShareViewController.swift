import ImageIO
import SwiftUI
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
  override func viewDidLoad() {
    super.viewDidLoad()
    guard let context = extensionContext else { return }
    let items = context.inputItems.compactMap { $0 as? NSExtensionItem }
    let providers = items.flatMap { $0.attachments ?? [] }
    let host = UIHostingController(
      rootView: ShareEntry(providers: providers) { [weak context] sent in
        if sent {
          context?.completeRequest(returningItems: nil)
        } else {
          context?.cancelRequest(withError: CocoaError(.userCancelled))
        }
      })
    addChild(host)
    host.view.frame = view.bounds
    host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    view.addSubview(host.view)
    host.didMove(toParent: self)
  }
}

private struct ShareEntry: View {
  let providers: [NSItemProvider]
  let finish: (Bool) -> Void
  @State private var destination: ShareDestination?
  @State private var client: Client?
  @State private var error: String?

  var body: some View {
    NavigationStack {
      if let destination, let client {
        NewConversation(
          project: destination.project,
          share: .init(destination: destination, load: loadFiles, cancel: { finish(false) })
        ) { _ in finish(true) }
        .environmentObject(client)
      } else if let error {
        ContentUnavailableView(
          "无法接收分享", systemImage: "square.and.arrow.down", description: Text(error)
        )
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("取消") { finish(false) }
          }
        }
      }
    }
    .tint(.iris)
    .task {
      guard destination == nil else { return }
      do {
        guard let target = try ShareDestination.read() else {
          throw Failure("请先在 Codex Mobile 连接主机，并检查「统计」中的分享设置。")
        }
        client = Client(sharing: target.pair)
        destination = target
      } catch { self.error = error.localizedDescription }
    }
  }

  private func loadFiles() async throws -> [DraftFile] {
    guard !providers.isEmpty else { throw Failure("没有收到文件，请重新分享。") }
    guard providers.count <= DraftFile.maximumCount else { throw Failure("每次最多分享 8 个附件。") }
    var attachments = [DraftFile]()
    for provider in providers {
      try Task.checkCancellation()
      let file = try await DraftFile.shared(by: provider)
      guard attachments.reduce(file.data.count, { $0 + $1.data.count }) <= DraftFile.maximumTotal
      else { throw Failure("已选附件合计超过 32 MB，请减少附件。") }
      attachments.append(file)
    }
    return attachments
  }
}

extension DraftFile {
  // Provider-owned URLs expire when the completion handler returns. Read
  // each representation there and never retain a URL or trust a remote link.
  static func shared(by provider: NSItemProvider) async throws -> DraftFile {
    let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
    let type =
      types.first { $0.conforms(to: .image) || $0.conforms(to: .movie) }
      ?? types.first { $0.conforms(to: .data) && !$0.conforms(to: .url) }
    guard let type else {
      guard provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
      else { throw Failure("请分享照片、视频或文件。") }
      return try await withCheckedThrowingContinuation { continuation in
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) {
          item, error in
          continuation.resume(
            with: Result {
              guard let url = item as? URL, url.isFileURL else {
                throw error ?? Failure("无法打开分享的文件。")
              }
              return try sharedFile(
                url, type: UTType(filenameExtension: url.pathExtension) ?? .data)
            })
        }
      }
    }
    let suggested = provider.suggestedName
    return try await withCheckedThrowingContinuation { continuation in
      provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
        continuation.resume(
          with: Result {
            guard let url, url.isFileURL else { throw error ?? Failure("无法读取分享的附件。") }
            return try sharedFile(url, type: type, suggested: suggested)
          })
      }
    }
  }

  private static func sharedFile(_ url: URL, type: UTType, suggested: String? = nil) throws
    -> DraftFile
  {
    var name = url.lastPathComponent
    if let suggested, !suggested.isEmpty { name = (suggested as NSString).lastPathComponent }
    if (name as NSString).pathExtension.isEmpty {
      let suffix = url.pathExtension.isEmpty ? type.preferredFilenameExtension : url.pathExtension
      if let suffix { name += "." + suffix }
    }
    let format =
      type == .data ? UTType(filenameExtension: (name as NSString).pathExtension) ?? type : type
    if format.conforms(to: .image), format != .gif {
      let scoped = url.startAccessingSecurityScopedResource()
      defer { if scoped { url.stopAccessingSecurityScopedResource() } }
      if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
        // Limit peak memory while decoding a batch inside the extension.
        return try photo(source, limit: 3072)
      }
    }
    return try document(url, named: name)
  }
}
