import SwiftUI
import WidgetKit

extension SessionControlLaunch {
  func sync(_ pairs: [Pair]) throws {
    guard #available(iOS 18, *), try Vault.read() == pairs else { return }
    let previous = try ControlHost.read()
    let directory = ControlHost.updating(previous, with: pairs.map { ($0.pin, $0.name) })
    if previous != directory {
      try Vault.writeValue(
        directory.isEmpty ? nil : try JSONEncoder().encode(directory), for: ControlHost.query)
      ControlCenter.shared.reloadControls(ofKind: ControlHost.kind)
    }
    if hosts != directory { hosts = directory }
    if pairs.isEmpty { target = nil }
  }
}

struct SessionControlRouting: ViewModifier {
  @EnvironmentObject private var client: Client
  @Environment(\.scenePhase) private var phase
  @ObservedObject private var launch = SessionControlLaunch.shared
  @State private var choosing = false
  @State private var switching: ControlHost?
  let hostPin: String
  let confirmSwitch: Bool
  let open: () -> Void

  func body(content: Content) -> some View {
    content
      .onChange(of: phase == .active ? launch.target : nil, initial: true) { _, id in
        guard let id, client.pair?.pin == hostPin else { return }
        switching = nil
        choosing = false
        if id == ControlHost.choose.id {
          launch.target = nil
          choosing = true
        } else {
          route(id)
        }
      }
      .confirmationDialog("选择新会话主机", isPresented: $choosing, titleVisibility: .visible) {
        ForEach(launch.hosts) { host in
          Button(host.title) { launch.target = host.id }
        }
      } message: {
        Text("也可以在控制中心编辑这个按钮，固定一台主机。")
      }
      .alert(
        "切换主机并新建会话？",
        isPresented: Binding(get: { switching != nil }, set: { if !$0 { switching = nil } }),
        presenting: switching
      ) { host in
        Button("切换主机") { route(host.id, confirmed: true) }
        Button("取消", role: .cancel) {}
      } message: { host in
        Text("将切换到「\(host.title)」。当前页面未发送的内容会丢失。")
      }
  }

  private func route(_ id: String, confirmed: Bool = false) {
    guard let pair = client.hosts.first(where: { ControlHost.identifier($0.pin) == id }) else {
      launch.target = nil
      client.alert = "该主机已移除，请在控制中心编辑按钮，重新选择主机。"
      return
    }
    if pair.pin == hostPin {
      launch.target = nil
      open()
    } else if confirmSwitch && !confirmed {
      launch.target = nil
      switching = ControlHost.resolve(id, in: launch.hosts)
    } else {
      do {
        try client.activate(pair)
        // The new host's navigation stack consumes the request on mount.
        launch.target = id
      } catch {
        launch.target = nil
        client.alert = error.localizedDescription
      }
    }
  }
}

// Wait inside the destination, so Back cancels even a slow connection.
// Resolve only once and hand off to the ordinary new-conversation screen.
struct ControlDraftStart: View {
  @EnvironmentObject private var client: Client
  let hostPin: String
  let order: GroupOrder
  let start: (String) -> Void

  private var ready: Bool {
    client.pair?.pin == hostPin && client.online && !client.replaying
  }

  private var preferred: Project? {
    guard ready else { return nil }
    let recent = UserDefaults.standard.string(forKey: ShareDestination.recent(for: hostPin))
    return client.data.controlProject(preference: client.sharePreference, recent: recent)
  }

  var body: some View {
    Group {
      if ready && preferred == nil {
        ShareProjectList(
          order: order, count: client.data.projects.filter { $0.readOnly != true }.count,
          selected: nil, online: ready, syncIssue: client.data.syncIssue,
          choose: { start($0.id) }
        ) {
          if let issue = client.data.syncIssue { Text(issue).foregroundStyle(Color.warningText) }
          Text("请选择新会话的项目").foregroundStyle(.secondary)
        }
        .refreshable { await client.refresh() }
      } else if !client.online, let issue = client.issue {
        ContentUnavailableView {
          Label("正在重新连接 Mac", systemImage: "wifi.exclamationmark")
        } description: {
          Text(issue)
        } actions: {
          Button("重试") { Task { await client.refresh() } }
        }
      } else {
        ProgressView("正在载入项目")
      }
    }
    .navigationTitle(client.pair?.label ?? "AI 新会话")
    .navigationBarTitleDisplayMode(.inline)
    .onChange(of: preferred?.id, initial: true) { _, id in
      if let id { start(id) }
    }
  }
}
