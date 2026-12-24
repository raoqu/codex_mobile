import ImageIO
import SwiftUI
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
  override func viewDidLoad() {
    super.viewDidLoad()
    guard let context = extensionContext else { return }
    let items = context.inputItems.compactMap { $0 as? NSExtensionItem }
    let composer = ShareComposer(providers: items.flatMap { $0.attachments ?? [] }) {
      [weak context] sent in
      if sent {
        context?.completeRequest(returningItems: nil)
      } else {
        context?.cancelRequest(withError: CocoaError(.userCancelled))
      }
    }
    let host = UIHostingController(rootView: composer)
    addChild(host)
    host.view.frame = view.bounds
    host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    view.addSubview(host.view)
    host.didMove(toParent: self)
  }
}

private struct ShareComposer: View {
  let providers: [NSItemProvider]
  let finish: (Bool) -> Void
  @State private var destination: ShareDestination?
  @State private var files = [DraftFile]()
  @State private var original = [DraftFile]()
  @State private var prompt = ""
  @State private var requestID = UUID().uuidString
  @State private var loading = true
  @State private var sending = false
  @State private var error: String?
  @FocusState private var focused: Bool

  var body: some View {
    NavigationStack {
      Group {
        if loading {
          ProgressView("正在读取分享内容…")
        } else if let destination {
          ScrollView {
            VStack(alignment: .leading, spacing: 16) {
              VStack(alignment: .leading, spacing: 6) {
                Label(destination.project.name, systemImage: "folder").font(.headline)
                Text("\(destination.pair.label) · \(destination.project.group)").font(.subheadline)
                  .foregroundStyle(.secondary)
              }
              if files.isEmpty {
                Button("恢复分享的附件", systemImage: "arrow.uturn.backward") { files = original }
              } else {
                DraftAttachments(files: $files)
              }
              TextField("希望如何处理这些附件？", text: $prompt, axis: .vertical)
                .lineLimit(3...8).focused($focused).padding(14)
                .background(Color.paper, in: .rect(cornerRadius: 16))
                .onChange(of: prompt) { _, _ in requestID = UUID().uuidString }
                .accessibilityIdentifier("share-composer")
              if let error {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(Color.errorText)
              } else if sending {
                ProgressView("正在发送到 \(destination.pair.label)…")
              } else {
                Text("点「发送」后才会上传附件并创建会话。").font(.footnote).foregroundStyle(.secondary)
              }
            }.padding(20).frame(maxWidth: 680)
          }.scrollDismissesKeyboard(.interactively).disabled(sending)
        } else {
          ContentUnavailableView(
            "无法接收分享", systemImage: "square.and.arrow.down",
            description: Text(error ?? "请先打开 Codex Mobile，在「统计」右上角的「设置」中选择默认项目。"))
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Color.canvas)
      .navigationTitle("新会话").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("取消") { finish(false) }.disabled(sending)
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("发送", action: send).disabled(sending || files.isEmpty)
            .accessibilityIdentifier("share-send")
        }
      }
    }
    .onChange(of: files.map(\.id)) { _, _ in requestID = UUID().uuidString }
    .tint(.iris)
    .interactiveDismissDisabled(sending)
    .task { if loading { await prepare() } }
  }

  private func prepare() async {
    defer { loading = false }
    do {
      guard let target = try ShareDestination.read() else { return }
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
      destination = target
      original = attachments
      files = attachments
      focused = true
    } catch { self.error = error.localizedDescription }
  }

  private func send() {
    guard let destination, !sending, !files.isEmpty else { return }
    sending = true
    focused = false
    error = nil
    Task {
      do {
        let text =
          prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "请查看附件。" : prompt
        try await Client.sendShare(to: destination, prompt: text, id: requestID, files: files)
        finish(true)
      } catch {
        sending = false
        self.error = error.localizedDescription
      }
    }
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
