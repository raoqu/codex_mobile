import CryptoKit
import SwiftUI
import UserNotifications

final class NotificationDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate
{
  func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    UNUserNotificationCenter.current().delegate = self
    return true
  }

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    completionHandler([.banner, .list, .sound])
  }

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    let info = response.notification.request.content.userInfo
    guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
      let pin = info["host"] as? String, let chat = info["chat"] as? String, !chat.isEmpty
    else {
      completionHandler()
      return
    }
    Task { @MainActor in
      CompletionAlerts.shared.destination = SharedChat(pin: pin, chat: chat)
      completionHandler()
    }
  }
}

@MainActor
final class CompletionAlerts: ObservableObject {
  static let shared = CompletionAlerts()
  private let center = UNUserNotificationCenter.current()
  @Published var destination: SharedChat?
  @Published private(set) var status: UNAuthorizationStatus = .notDetermined
  @Published private(set) var banners = false
  @Published private(set) var requesting = false
  @Published private(set) var failure: String?

  var allowed: Bool { status == .authorized || status == .provisional || status == .ephemeral }
  var summary: String {
    if status == .notDetermined { return "未开启" }
    if !allowed { return "系统已关闭" }
    return banners ? "已开启" : "横幅已关闭"
  }

  func refresh() async {
    let settings = await center.notificationSettings()
    status = settings.authorizationStatus
    banners = settings.alertSetting == .enabled && settings.alertStyle != .none
  }

  func request() async {
    guard !requesting else { return }
    requesting = true
    defer { requesting = false }
    failure = nil
    do {
      _ = try await center.requestAuthorization(options: [.alert, .sound])
    } catch {
      failure = "无法申请通知权限。\(error.localizedDescription)"
    }
    await refresh()
  }

  // Never put project names, prompts, or results on the lock screen.
  func send(_ chat: Chat? = nil, pin: String = "") async {
    await refresh()
    guard allowed else { return }
    let content = UNMutableNotificationContent()
    content.sound = .default
    let identifier: String
    if let chat, let done = chat.completion {
      let key = [pin, chat.id, done.id].joined(separator: "\n")
      identifier = "result." + Data(SHA256.hash(data: Data(key.utf8))).base64EncodedString()
      content.title = "任务已完成"
      content.body = "轻点查看会话结果。"
      content.userInfo = ["host": pin, "chat": chat.id]
    } else {
      identifier = "test"
      content.title = "测试通知"
      content.body = "已开启任务完成提醒。"
    }
    do {
      try await center.add(
        UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
      failure = nil
    } catch {
      failure = "发送通知失败。\(error.localizedDescription)"
    }
  }
}

struct CompletionAlertSettings: View {
  @ObservedObject private var alerts = CompletionAlerts.shared
  @Environment(\.dismiss) private var dismiss
  @Environment(\.openURL) private var openURL

  var body: some View {
    NavigationStack {
      List {
        Section {
          LabeledContent("系统通知", value: alerts.summary)
          if alerts.status == .notDetermined {
            Button("开启任务完成通知") { Task { await alerts.request() } }
              .disabled(alerts.requesting)
          } else {
            Button("前往系统通知设置") {
              if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                openURL(url)
              }
            }
          }
          if alerts.allowed {
            Button("发送测试通知") { Task { await alerts.send() } }
          }
        } footer: {
          Text("当前主机的会话完成最后一条任务时提醒，轻点通知可查看结果。通知不显示任务内容。")
        }
        Section("后台接收") {
          if #available(iOS 26.0, *) {
            Text("从本机发送任务后，系统可允许应用在锁屏或切换应用时继续接收结果。停止接收不会停止 Mac 上的任务。")
          }
          Text("断网或系统暂停应用时，通知可能延迟到下次连接。可在系统设置中检查锁定屏幕、横幅和声音。")
        }.font(.subheadline).foregroundStyle(.secondary)
        if let failure = alerts.failure { Text(failure).foregroundStyle(Color.errorText) }
      }
      .navigationTitle("任务完成通知").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
      }
      .task { await alerts.refresh() }
    }
  }
}
