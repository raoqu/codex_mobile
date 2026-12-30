#if DEBUG && targetEnvironment(simulator)
  import SwiftUI

  // XCUITest input only. No test files in release builds.
  struct ShareFixtures: View {
    @EnvironmentObject var client: Client
    @State private var images: [URL] = []
    @State private var note: URL?
    @State private var markdown: URL?

    var body: some View {
      if ProcessInfo.processInfo.arguments.contains("--slow-control"),
        client.pair?.url == "https://127.0.0.1:18763",
        client.data.projects.contains(where: { $0.group == "UI 验证" }),
        let second = client.hosts.first(where: { $0.relay == "https://127.0.0.1:18762" })
      {
        Button("模拟控制中心切换") {
          SessionControlLaunch.shared.target = ControlHost.identifier(second.pin)
        }.buttonStyle(.borderedProminent)
      }
      if ProcessInfo.processInfo.arguments.contains("--share-fixtures"),
        client.pair?.url.hasPrefix("https://127.0.0.1:") == true,
        client.data.projects.contains(where: { $0.group == "UI 验证" })
      {
        Group {
          if let note, let markdown, let first = images.first {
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
                ShareLink("换行样例", items: images + [note, markdown])
              }
            }.buttonStyle(.borderedProminent)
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
            try UIImage(resource: .dog).pngData()!.write(to: first)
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
