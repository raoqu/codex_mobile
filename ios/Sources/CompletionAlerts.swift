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

  func application(
    _ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data
  ) {
    PushDelivery.shared.received(token)
  }

  func application(
    _ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error
  ) {
    PushDelivery.shared.registrationFailed()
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
      let route = CompletionRoute(info)
    else {
      completionHandler()
      return
    }
    Task { @MainActor in
      CompletionAlerts.shared.destination = route
      completionHandler()
    }
  }
}

@MainActor
final class CompletionAlerts: ObservableObject {
  static let shared = CompletionAlerts()
  private let center = UNUserNotificationCenter.current()
  @Published var destination: CompletionRoute?
  private static let mergeKey = "mergeQueueNotifications"
  @Published var merge = UserDefaults.standard.object(forKey: mergeKey) as? Bool ?? true {
    didSet { UserDefaults.standard.set(merge, forKey: Self.mergeKey) }
  }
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

  @discardableResult
  func send(_ notice: CompletionNotice? = nil) async -> Bool {
    let content = UNMutableNotificationContent()
    content.sound = .default
    let identifier: String
    if let notice {
      identifier = "result." + Data(SHA256.hash(data: Data(notice.key.utf8))).base64EncodedString()
      content.title = notice.title
      content.body = notice.body
      content.userInfo = notice.route.info
      // An upgrade can interrupt the app between center.add and saving
      // the receipt. Don't present the same alert again on reconnect.
      if await center.deliveredNotifications().contains(where: {
        $0.request.identifier == identifier
      }) {
        return true
      }
    } else {
      identifier = "test"
      content.title = "测试通知"
      content.body = "已开启任务完成提醒。"
    }
    guard !Task.isCancelled else { return false }
    do {
      try await center.add(
        UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
      failure = nil
      return true
    } catch {
      failure = "发送通知失败。\(error.localizedDescription)"
      return false
    }
  }
}

struct CompletionAlertSettings: View {
  @EnvironmentObject private var client: Client
  @ObservedObject private var push = PushDelivery.shared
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
            Button("发送测试通知") {
              Task {
                if let pair = client.pair { await push.test(pair) } else { await alerts.send() }
              }
            }.disabled(push.testing)
          }
        }
        Section {
          Toggle("队列全部结束后合并通知", isOn: $alerts.merge)
            .accessibilityIdentifier("merge-queue-notifications")
        } footer: {
          Text(
            alerts.merge
              ? "等当前主机的运行和排队任务都结束后提醒一次。多项成功时显示完成数量，轻点查看队列。只有一项成功时显示会话标题，轻点打开会话。"
              : "每个会话的最后一项任务成功后单独提醒。通知显示会话标题，轻点打开会话。")
        }
        if alerts.allowed && push.supported {
          Section {
            Toggle("使用 Apple 推送通知", isOn: $push.enabled)
            if let pin = client.pair?.pin {
              LabeledContent("当前主机", value: push.status(pin))
            }
          } footer: {
            Text("各台已配对的 Mac 可通过 APNs 发送任务标题和跳转标识。关闭后会在连接各主机时取消订阅。")
          }
        }
        Section("通知与后台接收") {
          Text("锁屏预览可能显示会话标题。可在系统通知设置中调整预览、横幅和声音。")
          Text("Mac 会继续执行任务。未启用推送时，手机需要连接主机才能发出本地提醒。")
        }.font(.subheadline).foregroundStyle(.secondary)
        if let failure = alerts.failure { Text(failure).foregroundStyle(Color.errorText) }
      }
      .navigationTitle("任务完成通知").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
      }
      .onChange(of: alerts.destination) { _, route in
        if route != nil { dismiss() }
      }
      .task {
        await alerts.refresh()
        push.refresh(client.hosts)
      }
    }
  }
}
