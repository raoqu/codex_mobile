import AppIntents
import SwiftUI
import WidgetKit

@main
struct SessionWidgets: WidgetBundle {
  var body: some Widget { SessionWidget() }
}

struct ChooseSessionHost: ControlConfigurationIntent {
  static var title: LocalizedStringResource = "AI 新会话"
  @Parameter(title: "主机") var host: ControlHost?
}

struct SessionProvider: AppIntentControlValueProvider {
  func previewValue(configuration: ChooseSessionHost) -> ControlHost {
    configuration.host ?? .choose
  }

  func currentValue(configuration: ChooseSessionHost) async throws -> ControlHost {
    guard let host = configuration.host else { return .choose }
    return ControlHost.resolve(host.id, in: try ControlHost.read())
  }
}

struct SessionWidget: ControlWidget {
  var body: some ControlWidgetConfiguration {
    AppIntentControlConfiguration(kind: ControlHost.kind, provider: SessionProvider()) { host in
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
    .displayName("AI 新会话")
    .description("选择已配对的 Mac，打开新会话。可为每台主机分别添加一个按钮。")
  }
}
