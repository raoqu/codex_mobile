import SwiftUI

@main struct MobileApp: App {
  @UIApplicationDelegateAdaptor(NotificationDelegate.self) private var notificationDelegate
  @StateObject private var client = Client()
  @ObservedObject private var push = PushDelivery.shared
  @ObservedObject private var alerts = CompletionAlerts.shared
  @ObservedObject private var reception = BackgroundReception.shared
  @AppStorage(Appearance.storageKey) private var appearance = Appearance.system
  @Environment(\.scenePhase) var phase

  var body: some Scene {
    WindowGroup {
      Group {
        if let host = client.pair { Workspaces(host: host) } else { Pairing() }
      }
      .environmentObject(client).tint(.iris)
      .preferredColorScheme(appearance.scheme)
      .onReceive(
        NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)
      ) { _ in
        client.discardHistory()
      }
      .onChange(of: phase) { _, p in if p != .inactive { client.visible(p == .active) } }
      .onReceive(
        NotificationCenter.default.publisher(
          for: UIApplication.backgroundRefreshStatusDidChangeNotification)
      ) { _ in
        client.backgroundSettingsChanged()
      }
      .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) {
        _ in
        client.backgroundSettingsChanged()
      }
      .onChange(of: phase == .active ? client.hosts : nil, initial: true) { _, hosts in
        guard let hosts else { return }
        do { try SessionControlLaunch.shared.sync(hosts) } catch {
          client.alert = "无法更新控制中心主机。\(error.localizedDescription)"
        }
      }
      .onChange(of: client.hosts) { _, hosts in
        if phase == .active { push.refresh(hosts) }
      }
      .onChange(of: alerts.status) { _, _ in push.refresh(client.hosts) }
      .onChange(of: alerts.merge) { _, _ in push.sync(client.hosts) }
      .onChange(of: push.registered) { _, _ in client.deliverNotifications() }
      .onChange(of: reception.enabled) { _, _ in client.backgroundSettingsChanged() }
      .task(id: phase) {
        if phase == .active {
          Task.detached(priority: .utility) { IncomingShare.cleanExpired() }
          reception.check()
          reception.reportIfRequested()
          await alerts.refresh()
          push.refresh(client.hosts)
        }
      }
      .alert(
        "操作未完成",
        isPresented: Binding(get: { client.alert != nil }, set: { if !$0 { client.alert = nil } })
      ) {
        Button("好") { client.alert = nil }
      } message: {
        Text(client.alert ?? "")
      }
    }
    .backgroundTask(.appRefresh(BackgroundReception.identifier)) {
      await client.refreshInBackground()
    }
  }
}

enum Destination: Hashable {
  case queue([String])
  case templates(String)
  case plans(String)
  case plan(String)
  case control(UUID, ControlDraftTarget)
  case draft(String, templates: Bool = false)
  case incoming(IncomingShare)
  case chat(String)

  var managesQueue: Bool {
    if case .queue = self { return true }
    return false
  }

  var selected: String {
    if case .chat(let id) = self { return id }
    return ""
  }
}

// Keep the selected page across host changes, but give each host a new navigation
// stack, group bindings, search state and sheet lifetime.
private struct WorkspaceSelection {
  var tab = 0
  var swipedTo: String?
  var toast: String?
  var receipt: CompletionRoute?
  var incoming: IncomingShare?
}

private struct Workspaces: View {
  let host: Pair
  @EnvironmentObject private var client: Client
  @Environment(\.scenePhase) private var phase
  @State private var selection = WorkspaceSelection()
  @ObservedObject private var alerts = CompletionAlerts.shared

