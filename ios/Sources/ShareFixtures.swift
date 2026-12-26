#if DEBUG && targetEnvironment(simulator)
  import AppIntents
  import SwiftUI

  // XCUITest input only. No custom URL scheme or test files in release builds.
  struct ShareFixtures: View {
    @EnvironmentObject var client: Client
    let path: [Destination]
    @State private var images: [URL] = []
    @State private var note: URL?
    @State private var markdown: URL?

    static func launchShortcut() async throws {
      guard let target = try ShareDestination.current(),
        target.pair.url.hasPrefix("https://127.0.0.1:"), target.pair.name == "Studio",
        target.project.id == "mac-p", target.project.name == "Desktop example"
      else { return }
      let intent = SharedConversationIntent()
      intent.attachments = [
        IntentFile(data: UIImage(named: "Terminal")!.pngData()!, filename: "示例.png", type: .png),
        IntentFile(data: Data("Local test".utf8), filename: "说明.txt", type: .plainText),
      ]
      _ = try await intent.perform()
    }

    var body: some View {
      if ProcessInfo.processInfo.arguments.contains("--share-fixtures"),
        client.pair?.url.hasPrefix("https://127.0.0.1:") == true,
        client.data.projects.contains(where: { $0.group == "UI 验证" })
      {
        Group {
          if let note, let markdown, let first = images.first {
            if path.isEmpty {
              VStack {
                HStack {
                  ShareLink("多图样例", items: images)
                  ShareLink("混合样例", items: [first, note])
                  ShareLink("文档样例", items: [note, markdown])
                }
                HStack {
                  ShareLink(
                    "链接样例", item: URL(string: "https://example.invalid/a%20b?q=1&v=2#top")!,
                    preview: SharePreview("网页样例"))
                  ShareLink("文字链接", item: "https://example.invalid/from-text")
                }
              }.buttonStyle(.borderedProminent)
            } else if case .draft(_, nil) = path.last {
              Button("导入快捷指令样例") {
                Task {
                  do {
                    let intent = SharedConversationIntent()
                    intent.attachments = [
                      IntentFile(data: try Data(contentsOf: first), filename: "示例.png", type: .png),
                      IntentFile(fileURL: note, type: .plainText),
                    ]
                    _ = try await intent.perform()
                  } catch { client.alert = error.localizedDescription }
                }
              }.buttonStyle(.borderedProminent)
            }
          } else {
            Color.clear.frame(width: 1, height: 1)
          }
        }
        .task {
          guard note == nil else { return }
          do {
            let directory = URL.temporaryDirectory.appending(
              path: "ShareFixtures", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(
              at: directory, withIntermediateDirectories: true)
            let first = directory.appending(path: "示例.png")
            let second = directory.appending(path: "图标.png")
            let text = directory.appending(path: "说明.txt")
            let plan = directory.appending(path: "排期.markdown")
            try UIImage(named: "Terminal")!.pngData()!.write(to: first)
            try UIImage(
              systemName: "photo.fill",
              withConfiguration: UIImage.SymbolConfiguration(pointSize: 176))!.withTintColor(
                .systemIndigo, renderingMode: .alwaysOriginal
              ).pngData()!.write(to: second)
            try Data("Local test".utf8).write(to: text)
            try Data("# 下周排期\n\n**周一评审**".utf8).write(to: plan)
            images = [first, second]
            note = text
            markdown = plan
          } catch { client.alert = error.localizedDescription }
        }
      }
    }
  }
#endif
