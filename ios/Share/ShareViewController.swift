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
      rootView: ShareEntry(providers: providers) { [weak self] in self?.finish($0) })
    addChild(host)
    host.view.frame = view.bounds
    host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    view.addSubview(host.view)
    host.didMove(toParent: self)
  }

  private func finish(_ chat: SharedChat?) {
    guard let context = extensionContext else { return }
    guard let chat else {
      context.cancelRequest(withError: CocoaError(.userCancelled))
      return
    }
    // The server already accepted the message. A failed handoff must never
    // return to a send button or retry the request.
    do {
      try chat.save()
    } catch {
      let alert = UIAlertController(
        title: "已发送", message: "无法自动打开会话，请在「二狗子」中查看。", preferredStyle: .alert)
      alert.addAction(
        UIAlertAction(title: "好", style: .default) { _ in
          context.completeRequest(returningItems: nil)
        })
      present(alert, animated: true)
      return
    }
    guard let scene = view.window?.windowScene else {
      context.completeRequest(returningItems: nil)
      return
    }
    scene.open(SharedChat.url, options: nil) { _ in
      context.completeRequest(returningItems: nil)
    }
  }
}

private struct ShareContent {
  var links = [URL]()
  var files = [DraftFile]()
  var editedText: String?

  var text: String { editedText ?? links.map { $0.absoluteString + " " }.joined() }

  static func load(
    _ providers: [NSItemProvider], reading: @MainActor ([URL], FileProgress) -> Void
  ) async throws -> Self {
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
      let links = content.links
      content.files = try await DraftFile.batch(Array(attachments.enumerated())) {
        index, provider in
        let step = FileProgress("正在读取分享", .reading(index, attachments.count), total: 1)
        await reading(links, step)
        return try await DraftFile.shared(by: provider, progress: step.units)
      }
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
  static func shared(by provider: NSItemProvider, progress: Progress) async throws -> DraftFile {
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
                url, type: UTType(filenameExtension: url.pathExtension) ?? .data, progress: progress
              )
            })
        }
      }
    }
    let suggested = provider.suggestedName
    return try await withCheckedThrowingContinuation { continuation in
      let source = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) {
        url, error in
        continuation.resume(
          with: Result {
            guard let url, url.isFileURL else { throw error ?? Failure("无法读取分享的附件。") }
            return try sharedFile(url, type: type, suggested: suggested)
          })
      }
      progress.addChild(source, withPendingUnitCount: 1)
    }
  }
}

// The preview and draft refer to the same batch. Providers are read once.
private enum ShareChoice: Hashable {
  case options
  case draft(String, sendImmediately: Bool)
}

private struct ShareDraft: View {
  let destination: ShareDestination
  let content: ShareContent
  let loading: FileProgress?
  let actions: NewConversation.Share.Actions?
  let sendImmediately: Bool
  let finish: (SharedChat?) -> Void
  @StateObject private var client: Client

  init(
    _ destination: ShareDestination, content: ShareContent, sendImmediately: Bool,
    loading: FileProgress? = nil, actions: NewConversation.Share.Actions? = nil,
    finish: @escaping (SharedChat?) -> Void
  ) {
    self.destination = destination
    self.content = content
    self.loading = loading
    self.actions = actions
    self.sendImmediately = sendImmediately
    self.finish = finish
    _client = StateObject(wrappedValue: Client(sharing: destination.pair))
  }

  var body: some View {
    NewConversation(
      project: destination.project,
      share: .init(
        destination: destination, text: content.text, linkDraft: !content.links.isEmpty,
        files: content.files, sendImmediately: sendImmediately, loading: loading, actions: actions,
        cancel: { finish(nil) })
    ) { id in finish(SharedChat(pin: destination.pair.pin, chat: id, viaRelay: client.viaRelay)) }
    .environmentObject(client)
  }
}

private struct ShareEntry: View {
  let providers: [NSItemProvider]
  let finish: (SharedChat?) -> Void
  @State private var path = [ShareChoice]()
  @State private var loading: FileProgress?
  @State private var destinations = [ShareDestination]()
  @State private var content = ShareContent()
  @State private var edits: ShareContent?
  @State private var error: String?