  var body: some View {
    Workspace(host: host, selection: $selection).id(host.pin)
      .onOpenURL { url in
        if let id = IncomingShare.identifier(url) {
          Task { await receiveDraft(id) }
        } else if url == SharedChat.url {
          receiveShare()
        }
      }
      .onChange(of: phase, initial: true) { _, phase in
        if phase == .active { receiveShare() }
      }
      .onChange(of: alerts.merge) { _, _ in client.deliverNotifications() }
      .onChange(of: alerts.destination, initial: true) { _, receipt in
        guard let receipt else { return }
        alerts.destination = nil
        do { try open(receipt) } catch { client.alert = error.localizedDescription }
      }
      // The overlay survives navigation stack replacement, including a new
      // swipe while the previous name is fading out.
      .overlay {
        if let name = selection.toast {
          Text(name).font(.largeTitle.bold()).foregroundStyle(.white)
            .multilineTextAlignment(.center).lineLimit(3).minimumScaleFactor(0.6)
            .padding(.horizontal, 28).padding(.vertical, 18)
            .background(.black.opacity(0.74), in: .rect(cornerRadius: 22))
            .padding(.horizontal, 24).allowsHitTesting(false)
            .accessibilityIdentifier("host-toast").id(name).transition(.opacity)
        }
      }
      .task(id: host.pin) {
        guard selection.swipedTo == host.pin else {
          selection.toast = nil
          return
        }
        selection.swipedTo = nil
        withAnimation(.easeIn(duration: 0.18)) { selection.toast = host.label }
        UIAccessibility.post(notification: .announcement, argument: host.label)
        do { try await Task.sleep(for: .seconds(1.25)) } catch { return }
        withAnimation(.easeOut(duration: 0.35)) { selection.toast = nil }
      }
  }

  private func open(_ receipt: CompletionRoute, viaRelay: Bool = false) throws {
    guard let target = client.hosts.first(where: { $0.pin == receipt.pin }) else {
      throw Failure("对应的主机已移除。")
    }
    if target.pin != client.pair?.pin { try client.activate(target) }
    switch receipt.target {
    case .chat(let id): client.select(id, preferRelay: viaRelay)
    case .queue: client.select("", queue: true)
    }
    selection.receipt = receipt
  }

  @MainActor private func receiveDraft(_ id: UUID) async {
    do {
      guard
        let input = try await Task.detached(
          priority: .userInitiated,
          operation: {
            try IncomingShare.take(id)
          }
        ).value
      else { return }
      guard
        let target = client.hosts.first(where: {
          $0.fileCacheID == input.destination.pair.fileCacheID
        })
      else { throw Failure("分享主机已更改，请重新分享。") }
      if target.pin != client.pair?.pin { try client.activate(target) }
      selection.incoming = input
    } catch {
      client.alert = "无法接收分享。\(error.localizedDescription)"
    }
  }

  private func receiveShare() {
    do {
      if let receipt = try SharedChat.take() {
        try open(
          CompletionRoute(pin: receipt.pin, target: .chat(receipt.chat)),
          viaRelay: receipt.viaRelay == true)
      }
    } catch {
      client.alert = "无法打开已分享的会话。\(error.localizedDescription)"
    }
  }
}

private struct Workspace: View {
  @Binding var selection: WorkspaceSelection
  @EnvironmentObject var client: Client
  @AppStorage private var selectedGroup: GroupFilter?
  @State private var favorites: Set<String>
  private let favoritesKey: String
  @State private var preferredGroups: [String]
  private let orderKey: String
  private let hostPin: String

  init(host: Pair, selection: Binding<WorkspaceSelection>) {
    hostPin = host.pin
    _selection = selection
    _selectedGroup = AppStorage(host.groupFilterKey)
    favoritesKey = host.favoritesKey
    _favorites = State(
      initialValue: Set(UserDefaults.standard.stringArray(forKey: favoritesKey) ?? []))
    orderKey = "groupOrder.\(host.pin)"
    _preferredGroups = State(
      initialValue: UserDefaults.standard.stringArray(forKey: orderKey) ?? [])
  }

  var body: some View {
    let order = GroupOrder(
      groups: client.data.groups, projects: client.data.projects,
      preferred: preferredGroups)
    // Only a successful catalog sync can confirm that a group was removed.
    let syncedGroups = client.online && client.data.syncIssue == nil ? order.all : nil
    WorkspaceTabs(
      hostPin: hostPin, selection: $selection, selectedGroup: $selectedGroup, favorites: favorites,
      toggleFavorite: toggleFavorite, order: order
    ) { names in
      preferredGroups = names
      UserDefaults.standard.set(names, forKey: orderKey)
    }
    .onChange(of: syncedGroups, initial: true) { _, names in
      if let names, case .group(let name) = selectedGroup, !names.contains(name) {
        selectedGroup = nil
      }
    }
  }

  private func toggleFavorite(_ id: String) {
    if favorites.remove(id) == nil { favorites.insert(id) }
    UserDefaults.standard.set(Array(favorites), forKey: favoritesKey)
  }
}

