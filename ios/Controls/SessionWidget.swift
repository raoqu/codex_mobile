import AppIntents
import SwiftUI
import WidgetKit

@main
struct SessionWidgets: WidgetBundle {
  var body: some Widget {
    FirstSessionWidget()
    SecondSessionWidget()
  }
}

// Keep previously pinned controls working. Each gallery entry already has a
// destination, including when the user never opens the control editor.
struct ChooseSessionHost: ControlConfigurationIntent {
  static var title: LocalizedStringResource = "AI 新会话"
  @Parameter(title: "主机") var host: ControlHost?
}

struct SessionProvider: AppIntentControlValueProvider {
  let number: Int

  var preview: ControlHost {
    ControlHost.button(number, in: (try? ControlHost.read()) ?? [])
  }

  func previewValue(configuration: ChooseSessionHost) -> ControlHost {
    configuration.host ?? preview
  }

  func currentValue(configuration: ChooseSessionHost) async throws -> ControlHost {
    let directory = try ControlHost.read()
    if let host = configuration.host { return ControlHost.resolve(host.id, in: directory) }
    return ControlHost.button(number, in: directory)
  }
}

struct FirstSessionWidget: ControlWidget {
  var body: some ControlWidgetConfiguration { SessionProvider(number: 1).control }
}

struct SecondSessionWidget: ControlWidget {
  var body: some ControlWidgetConfiguration { SessionProvider(number: 2).control }
}

extension SessionProvider {
  @MainActor var control: some ControlWidgetConfiguration {
    AppIntentControlConfiguration(kind: ControlHost.kind(for: number), provider: self) { host in
      ControlWidgetButton(action: OpenSessionIntent(host)) {
        Label {
          Text(verbatim: host.number > 0 ? "\(host.name)\nAI 新会话" : host.name)
        } icon: {
          if (1...9).contains(host.number) {
            Image("Session\(host.number)")
          } else {
            Image(systemName: host.symbol)
          }
        }
      }
    }
    .displayName("\(preview.title)\n新会话")
    .description("直接在「我的主机」中编号为 \(number) 的 Mac 上打开 AI 新会话。")
  }
}
