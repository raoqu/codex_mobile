import AppIntents
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// Only the app target contains this intent. A cold launch can finish decoding
// before the first scene appears, so keep the batch until the scene consumes it.
struct ShortcutDraft: Identifiable, Hashable {
  let id = UUID()
  let pin: String
  let project: Project
  let files: [DraftFile]

  static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
  func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

@MainActor
final class ShortcutInbox: ObservableObject {
  static let shared = ShortcutInbox()
  @Published var pending: ShortcutDraft?

  func receive(_ draft: ShortcutDraft) throws {
    guard pending == nil else { throw Failure("上一次分享正在打开，请稍后重试。") }
    pending = draft
  }
}

struct SharedConversationIntent: AppIntent {
  static var title: LocalizedStringResource = "用附件创建会话"
  static var description = IntentDescription("在默认项目打开新会话，可添加图片、视频或文件。点发送后才会上传附件。")
  static var openAppWhenRun: Bool { true }
  @available(iOS 26.0, *)
  static var supportedModes: IntentModes { .foreground(.immediate) }

  @Parameter(title: "附件", inputConnectionBehavior: .connectToPreviousIntentResult)
  var attachments: [IntentFile]

  static var parameterSummary: some ParameterSummary {
    Summary("用 \(\.$attachments) 创建会话")
  }

  func perform() async throws -> some IntentResult {
    guard let destination = try ShareDestination.current() else {
      throw Failure("请在 Codex Mobile 中连接主机并启用默认项目。")
    }
    let files = try await DraftFile.batch(attachments) { item in
      try autoreleasepool { try Self.importFile(item) }
    }
    guard try ShareDestination.current() == destination else {
      throw Failure("分享目标已更改，请重新分享。")
    }
    let draft = ShortcutDraft(pin: destination.pair.pin, project: destination.project, files: files)
    try await ShortcutInbox.shared.receive(draft)
    return .result()
  }

  private static func importFile(_ item: IntentFile) throws -> DraftFile {
    let type = item.type ?? .data
    if let url = item.fileURL {
      return try DraftFile.sharedFile(url, type: type, suggested: item.filename)
    }
    let name = DraftFile.sharedName(item.filename, type: type)
    let data = item.data
    let format = UTType(filenameExtension: (name as NSString).pathExtension) ?? type
    if format.conforms(to: .image) || type.conforms(to: .image), format != .gif,
      let source = CGImageSourceCreateWithData(data as CFData, nil)
    {
      return try DraftFile.photo(source, limit: 3072, named: name)
    }
    return try DraftFile.document(data, named: name)
  }
}

struct MobileShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: SharedConversationIntent(),
      phrases: ["在 \(.applicationName) 中用附件创建会话"],
      shortTitle: "用附件创建会话", systemImageName: "square.and.pencil")
  }
}