private struct WorkspaceTabs: View {
  @EnvironmentObject var client: Client
  @Environment(\.scenePhase) private var phase
  let hostPin: String
  @State private var path = [Destination]()
  @Binding var selection: WorkspaceSelection
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private var showingHost: Bool { selection.toast != nil }
  @State private var settings = false
  @State private var grouping: Project?
  @State private var collapsed = Set<String>()
  @State private var showAll = Set<String>()
  @State private var title = ""
  @Binding var selectedGroup: GroupFilter?
  let favorites: Set<String>
  let toggleFavorite: (String) -> Void
  private var showingFavorites: Bool { selectedGroup == .favorites }
  @State private var searchExpanded = false
  @State private var filter = ""
  @FocusState private var searching: Bool
  let order: GroupOrder
  let saveOrder: ([String]) -> Void
  private var groups: [String] { order.all }

  var body: some View {
    NavigationStack(path: $path) {
      TabView(selection: $selection.tab) {
        projects.tag(0)
        Sessions(order: order, saveOrder: saveOrder, openChat: openChat, newChat: newChat) {
          if path.isEmpty { path = [.queue([])] }
        }.tag(1)
        WorkspaceSettings(order: order) { settings = true }.tag(2)
      }
      .tabViewStyle(.page(indexDisplayMode: .never))
      .safeAreaInset(edge: .bottom, spacing: 0) {
        HStack(spacing: 8) {
          tabButton(0, "项目", "folder")
          tabButton(1, "会话", "bubble.left.and.bubble.right")
          tabButton(2, "设置", "gearshape")
        }.padding(.horizontal, 24).padding(.vertical, 5)
          .background(.bar).overlay(alignment: .top) { Divider() }
      }
      .background(Color.canvas).toolbar(.hidden, for: .navigationBar)
      .background {
        if client.hosts.count > 1 && path.isEmpty && !settings && grouping == nil {
          HostSwipe(action: cycleHost)
        }
      }
      .onChange(of: selection.tab) { _, _ in searching = false }
      .navigationDestination(for: Destination.self) { destination in
        switch destination {
        case .queue(let completed): QueueManager(completed: completed)
        case .templates(let id):
          if let pin = client.pair?.pin,
            let project = client.data.projects.first(where: { $0.id == id })
          {
            TaskTemplateSettings(scope: TemplateScope(pin: pin, project: id, name: project.name))
          } else {
            ContentUnavailableView("项目已移出列表", systemImage: "folder")
          }
        case .plans(let project):
          ProjectPlans(id: project) { target in
            if path.last == destination { path.append(target) }
          }
        case .plan(let id): PlanDetail(id: id)
        case .control, .draft:
          draft(destination)
        case .incoming(let input):
          Conversation(initialChat: .draft(input.destination.project.id), incoming: input) { id in
            guard path.last == destination else { return }
            collapsed.remove(input.destination.project.id)
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { path = Array(path.dropLast()) + [.chat(id)] }
          }.id(input.id)
        case .chat(let id):
          if let c = client.data.chats.first(where: { $0.id == id }) {
            Conversation(initialChat: c) { branch in
              guard path.last == destination else { return }
              path.append(.chat(branch))
            }.id(id)
          } else if client.data.selected == id && !client.loadingHistory {
            ContentUnavailableView(
              "会话已移出列表", systemImage: "archivebox", description: Text("会话可能已在桌面端归档。"))
          } else if !client.online, let issue = client.issue {
            ContentUnavailableView(
              "正在重新连接 Mac", systemImage: "wifi.exclamationmark", description: Text(issue))
          } else {
            ProgressView("正在载入会话")
          }
        }
      }
      .onChange(of: selection.incoming, initial: true) { _, input in
        guard let input, input.destination.pair.pin == hostPin, client.pair?.pin == hostPin else {
          return
        }
        selection.incoming = nil
        settings = false
        grouping = nil
        searching = false
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { path.append(.incoming(input)) }
      }
      // Only the receiving host's stack can consume this receipt. Subscribe
      // to the new chat immediately, even before the first catalog arrives.
      .onChange(of: selection.receipt, initial: true) { _, receipt in
        guard let receipt, receipt.pin == hostPin, receipt.pin == client.pair?.pin else { return }
        selection.receipt = nil
        settings = false
        grouping = nil
        searching = false
        var transaction = Transaction()
        transaction.disablesAnimations = true
        let destination: Destination
        switch receipt.target {
        case .chat(let id): destination = .chat(id)
        case .queue(let ids): destination = .queue(ids)
        }
        if path.last != destination {
          withTransaction(transaction) { path.append(destination) }
        }
      }
      .onChange(of: path) { _, ids in
        switch ids.last {
        case .draft(let project, _):
          client.openedProject(project)
        case .chat(let id):
          if let chat = client.data.chats.first(where: { $0.id == id }) {
            client.openedProject(chat.project)
          }
        case .incoming, .control, .queue, .plan, .plans, .templates, nil: break
        }
        client.select(ids.last?.selected ?? "", queue: ids.last?.managesQueue == true)
      }
      .onChange(of: client.data.chats.map(\.id)) { previous, current in
        guard case .chat(let id) = path.last else { return }
        if previous.contains(id), !current.contains(id) {
          path.removeLast()
        } else if !previous.contains(id), let chat = client.data.chats.first(where: { $0.id == id })
        {
          client.openedProject(chat.project)
        }
      }
      .sheet(isPresented: $settings) { Pairing() }
      .alert(
        "新建项目分组",
        isPresented: Binding(get: { grouping != nil }, set: { if !$0 { grouping = nil } }),
        presenting: grouping
      ) { p in
        TextField("分组名称", text: $title)
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        Button("新建并加入") { client.act("createGroup", project: p.id, text: title) }
          .disabled(name == Project.pinnedGroup || !(1...32).contains(name.unicodeScalars.count))
        Button("取消", role: .cancel) {}
      } message: { p in
        if title.trimmingCharacters(in: .whitespacesAndNewlines) == Project.pinnedGroup {
          Text("「置顶项目」由桌面端 Codex 管理，请换一个名称。")
        } else {
          Text("将「\(p.name)」加入新分组。名称最多 32 个字符。")
        }
      }
    }
    .modifier(
      SessionControlRouting(hostPin: hostPin) {
        settings = false
        grouping = nil
        searching = false
        var transaction = Transaction()
        transaction.disablesAnimations = true
        guard let host = client.pair, host.pin == hostPin else { return }
        let target = client.controlDraftTarget(for: host)
        withTransaction(transaction) { path.append(.control(UUID(), target)) }
      }
    )
    #if DEBUG && targetEnvironment(simulator)
      .overlay { if path.isEmpty { ShareFixtures() } }
    #endif
  }

