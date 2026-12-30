import CryptoKit
import UIKit

// The system token stays in memory. Only the installation identifier and
// confirmed handoffs survive an app upgrade or a cold background launch.
@MainActor
final class PushDelivery: ObservableObject {
  static let shared = PushDelivery()
  private static let registeredKey = "push.registered"
  @Published private(set) var registered = Set(
    UserDefaults.standard.stringArray(forKey: registeredKey) ?? [])
  {
    didSet { UserDefaults.standard.set(Array(registered), forKey: Self.registeredKey) }
  }
  @Published private var messages = [String: String]()
  @Published private(set) var testing = false
  @Published var enabled = UserDefaults.standard.object(forKey: "push.enabled") as? Bool ?? true {
    didSet {
      UserDefaults.standard.set(enabled, forKey: "push.enabled")
      refresh(hosts)
    }
  }
  private let installation: String = {
    if let id = UserDefaults.standard.string(forKey: "push.installation") { return id }
    let id = UUID().uuidString
    UserDefaults.standard.set(id, forKey: "push.installation")
    return id
  }()
  private var hosts = [Pair]()
  private var token: String?
  private struct Update {
    let pair: Pair
    let token: String?
    let test: Bool
  }
  private var pending = [String: Update]()
  private var tasks = [String: Task<Void, Never>]()
  @Published private var failed = false

  var supported: Bool {
    #if targetEnvironment(simulator)
      false
    #else
      Bundle.main.bundleIdentifier == "cc.raoqu.codex-mobile"
    #endif
  }

  func status(_ pin: String) -> String {
    if !supported { return "本地通知" }
    if failed && enabled { return registered.contains(pin) ? "注册失败，保留原订阅" : "注册失败，使用本地通知" }
    if let message = messages[pin] { return message }
    if registered.contains(pin) { return "已订阅 APNs" }
    return enabled ? "正在注册 APNs" : "本地通知"
  }

  func received(_ data: Data) {
    failed = false
    let next = data.map { String(format: "%02x", $0) }.joined()
    guard next != token else { return }
    token = next
    sync(hosts)
  }

  func registrationFailed() {
    failed = true
    token = nil
    report()
  }

  func refresh(_ pairs: [Pair]) {
    guard supported else { return }
    if enabled && CompletionAlerts.shared.allowed {
      UIApplication.shared.registerForRemoteNotifications()
    }
    sync(pairs)
  }

  func sync(_ pairs: [Pair]) {
    guard supported else { return }
    hosts = pairs
    let alerts = CompletionAlerts.shared
    guard alerts.status != .notDetermined || !enabled else { return }
    let subscribe = enabled && alerts.allowed
    if subscribe && token == nil {
      report()
      return
    }
    for pair in pairs {
      if !subscribe && !registered.contains(pair.pin) && tasks[pair.pin] == nil {
        messages[pair.pin] = nil
        continue
      }
      schedule(pair, token: subscribe ? token : nil)
    }
    report()
  }

  func forget(_ pair: Pair) {
    if registered.contains(pair.pin) || tasks[pair.pin] != nil { schedule(pair, token: nil) }
    registered.remove(pair.pin)
    messages[pair.pin] = nil
    hosts.removeAll { $0.pin == pair.pin }
  }

  // Serialize changes per host so an old registration cannot arrive after
  // an opt-out. A slow or offline secondary Mac must not block the others.
  private func schedule(_ pair: Pair, token: String?, test: Bool = false) {
    let pin = pair.pin
    pending[pin] = Update(pair: pair, token: token, test: test)
    guard tasks[pin] == nil else { return }
    tasks[pin] = Task {
      while let request = pending.removeValue(forKey: pin) {
        await update(request.pair, token: request.token, test: request.test)
      }
      tasks[pin] = nil
    }
  }

  func test(_ pair: Pair) async {
    guard !testing else { return }
    testing = true
    defer { testing = false }
    await tasks[pair.pin]?.value
    guard !supported || hosts.contains(pair) else { return }
    if enabled, let token, CompletionAlerts.shared.allowed {
      schedule(pair, token: token, test: true)
      await tasks[pair.pin]?.value
    } else if !registered.contains(pair.pin) {
      await CompletionAlerts.shared.send()
    } else {
      messages[pair.pin] = "等待设备注册或主机确认"
    }
  }

  private func update(_ pair: Pair, token: String?, test: Bool) async {
    let id = SHA256.hash(data: Data((installation + pair.pin).utf8))
      .map { String(format: "%02x", $0) }.joined()
    let payload: [String: Any] = [
      "device": id, "token": token ?? "", "merge": CompletionAlerts.shared.merge, "test": test,
    ]
    let pin = pair.pin
    let session = URLSession(configuration: .ephemeral, delegate: Pinned(pin), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    for route in [pair.url, pair.relay].compactMap({ $0 }) {
      do {
        try Task.checkCancellation()
        let tunnel = route.hasPrefix("wss://") ? try Tunnel(route: route, token: pair.token) : nil
        defer { tunnel?.stop() }
        let base = try await tunnel?.start() ?? route
        guard let url = URL(string: base + "/v1/push") else { continue }
        var request = URLRequest(
          url: url, timeoutInterval: test ? 14 : (route == pair.url ? 4 : 10))
        request.httpMethod = "POST"
        request.setValue("Bearer " + pair.token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, response) = try await session.data(for: request)
        guard !Task.isCancelled, hosts.contains(where: { $0.pin == pin }) else { return }
        let code = (response as? HTTPURLResponse)?.statusCode
        let status: String
        if code == 404 {
          status = "unsupported"
        } else if code == 200,
          let result = try JSONDecoder().decode([String: String].self, from: data)["status"]
        {
          status = result
        } else {
          break
        }
        switch status {
        case "active", "accepted":
          registered.insert(pin)
          messages[pin] = status == "accepted" ? "APNs 已接收测试通知" : "已订阅 APNs"
        case "local", "missing", "unsupported", "device", "auth", "key":
          registered.remove(pin)
          switch status {
          case "local": messages[pin] = "本地通知"
          case "missing": messages[pin] = "Mac 未配置密钥，使用本地通知"
          case "unsupported": messages[pin] = "Mac 需升级，使用本地通知"
          default: messages[pin] = "APNs 注册或认证失败，使用本地通知"
          }
          if test && (status == "missing" || status == "unsupported") {
            await CompletionAlerts.shared.send()
          }
        default:
          registered.insert(pin)
          messages[pin] = "测试未成功，请检查 Mac 的推送连接"
        }
        report()
        return
      } catch {
        if Task.isCancelled { return }
      }
    }
    if hosts.contains(where: { $0.pin == pin }) {
      messages[pin] = registered.contains(pin) ? "未同步，保留原订阅" : "未同步，使用本地通知"
      report()
    }
  }

  private func report() {
    guard ProcessInfo.processInfo.arguments.contains("--verify-apns") else { return }
    let record: [String: Any] = [
      "time": Int(Date().timeIntervalSince1970), "token": token != nil, "hosts": hosts.count,
      "subscribed": hosts.filter { registered.contains($0.pin) }.count,
      "status": hosts.map { status($0.pin) },
    ]
    try? JSONSerialization.data(withJSONObject: record).write(
      to: URL.cachesDirectory.appending(path: "codex-apns-check.json"), options: .atomic)
  }
}