  var body: some View {
    NavigationStack(path: $path) {
      Group {
        if error == nil, let target = destinations.first, target.template == nil {
          // The first enabled default follows the current host. A shortcut
          // must always be chosen explicitly, even when it is the only action.
          ShareDraft(
            target, content: content, sendImmediately: false, loading: loading,
            actions: .init(
              options: { path = [.options] }, shortcuts: destinations.filter { $0.template != nil },
              choose: { target, sendImmediately, text, files in
                guard path.isEmpty, loading == nil else { return }
                edits = ShareContent(links: content.links, files: files, editedText: text)
                path.append(.draft(target.id, sendImmediately: sendImmediately))
              }), finish: finish)
        } else {
          preview
        }
      }
      .navigationDestination(for: ShareChoice.self) { action in
        switch action {
        case .options: preview
        case .draft(let id, let sendImmediately):
          if let target = destinations.first(where: { $0.id == id }) {
            ShareDraft(
              target, content: edits ?? content, sendImmediately: sendImmediately, finish: finish)
          }
        }
      }
    }
    .tint(.iris)
    .onChange(of: path) { _, path in
      if path.isEmpty { edits = nil }
    }
    .task {
      guard destinations.isEmpty, error == nil else { return }
      do {
        let targets = try ShareDestination.readAll()
        guard !targets.isEmpty else {
          throw Failure("请先在「二狗子」中连接主机，并在「设置」中确认默认项目。")
        }
        let batch = try await ShareContent.load(providers) { links, step in
          guard !Task.isCancelled else { return }
          content.links = links
          loading = step
          destinations = targets
        }
        try Task.checkCancellation()
        content = batch
        loading = nil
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
      } else if loading == nil, !destinations.isEmpty {
        if content.links.isEmpty, content.files.count == 1, let text = content.files.first?.markdown
        {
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
              }.padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 14)
              actions
            }.frame(maxWidth: 600)
          }.scrollBounceBehavior(.basedOnSize)
        }
      } else {
        FileProgress.Bar(step: loading ?? FileProgress("正在读取分享内容")).frame(maxWidth: 360).padding()
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color(uiColor: .systemBackground))
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .principal) { ShareMark() }
      ToolbarItem(placement: .cancellationAction) { Button("关闭") { finish(nil) } }
    }
  }

  private var actions: some View {
    VStack(spacing: 0) {
      Divider()
      ForEach(destinations) { destination in
        ShareRow(destination: destination) { sendImmediately in
          guard path.isEmpty || path.last == .options else { return }
          if path.last == .options, destination == destinations.first {
            path.removeLast()
          } else {
            path.append(.draft(destination.id, sendImmediately: sendImmediately))
          }
        }
        Divider().padding(.leading, 50)
      }
    }
  }
}

struct ShareShortcuts: View {
  let destination: ShareDestination
  let shortcuts: [ShareDestination]
  let edited: Bool
  let choose: (ShareDestination, Bool) -> Void

  var body: some View {
    ScrollView {
      VStack(spacing: 12) {
        VStack(spacing: 4) {
          Text(destination.project.name).font(.headline).lineLimit(2)
          Text("\(destination.pair.label) · \(destination.project.displayGroup)")
            .font(.subheadline).foregroundStyle(.secondary)
        }.multilineTextAlignment(.center)
        HStack {
          Text("快捷功能").font(.subheadline.bold()).accessibilityAddTraits(.isHeader)
          Spacer()
          Text(edited ? "编辑后发送" : "轻点发送，横滑编辑").font(.caption).foregroundStyle(.secondary)
        }.padding(.horizontal, 4)
        VStack(spacing: 0) {
          ForEach(shortcuts) { target in
            if target.id != shortcuts.first?.id { Divider().padding(.leading, 50) }
            let detail = "\(target.pair.label) · \(target.project.name)"
            ShareRow(destination: target, detail: detail, editOnly: edited) { choose(target, $0) }
              .accessibilityValue(detail)
          }
        }.clipShape(.rect(cornerRadius: 16))
      }.frame(maxWidth: 600).padding(14)
    }.scrollBounceBehavior(.basedOnSize).scrollDismissesKeyboard(.never)
  }
}

private struct ShareRow: View {
  let destination: ShareDestination
  var detail: String?
  var editOnly = false
  let choose: (Bool) -> Void
  @GestureState private var offset: CGFloat = 0
  private var isTemplate: Bool { destination.template != nil }

  var body: some View {
    if isTemplate {
      label
        .offset(x: offset)
        .background(alignment: offset > 0 ? .leading : .trailing) {
          if offset != 0 {
            Image(systemName: "pencil").foregroundStyle(Color.iris).padding(.horizontal, 14)
          }
        }
        .clipped()
        .simultaneousGesture(templateGesture)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(destination.title)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(editOnly ? "编辑后发送" : "轻点发送，左右滑动可先编辑")
        .accessibilityAction { choose(!editOnly) }
        .accessibilityAction(named: "编辑后发送") { choose(false) }
    } else {
      Button {
        choose(false)
      } label: {
        label
      }
      .buttonStyle(.plain).accessibilityLabel(destination.title)
      .accessibilityValue(destination.pair.label)
    }
  }

  private var label: some View {
    HStack(spacing: 10) {
      Image(systemName: isTemplate ? "text.quote" : "square.and.pencil")
        .foregroundStyle(Color.iris).frame(width: 24)
      Text(destination.title).font(.body.weight(.medium)).layoutPriority(1)
      if !isTemplate {
        Text(destination.pair.label).font(.caption).foregroundStyle(.secondary)
      }
      Spacer(minLength: 0)
      if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
      Image(systemName: isTemplate ? (editOnly ? "pencil" : "paperplane") : "chevron.right")
        .font(.footnote.weight(.medium)).foregroundStyle(.secondary)
    }
    .lineLimit(1).padding(.horizontal, 16).padding(.vertical, 5)
    .frame(maxWidth: .infinity, minHeight: 44)
    .background(Color(uiColor: .systemBackground))
    .contentShape(Rectangle())
  }

  // A drag owns the whole touch, even when it ends back at the starting point.
  // Let the surrounding scroll view handle vertical movement.
  private var templateGesture: some Gesture {
    DragGesture(minimumDistance: 10, coordinateSpace: .global)
      .updating($offset) { value, shift, _ in
        let delta = value.translation
        if abs(delta.width) > abs(delta.height) { shift = min(52, max(-52, delta.width)) }
      }
      .exclusively(before: TapGesture())
      .onEnded { gesture in
        switch gesture {
        case .first(let value):
          let delta = value.translation
          if abs(delta.width) > abs(delta.height) { choose(false) }
        case .second: choose(!editOnly)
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