  @ViewBuilder private func draft(_ destination: Destination) -> some View {
    let openPlan: (String) -> Void = { id in
      if path.last == destination { path = Array(path.dropLast()) + [.plan(id)] }
    }
    let created: (String, String) -> Void = { project, id in
      guard path.last == destination, client.pair?.pin == hostPin else { return }
      collapsed.remove(project)
      // A second navigation animation can race the first streaming update.
      var transaction = Transaction()
      transaction.disablesAnimations = true
      withTransaction(transaction) { path = Array(path.dropLast()) + [.chat(id)] }
    }
    if case .control(_, let target) = destination {
      ControlDraftStart(
        hostPin: hostPin, target: target, order: order, openPlan: openPlan, didCreate: created)
    } else if case .draft(let id, let templates) = destination,
      let project = client.data.projects.first(where: { $0.id == id })
    {
      NewConversation(
        project: project, templates: templates, openPlan: openPlan, didCreate: created)
    } else {
      ContentUnavailableView("项目已移出列表", systemImage: "folder")
    }
  }

  private func cycleHost() {
    guard path.isEmpty, !settings, phase == .active, client.hosts.count > 1 else { return }
    do {
      try client.cycleHost()
      selection.swipedTo = client.pair?.pin
    } catch {
      client.alert = error.localizedDescription
    }
  }

  // Project and session rows open a single detail above the selected tab. Ignore extra
  // taps during a push so Back can never reveal another conversation.
  private func openChat(_ id: String) {
    guard path.isEmpty else { return }
    path = [.chat(id)]
  }

  private func newChat(_ project: String) {
    guard path.isEmpty else { return }
    path = [.draft(project)]
  }

