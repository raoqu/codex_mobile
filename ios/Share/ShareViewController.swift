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

private struct ShareContent {
  var links = [URL]()
  var files = [DraftFile]()

  static func load(_ providers: [NSItemProvider]) async throws -> Self {
    guard !providers.isEmpty else { throw Failure("没有收到链接或附件，请重新分享。") }
    guard providers.count <= DraftFile.maximumCount else { throw Failure("每次最多分享 8 项内容。") }
    var content = Self()
    var attachments = [NSItemProvider]()
    var urls = [NSItemProvider]()
    var textItems = [NSItemProvider]()
    for provider in providers {
      // File URLs also conform to public.url. Keep them in the file loader,
      // which reads provider-owned files before the completion handler returns.
      if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
        attachments.append(provider)
      } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
        urls.append(provider)
      } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
        ((provider.suggestedName ?? "") as NSString).pathExtension.isEmpty,
        provider.registeredTypeIdentifiers.compactMap({ UTType($0) }).allSatisfy({
          $0.conforms(to: .text)
        })
      {
        textItems.append(provider)
      } else {
        attachments.append(provider)
      }
    }
    // A URL may come with a separate title or a duplicate text representation.
    // Only use plain text as a fallback when no web URL was supplied.
    for provider in urls.isEmpty ? textItems : urls {
      try Task.checkCancellation()
      let url = try await link(from: provider, type: urls.isEmpty ? .plainText : .url)
      if !content.links.contains(url) { content.links.append(url) }
    }
    if !attachments.isEmpty {
      content.files = try await DraftFile.batch(attachments) { try await DraftFile.shared(by: $0) }
    }
    return content
  }

  private static func link(from provider: NSItemProvider, type: UTType) async throws -> URL {
    let item = try await provider.loadItem(forTypeIdentifier: type.identifier)
    var text =
      (item as? URL)?.absoluteString ?? (item as? String)
      ?? (item as? Data).flatMap { String(data: $0, encoding: .utf8) }
    // ShareLink with a preview can carry public.url as a binary property list
    // whose first field is the address and whose other fields are metadata.
    if text == nil, type == .url, let data = item as? Data,
      let fields = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [Any]
    {
      text = fields.first as? String
    }
    guard let text, let url = URL.webLink(text.trimmingCharacters(in: .whitespacesAndNewlines))
    else { throw Failure("请分享完整的 HTTP 或 HTTPS 网页链接。") }
    return url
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
      else { throw Failure("请分享网页链接、照片、视频或文件。") }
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
}

// The preview and draft refer to the same batch. Providers are read once.
private struct ShareDraft: View {
  let destination: ShareDestination
  let content: ShareContent
  let finish: (Bool) -> Void
  @StateObject private var client: Client

  init(_ destination: ShareDestination, content: ShareContent, finish: @escaping (Bool) -> Void) {
    self.destination = destination
    self.content = content
    self.finish = finish
    _client = StateObject(wrappedValue: Client(sharing: destination.pair))
  }

  var body: some View {
    NewConversation(
      project: destination.project, files: content.files,
      share: .init(destination: destination, links: content.links, cancel: { finish(false) })
    ) { _ in finish(true) }
    .environmentObject(client)
  }
}

private struct ShareEntry: View {
  let providers: [NSItemProvider]
  let finish: (Bool) -> Void
  @State private var destinations = [ShareDestination]()
  @State private var content = ShareContent()
  @State private var error: String?

  var body: some View {
    NavigationStack {
      if !content.links.isEmpty, destinations.count == 1, let target = destinations.first,
        target.template == nil
      {
        ShareDraft(target, content: content, finish: finish)
      } else {
        preview
      }
    }
    .tint(.iris)
    .task {
      guard destinations.isEmpty, error == nil else { return }
      do {
        let targets = try ShareDestination.readAll()
        guard !targets.isEmpty else {
          throw Failure("请先在 Codex Mobile 连接主机，并在「设置」中确认默认项目。")
        }
        content = try await ShareContent.load(providers)
        destinations = targets
      } catch is CancellationError {
      } catch { self.error = error.localizedDescription }
    }
  }

