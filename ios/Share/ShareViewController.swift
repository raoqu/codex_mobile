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
}

// The preview and draft refer to the same batch. Providers are read once.
private enum ShareAction: CaseIterable, Identifiable, Hashable {
  case create
  var id: Self { self }
  var title: String {
    switch self {
    case .create: return "创建会话"
    }
  }
  var symbol: String {
    switch self {
    case .create: return "square.and.pencil"
    }
  }
}

private struct ShareEntry: View {
  let providers: [NSItemProvider]
  let finish: (Bool) -> Void
  @State private var destination: ShareDestination?
  @State private var client: Client?
  @State private var files = [DraftFile]()
  @State private var error: String?

  var body: some View {
    NavigationStack {
      Group {
        if let error {
          ContentUnavailableView(
            "无法接收分享", systemImage: "square.and.arrow.down", description: Text(error))
        } else if let destination, let client {
          VStack(spacing: 0) {
            if let text = singleDocument?.markdown {
              MarkdownPreview(text: text).accessibilityIdentifier("markdown-share")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
              actions(destination)
            } else {
              ScrollView {
                VStack(spacing: 0) {
                  SharePreview(files: files)
                    .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 24)
                  actions(destination)
                }.frame(maxWidth: 600)
              }.scrollBounceBehavior(.basedOnSize)
            }
          }
          .navigationDestination(for: ShareAction.self) { action in
            switch action {
            case .create:
              NewConversation(
                project: destination.project, files: files,
                share: .init(destination: destination, cancel: { finish(false) })
              ) { _ in finish(true) }
              .environmentObject(client)
            }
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
    .tint(.iris)
    .task {
      guard destination == nil, error == nil else { return }
      do {
        guard let target = try ShareDestination.read() else {
          throw Failure("请先在 Codex Mobile 连接主机，并在「设置」中确认默认项目。")
        }
        files = try await DraftFile.batch(providers) { try await DraftFile.shared(by: $0) }
        client = Client(sharing: target.pair)
        destination = target
      } catch is CancellationError {
      } catch { self.error = error.localizedDescription }
    }
  }

  private var singleDocument: DraftFile? {
    guard files.count == 1, let file = files.first, file.markdown != nil else { return nil }
    return file
  }

  private func actions(_ destination: ShareDestination) -> some View {
    VStack(spacing: 0) {
      Divider()
      ForEach(ShareAction.allCases) { action in
        NavigationLink(value: action) {
          HStack(spacing: 14) {
            Image(systemName: action.symbol).font(.title2.weight(.medium))
              .foregroundStyle(Color.iris).frame(width: 28)
            VStack(alignment: .leading, spacing: 4) {
              Text(action.title).font(.body.weight(.medium))
              Text("\(destination.project.name) · \(destination.pair.label)")
                .font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right").font(.callout.weight(.semibold))
              .foregroundStyle(.tertiary)
          }
          .padding(.horizontal, 18).padding(.vertical, 14)
          .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(action.title)
          .accessibilityValue(destination.project.name)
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
