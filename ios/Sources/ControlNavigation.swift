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
      ControlCenter.shared.reloadAllControls()
    }
    if hosts != directory { hosts = directory }
    if pairs.isEmpty { target = nil }
  }
}

// Only a Boolean leaves the conversation. Multiple editors (such as the
// message composer and a reply card) can have independent unsent input.
struct UnsentInput: PreferenceKey {
  static let defaultValue = false

  static func reduce(value: inout Bool, nextValue: () -> Bool) {
    let next = nextValue()
    value = value || next
  }
}

struct SessionControlRouting: ViewModifier {
  @EnvironmentObject private var client: Client
  @Environment(\.scenePhase) private var phase
  @ObservedObject private var launch = SessionControlLaunch.shared
  @State private var hasUnsentInput = false
  @State private var switching: ControlHost?
  let hostPin: String
  let open: () -> Void

  func body(content: Content) -> some View {
    content
      .onPreferenceChange(UnsentInput.self) { hasUnsentInput = $0 }
      .onChange(of: phase == .active ? launch.target : nil, initial: true) { _, id in
        guard let id, client.pair?.pin == hostPin else { return }
        switching = nil
        route(id)
      }
      .alert(
        "清空未发送的内容并切换主机？",
        isPresented: Binding(get: { switching != nil }, set: { if !$0 { switching = nil } }),
        presenting: switching
      ) { host in
        Button("清空并切换", role: .destructive) { route(host.id, confirmed: true) }
        Button("取消", role: .cancel) {}
      } message: { host in
        Text("将清空当前草稿，在「\(host.title)」上打开新会话。")
      }
  }

  private func route(_ requested: String, confirmed: Bool = false) {
    let target = ControlHost.resolve(requested, in: launch.hosts)
    guard let pair = client.hosts.first(where: { ControlHost.identifier($0.pin) == target.id })
    else {
      launch.target = nil
      client.alert = "该按钮对应的主机尚未配对或已移除，请在「我的主机」中核对编号。"
      return
    }
    if pair.pin == hostPin {
      launch.target = nil
      open()
    } else if hasUnsentInput && !confirmed {
      launch.target = nil
      switching = target
    } else {
      do {
        try client.activate(pair)
        // The new host's navigation stack consumes the request on mount.
        launch.target = target.id
      } catch {
        launch.target = nil
        client.alert = error.localizedDescription
      }
    }
  }
}

// Keep one editor mounted through connection, validation and manual selection.
// Only the content above the editor changes when the first catalog arrives.
struct ControlDraftStart: View {
  @EnvironmentObject private var client: Client
  @State private var selected: Project?
  let hostPin: String
  let target: ControlDraftTarget
  let order: GroupOrder
  let openPlan: (String) -> Void
  let didCreate: (String, String) -> Void

  var body: some View {
    let ready = client.pair?.pin == hostPin && client.online && !client.replaying
    let project = target.resolve(in: client.data, selected: selected, ready: ready)
    NewConversation(project: project, openPlan: openPlan, didCreate: didCreate) {
      if ready && project == nil {
        ShareProjectList(
          order: order, count: client.data.projects.filter { $0.readOnly != true }.count,
          selected: nil, online: ready, syncIssue: client.data.syncIssue,
          choose: { selected = $0 }
        ) {
          Text("请选择新会话的项目").foregroundStyle(.secondary)
        }
        .refreshable { await client.refresh() }
      } else if !ready {
        VStack(spacing: 10) {
          Image(systemName: "text.bubble").font(.largeTitle).foregroundStyle(.secondary)
          if let name = selected?.name ?? target.previewName {
            Text(name).font(.title3.bold()).lineLimit(2)
          }
          Text(client.pair?.label ?? "Mac").font(.subheadline).foregroundStyle(.secondary)
          if let issue = client.issue {
            Text(issue).font(.footnote).foregroundStyle(Color.warningText)
            Button("重试") { Task { await client.refresh() } }
          } else {
            HStack {
              ProgressView().controlSize(.small)
              Text("正在核对项目，可先输入").font(.footnote).foregroundStyle(.secondary)
            }
          }
        }.multilineTextAlignment(.center).padding()
      }
    }
    .onChange(of: project?.id, initial: true) { _, id in
      guard let id else { return }
      selected = project
      client.openedProject(id)
    }
  }
}