  private var preview: some View {
    Group {
      if let error {
        ContentUnavailableView(
          "无法接收分享", systemImage: "square.and.arrow.down", description: Text(error))
      } else if !destinations.isEmpty {
        if let text = singleDocument?.markdown {
          GeometryReader { bounds in
            VStack(spacing: 0) {
              MarkdownPreview(text: text).accessibilityIdentifier("markdown-share")
                .frame(maxWidth: .infinity, minHeight: bounds.size.height / 2, maxHeight: .infinity)
              ViewThatFits(in: .vertical) {
                actions.fixedSize(horizontal: false, vertical: true)
                ScrollView { actions }
              }.layoutPriority(1)
            }
          }
        } else {
          ScrollView {
            VStack(spacing: 0) {
              VStack(spacing: 12) {
                ForEach(content.links, id: \.self) { link in
                  Label(link.absoluteString, systemImage: "link")
                    .lineLimit(3).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if !content.files.isEmpty { SharePreview(files: content.files) }
              }.padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 24)
              actions
            }.frame(maxWidth: 600)
          }.scrollBounceBehavior(.basedOnSize)
        }
      } else {
        ProgressView("正在读取分享内容…")
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color(uiColor: .systemBackground))
    .navigationTitle(singleDocument?.displayName ?? "Codex Mobile").navigationBarTitleDisplayMode(
      .inline
    )
    .toolbar {
      ToolbarItem(placement: .cancellationAction) { Button("关闭") { finish(false) } }
    }
  }

  private var singleDocument: DraftFile? {
    guard content.links.isEmpty, content.files.count == 1, let file = content.files.first,
      file.markdown != nil
    else {
      return nil
    }
    return file
  }

  private var actions: some View {
    VStack(spacing: 0) {
      Divider()
      ForEach(destinations) { destination in
        NavigationLink {
          ShareDraft(destination, content: content, finish: finish)
        } label: {
          HStack(spacing: 14) {
            Image(systemName: destination.template == nil ? "square.and.pencil" : "text.quote")
              .font(.title2.weight(.medium))
              .foregroundStyle(Color.iris).frame(width: 28)
            VStack(alignment: .leading, spacing: 4) {
              Text(destination.title).font(.body.weight(.medium))
              Text(destination.label)
                .font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right").font(.callout.weight(.semibold))
              .foregroundStyle(.tertiary)
          }
          .padding(.horizontal, 18).padding(.vertical, 14)
          .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(destination.title)
          .accessibilityValue(destination.label)
        Divider().padding(.leading, 60)
      }
    }
  }
}

private struct SharePreview: View {
  let files: [DraftFile]
  private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)
  var body: some View {
    if files.count == 1, let file = files.first, file.thumbnail != nil {
      DraftPhoto(file: file).frame(maxWidth: .infinity, maxHeight: 340)
        .accessibilityLabel(file.displayName).accessibilityIdentifier("share-single")
    } else if files.allSatisfy({ $0.thumbnail == nil }) {
      VStack(spacing: 0) {
        ForEach(files) { file in
          DraftPreviewButton(file: file) {
            HStack(spacing: 12) {
              Image(systemName: file.icon).font(.title).foregroundStyle(file.tint)
                .frame(width: 52, height: 52)
                .background(file.tint.opacity(0.12), in: .rect(cornerRadius: 10))
              VStack(alignment: .leading, spacing: 6) {
                Text(file.displayName).lineLimit(1).truncationMode(.middle)
                Text(
                  [file.suffix, file.info.sizeLabel].filter { !$0.isEmpty }.joined(separator: "  ")
                )
                .foregroundStyle(.secondary).font(.footnote)
              }
              Spacer(minLength: 0)
              if file.markdown != nil {
                Image(systemName: "eye").foregroundStyle(Color.iris)
              }
            }.padding(.vertical, 9)
          }
        }
      }.accessibilityElement(children: .contain).accessibilityIdentifier("share-documents")
    } else {
      LazyVGrid(columns: columns, spacing: 8) {
        ForEach(files) { file in
          DraftPreviewButton(file: file) {
            Color.clear.aspectRatio(1, contentMode: .fit).overlay {
              if let image = file.thumbnail {
                Image(uiImage: image).resizable().scaledToFill()
              } else {
                DraftTile(file: file)
              }
            }.clipped().accessibilityElement(children: .ignore)
              .accessibilityLabel(file.displayName)
          }.accessibilityIdentifier("share-grid-item")
        }
      }
    }
  }
}