  func tabButton(_ index: Int, _ label: String, _ symbol: String) -> some View {
    let selected = selection.tab == index
    return Button {
      withAnimation(.snappy) { selection.tab = index }
    } label: {
      VStack(spacing: 3) {
        Image(systemName: selected ? symbol + ".fill" : symbol).font(.title3)
        Text(label).font(.caption2.weight(.semibold))
      }.frame(width: 82, height: 48)
        .foregroundStyle(selected ? Color.iris : .secondary)
        .background(selected ? Color.highlight : .clear, in: Capsule())
        .frame(maxWidth: .infinity).contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityLabel(Text(label))
      .accessibilityAddTraits(selected ? .isSelected : [])
  }

  // Moving a project changes its row identity so a lazy row cannot retain the
  // previous group's menu. Keep expansion state separately, keyed by project ID.
  private struct ProjectRow: Identifiable {
    let section: String
    let project: Project
    let chats: [Chat]
    let groupCount: Int?
    var id: [String] { [section, project.group, project.id] }
  }

  private var projectRows: [ProjectRow] {
    let chats = Dictionary(grouping: client.data.chats, by: \.project)
    var rows = [ProjectRow]()
    for (name, section) in order.sections(for: selectedGroup, favorites: favorites) {
      var visible = [(Project, [Chat])]()
      for project in section {
        let all = chats[project.id] ?? []
        if filter.isEmpty || project.name.localizedCaseInsensitiveContains(filter) {
          visible.append((project, all))
        } else {
          let matching = all.filter { $0.title.localizedCaseInsensitiveContains(filter) }
          if !matching.isEmpty { visible.append((project, matching)) }
        }
      }
      for (index, entry) in visible.enumerated() {
        rows.append(
          ProjectRow(
            section: name, project: entry.0, chats: entry.1,
            groupCount: index == 0 ? visible.count : nil)
        )
      }
    }
    return rows
  }

  private var groupLabel: String { selectedGroup?.title ?? "全部" }

  private var groupFilter: some View {
    Menu {
      Picker("项目组", selection: $selectedGroup) {
        Label("收藏", systemImage: "star.fill").tag(Optional(GroupFilter.favorites))
        Text("全部").tag(nil as GroupFilter?)
        if case .group(let name) = selectedGroup, !groups.contains(name) {
          Text(groupLabel).tag(selectedGroup).disabled(true)
        }
        ForEach(groups, id: \.self) { name in
          Text(GroupFilter.group(name).title).tag(Optional(GroupFilter.group(name)))
        }
      }
    } label: {
      HStack(spacing: 7) {
        Image(systemName: showingFavorites ? "star.fill" : "square.stack.3d.up")
          .foregroundStyle(Color.iris)
        Text(groupLabel).fontWeight(.medium).lineLimit(1)
        Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondary)
      }
      .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
      .contentShape(Rectangle())
    }
    .menuOrder(.fixed)
    .buttonStyle(.plain).accessibilityLabel("项目组筛选").accessibilityValue(groupLabel)
    .id(groups)
  }

  private var projectSearch: some View {
    HStack(spacing: 0) {
      if searchExpanded {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
          .padding(.leading, 12).padding(.trailing, 8)
        TextField("搜索项目或会话", text: $filter)
          .focused($searching).submitLabel(.search)
          .textInputAutocapitalization(.never).autocorrectionDisabled()
          .frame(maxWidth: .infinity, minHeight: 44).padding(.trailing, 4)
        if !filter.isEmpty {
          Button {
            filter = ""
            searching = true
          } label: {
            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
              .frame(width: 40, height: 44).contentShape(Rectangle())
          }.accessibilityLabel("清空搜索")
        }
      } else {
        groupFilter
      }
      Divider().frame(height: 18)
      Button {
        if searchExpanded { filter = "" }
        withAnimation(.snappy(duration: 0.2)) { searchExpanded.toggle() }
        searching = searchExpanded
      } label: {
        Image(systemName: searchExpanded ? "chevron.left.2" : "magnifyingglass")
          .font(searchExpanded ? .caption.bold() : .body.weight(.medium))
          .frame(width: 44, height: 44).contentShape(Rectangle())
      }.accessibilityLabel(searchExpanded ? "收起搜索" : "展开搜索")
    }.font(.subheadline).background(Color.paper, in: Capsule())
  }

