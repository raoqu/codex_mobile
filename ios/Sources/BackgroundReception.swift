import BackgroundTasks
import OSLog
import SwiftUI

@MainActor
final class BackgroundReception: ObservableObject {
  static let shared = BackgroundReception()
  static let identifier = (Bundle.main.bundleIdentifier ?? "") + ".results.refresh"
  private static let preference = "silentReception"
  @Published private(set) var status = UIApplication.shared.backgroundRefreshStatus
  @Published private(set) var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
  @Published var enabled = UserDefaults.standard.object(forKey: preference) as? Bool ?? true {
    didSet { UserDefaults.standard.set(enabled, forKey: Self.preference) }
  }

  var available: Bool { enabled && status == .available && !lowPower }

  var systemStatus: String {
    if status == .restricted { return "系统限制" }
    if lowPower { return "低电量模式" }
    return status == .available ? "已允许" : "已关闭"
  }

  func check() {
    status = UIApplication.shared.backgroundRefreshStatus
    lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    if !available {
      BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.identifier)
    }
  }

  // A read-only receipt for a paired development Mac. No device, host or
  // conversation identifiers, and no attempt to change the system setting.
  func reportIfRequested() {
    guard ProcessInfo.processInfo.arguments.contains("--verify-background") else { return }
    let result: [String: String] = [
      "system": systemStatus, "enabled": String(enabled), "available": String(available),
      "timestamp": String(Int(Date().timeIntervalSince1970)),
    ]
    try? JSONEncoder().encode(result).write(
      to: URL.cachesDirectory.appending(path: "codex-background-check.json"), options: .atomic)
  }

  func schedule() {
    guard available else { return }
    let request = BGAppRefreshTaskRequest(identifier: Self.identifier)
    request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
    Task {
      do {
        if #available(iOS 27.0, *) {
          try await BGTaskScheduler.shared.submitTaskRequest(request)
        } else {
          try BGTaskScheduler.shared.submit(request)
        }
      } catch {
        Logger().info("Background refresh unavailable (code \((error as NSError).code))")
      }
    }
  }
}

struct BackgroundReceptionSettings: View {
  @ObservedObject private var settings = BackgroundReception.shared
  @Environment(\.dismiss) private var dismiss
  @Environment(\.openURL) private var openURL

  var body: some View {
    NavigationStack {
      List {
        Section {
          Toggle("静默接收并缓存", isOn: $settings.enabled)
          LabeledContent("系统后台刷新", value: settings.systemStatus)
          if settings.status == .denied && !settings.lowPower {
            Button("前往系统设置") {
              if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
          }
        } footer: {
          if settings.lowPower {
            Text("低电量模式会暂停后台刷新。关闭后，应用会重新检查。")
          } else if settings.status == .denied {
            Text("请在系统「设置 → 通用 → 后台 App 刷新」中检查总开关和本应用的开关。")
          } else {
            Text("接收消息无需开启通知，也不会标为已读。后台运行时间由系统分配，断网或暂停后将在重连时补齐。")
          }
        }
        Section {
          LabeledContent("消息内容", value: "最近 30 个会话")
          LabeledContent("结论图片和 PDF", value: "最新完成的 20 个会话")
          LabeledContent("结论图片", value: "最近点开的 10 个会话")
        } header: {
          Text("自动缓存")
        } footer: {
          Text("两组都包括你发送的图片，同一文件只存一份。自动接收会使用当前网络。视频和其他文件在点开后才下载。")
        }
      }
      .navigationTitle("后台接收与缓存").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
      }
      .onAppear { settings.check() }
    }
  }
}