  private var hostButton: some View {
    Button {
      settings = true
    } label: {
      HStack(spacing: 6) {
        Circle().fill(client.online ? .green : .orange).frame(width: 7, height: 7)
        if client.viaRelay {
          Image(systemName: "arrow.triangle.swap")
        }
        Text(client.pair?.label ?? "连接").lineLimit(1).truncationMode(.tail)
          .frame(maxWidth: 96).fixedSize(horizontal: true, vertical: false)
        Image(systemName: "chevron.down").font(.caption2)
      }.font(.caption.weight(.medium)).padding(.horizontal, 12)
        .frame(minHeight: 44).background(showingHost ? Color.highlight : Color.paper, in: Capsule())
        .overlay { Capsule().stroke(Color.iris.opacity(showingHost ? 0.55 : 0), lineWidth: 1) }
        .scaleEffect(showingHost && !reduceMotion ? 1.04 : 1, anchor: .trailing)
        .animation(.snappy(duration: 0.32), value: showingHost)
    }.buttonStyle(.plain).accessibilityLabel("连接设置")
      .accessibilityValue(
        (client.pair?.label ?? "")
          + (client.viaRelay ? " 中继已连接" : client.online ? " 直连已连接" : " 重连中"))
  }

  var projects: some View {
    let rows = projectRows
    return ScrollView {
      LazyVStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 10) {
          projectSearch
          hostButton
        }.padding(.top, 8)
        if let issue = client.issue {
          Button {
            client.watch()
          } label: {
            Label(issue + " · 重试", systemImage: "wifi.exclamationmark").font(.footnote)
              .multilineTextAlignment(.leading)
          }
        }
        if let warning = client.data.syncIssue {
          Label(warning, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(
            Color.warningText)
        }
        ForEach(rows) { row in
          VStack(alignment: .leading, spacing: 10) {
            if let count = row.groupCount {
              let group = row.section
              HStack(spacing: 6) {
                Image(
                  systemName: showingFavorites
                    ? "star.fill" : group == Project.pinnedGroup ? "pin.fill" : "square.stack.3d.up"
                )
                Text(showingFavorites ? groupLabel : group)
                Text("\(count)").foregroundStyle(.tertiary)
              }.font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 7)
            }
            block(row.project, chats: row.chats)
          }
        }
        if client.data.projects.isEmpty {
          if client.online {
            ContentUnavailableView(
              "暂无项目", systemImage: "folder", description: Text("请先在 Mac 上添加项目。"))
          } else {
            ProgressView("正在连接主机").frame(maxWidth: .infinity).padding(.top, 64)
          }
        } else if rows.isEmpty && !filter.isEmpty {
          ContentUnavailableView.search(text: filter)
        } else if rows.isEmpty && showingFavorites {
          ContentUnavailableView(
            "暂无收藏项目", systemImage: "star", description: Text("切换到「全部」，点项目右侧的「⋮」，选择「收藏」。"))
        } else if rows.isEmpty {
          ContentUnavailableView("该项目组暂无项目", systemImage: "folder")
        }
      }.padding(.horizontal, 16).padding(.bottom, 16).frame(maxWidth: 720)
    }.scrollDismissesKeyboard(.interactively).refreshable { await client.refresh() }
  }

  func projectMenu(_ p: Project, favorite: Bool) -> some View {
    Menu {
      Button {
        toggleFavorite(p.id)
      } label: {
        Label(favorite ? "取消收藏" : "收藏", systemImage: favorite ? "star.slash" : "star")
      }
      if p.readOnly != true {
        Button("从模板创建任务", systemImage: "doc.on.doc") {
          if path.isEmpty { path = [.draft(p.id, templates: true)] }
        }
        Button("管理项目模板", systemImage: "slider.horizontal.3") {
          if path.isEmpty { path = [.templates(p.id)] }
        }
      }
      Button("项目计划", systemImage: "checklist") { if path.isEmpty { path = [.plans(p.id)] } }
      Divider()
      Menu {
        ForEach(order.destinations, id: \.self) { name in
          Button {
            client.act("assignGroup", project: p.id, text: name)
          } label: {
            if name == p.displayGroup { Label(name, systemImage: "checkmark") } else { Text(name) }
          }.disabled(name == p.displayGroup)
        }
      } label: {
        Label("添加到项目分组", systemImage: "folder.badge.plus")
      }.disabled(order.destinations.isEmpty)
      Button {
        title = ""
        grouping = p
      } label: {
        Label("新建项目分组", systemImage: "plus")
      }
      if p.sourceGroup != nil {
        Button {
          client.act("assignGroup", project: p.id)
        } label: {
          Label("恢复默认分组", systemImage: "arrow.uturn.backward")
        }
      }
      if p.readOnly != true {
        Divider()
        Button(p.mode == "serial" ? "切换为并行" : "切换为串行") {
          client.act("projectMode", project: p.id, text: p.mode == "serial" ? "parallel" : "serial")
        }
      }
    } label: {
      VStack(spacing: 3) {
        ForEach(0..<3, id: \.self) { _ in
          Circle().frame(width: 3.5, height: 3.5)
        }
      }.frame(width: 44, height: 46).contentShape(Rectangle())
    }.accessibilityLabel("\(p.name) 项目菜单").accessibilityValue(p.displayGroup)
      .menuOrder(.fixed)
      .id(groups)
  }

  func block(_ p: Project, chats: [Chat]) -> some View {
    let favorite = favorites.contains(p.id)
    let mode = p.mode == "serial" ? "串行" : "并行"
    let open = !chats.isEmpty && (!collapsed.contains(p.id) || !filter.isEmpty)
    let full = showAll.contains(p.id) || !filter.isEmpty
    let visible = full ? chats : Array(chats.prefix(3))
    return VStack(spacing: 0) {
      HStack(spacing: 0) {
        Button {
          withAnimation(.snappy) {
            if open { collapsed.insert(p.id) } else { collapsed.remove(p.id) }
          }
        } label: {
          HStack(spacing: 8) {
            Image(systemName: open ? "folder.fill" : "folder").foregroundStyle(Color.iris)
            HStack(spacing: 5) {
              Text(p.name).font(.headline).lineLimit(1)
              if favorite {
                Image(systemName: "star.fill").font(.caption2).foregroundStyle(.orange)
                  .fixedSize().accessibilityHidden(true)
              }
            }
            if p.mode == "serial" { SerialIndicator() }
            if !chats.isEmpty {
              Image(systemName: "chevron.down").font(.caption2.bold()).foregroundStyle(.secondary)
                .rotationEffect(.degrees(open ? 0 : -90))
            }
          }.frame(maxWidth: .infinity, minHeight: 46, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(chats.isEmpty)
          .accessibilityLabel(p.name).accessibilityValue(favorite ? "已收藏，\(mode)" : mode)
        if p.readOnly == true {
          Image(systemName: "eye").foregroundStyle(.secondary).accessibilityLabel("仅查看")
        } else {
          Button {
            newChat(p.id)
          } label: {
            Image(systemName: "plus").font(.headline).frame(width: 44, height: 46).contentShape(
              Rectangle())
          }.accessibilityLabel("新建会话").accessibilityIdentifier("new-chat-\(p.id)")
        }
        projectMenu(p, favorite: favorite)
      }.padding(.leading, 14).padding(.trailing, 2)
      if open {
        Divider().padding(.horizontal, 14)
        ForEach(visible) { c in
          ChatRow(chat: c, openChat: openChat)
          if c.id != visible.last?.id { Divider().padding(.leading, 44) }
        }
        if chats.count > 3 && filter.isEmpty {
          Divider().padding(.horizontal, 14)
          Button {
            if full { showAll.remove(p.id) } else { showAll.insert(p.id) }
          } label: {
            HStack {
              Text(full ? "收起会话" : "查看全部 \(chats.count) 个会话")
              Image(systemName: full ? "chevron.up" : "chevron.down").font(.caption2)
            }.font(.footnote.weight(.medium)).frame(maxWidth: .infinity, minHeight: 44)
          }
        }
      }
    }.background(Color.paper, in: .rect(cornerRadius: 17))
  }
}

struct ChatRow: View {
  enum Kind { case project, active, queued, unread, read }

  // Reserve the same space in both session modes, including at larger text sizes.
  @ScaledMetric(relativeTo: .subheadline) private var twoLineHeight: CGFloat = 40
  let chat: Chat
  let openChat: (String) -> Void
  var kind: Kind = .project
  var projectName: String?

  var body: some View {
    Button {
      openChat(chat.id)
    } label: {
      HStack(spacing: 9) {
        icon.font(.footnote).frame(width: 20)
        VStack(alignment: .leading, spacing: 1) {
          Text(chat.title).font(.subheadline).fontWeight(kind == .unread ? .semibold : .regular)
          if let projectName {
            Text(projectName).font(.caption).foregroundStyle(.secondary)
          }
        }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        if kind == .queued {
          Text("\(chat.waiting) 条").fontWeight(.semibold).monospacedDigit()
            .foregroundStyle(Color.warningText).fixedSize()
        }
        if kind == .project || kind == .active {
          if chat.mode == "serial" { SerialIndicator() }
          if kind == .project && chat.waiting > 0 {
            Text("\(chat.waiting) 排队").foregroundStyle(Color.warningText)
          }
          if chat.active {
            Text(chat.needsInput == true ? "待回复" : chat.running ? "执行中" : "桌面运行中")
              .foregroundStyle(Color.iris)
          } else if chat.last == "failed" {
            Image(systemName: "exclamationmark.circle").foregroundStyle(Color.errorText)
          }
        }
        if kind == .project {
          Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(.tertiary)
        }
      }.font(.caption).padding(.leading, 15).padding(.trailing, kind == .project ? 15 : 0)
        .frame(minHeight: kind == .project ? 44 : max(44, twoLineHeight))
        .contentShape(Rectangle())
    }.buttonStyle(.plain)
  }

  @ViewBuilder private var icon: some View {
    switch kind {
    case .queued:
      Image(systemName: "clock").foregroundStyle(Color.warningText)
    case .unread:
      Circle().fill(.green).frame(width: 9, height: 9)
    case .read:
      Image(systemName: "checkmark").foregroundStyle(.secondary)
    case .project, .active:
      Image(
        systemName: chat.needsInput == true
          ? "questionmark.bubble.fill"
          : chat.active
            ? "waveform"
            : (chat.pinned == true
              ? "pin.fill" : (chat.desktop == true ? "desktopcomputer" : "bubble.left"))
      )
      .foregroundStyle(chat.active ? Color.iris : .secondary)
      .symbolEffect(.variableColor, isActive: chat.active)
    }
  }
}

struct Overview: View {
  @EnvironmentObject var client: Client
  @Environment(\.dynamicTypeSize) private var typeSize
  let groupCount: Int
  var body: some View {
    let layout =
      typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 0))
    layout {
      number("项目组", groupCount)
      number("项目", client.data.projects.count)
      number("会话", client.data.chats.count)
      number("执行中", client.data.chats.filter(\.active).count)
      number("排队中", client.data.chats.reduce(0) { $0 + $1.waiting })
    }
    .padding(.vertical, 22).padding(.horizontal, typeSize.isAccessibilitySize ? 20 : 10)
    .foregroundStyle(.white)
    .background(alignment: .trailing) {
      Canvas { c, size in
        let w = size.width
        for i in 0..<4 {
          let y = CGFloat(i) * 18 + 70
          let p = Path { path in
            path.move(to: .init(x: w - 143, y: y))
            path.addLine(to: .init(x: w - 49, y: y - 52))
            path.addLine(to: .init(x: w + 43, y: y))
            path.addLine(to: .init(x: w - 49, y: y + 52))
            path.closeSubpath()
          }
          c.fill(
            p,
            with: .linearGradient(
              Gradient(colors: [.white.opacity(0.13), .indigo.opacity(0.4)]), startPoint: .zero,
              endPoint: .init(x: w, y: 100)))
          c.stroke(p, with: .color(.white.opacity(0.35)), lineWidth: 1)
          c.fill(
            Path(ellipseIn: .init(x: w - 146, y: y - 3, width: 6, height: 6)),
            with: .color(Color(red: 0.57, green: 1, blue: 0.92)))
        }
      }.offset(x: 58, y: 16).opacity(0.25).allowsHitTesting(false)
    }
    .background(
      LinearGradient(
        colors: [
          Color.overviewStart, Color.overviewEnd,
        ], startPoint: .leading, endPoint: .trailing)
    )
    .clipShape(.rect(cornerRadius: 24))
  }
  func number(_ label: String, _ value: Int) -> some View {
    let layout =
      typeSize.isAccessibilitySize
      ? AnyLayout(HStackLayout()) : AnyLayout(VStackLayout(spacing: 5))
    return layout {
      Text("\(value)").font(.system(.title, design: .rounded, weight: .semibold))
        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.55)
      if typeSize.isAccessibilitySize { Spacer() }
      Text(label).font(.caption).opacity(0.9).lineLimit(1).minimumScaleFactor(0.75)
    }
    .frame(minWidth: 0, maxWidth: .infinity)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(label).accessibilityValue("\(value)")
    .accessibilityIdentifier("overview-\(label)")
  }
}
