import SwiftUI

struct Mark: View {
  var size: CGFloat = 36
  var body: some View {
    Image("Terminal").resizable().frame(width: size, height: size)
      .clipShape(.rect(cornerRadius: size * 0.23, style: .continuous)).accessibilityHidden(true)
  }
}

struct SerialIndicator: View {
  var body: some View {
    Image(systemName: "arrow.right").font(.caption2.weight(.semibold))
      .foregroundStyle(.secondary).accessibilityLabel("串行")
  }
}

@main struct MobileApp: App {
  @StateObject private var client = Client()
  @AppStorage(Appearance.storageKey) private var appearance = Appearance.system
  @Environment(\.scenePhase) var phase
  var body: some Scene {
    WindowGroup {
      Group {
        if let pin = client.pair?.pin { Workspace(host: pin).id(pin) } else { Pairing() }
      }
      .environmentObject(client).tint(.iris)
      .preferredColorScheme(appearance.scheme)
      .onReceive(
        NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)
      ) { _ in
        client.discardHistory()
      }
      .onChange(of: phase) { _, p in if p != .inactive { client.visible(p == .active) } }
      .alert(
        "操作未完成",
        isPresented: Binding(get: { client.alert != nil }, set: { if !$0 { client.alert = nil } })
      ) {
        Button("好") { client.alert = nil }
      } message: {
        Text(client.alert ?? "")
      }
    }
  }
}

enum Destination: Hashable {
  case draft(String)
  case chat(String)

  var selected: String {
    if case .chat(let id) = self { return id }
    return ""
  }
}

struct Workspace: View {
  @EnvironmentObject var client: Client
  @State private var preferredGroups: [String]
  private let orderKey: String

  init(host: String) {
    orderKey = "groupOrder.\(host)"
    _preferredGroups = State(
      initialValue: UserDefaults.standard.stringArray(forKey: orderKey) ?? [])
  }

  var body: some View {
    let order = GroupOrder(
      groups: client.data.groups, projectGroups: client.data.projects.map(\.group),
      preferred: preferredGroups)
    WorkspaceTabs(order: order) { names in
      preferredGroups = names
      UserDefaults.standard.set(names, forKey: orderKey)
    }
  }
}

private struct WorkspaceTabs: View {
  @EnvironmentObject var client: Client
  @State private var path = [Destination]()
  @State private var tab = 0
  @State private var settings = false
  @State private var grouping: Project?
  @State private var collapsed = Set<String>()
  @State private var showAll = Set<String>()
  @State private var title = ""
  @State private var selectedGroup: String?
  @State private var searchExpanded = false
  @State private var filter = ""
  @FocusState private var searching: Bool
  let order: GroupOrder
  let saveOrder: ([String]) -> Void
  private var groups: [String] { order.all }

  var body: some View {
    NavigationStack(path: $path) {
      TabView(selection: $tab) {
        projects.tag(0)
        Statistics(order: order, saveOrder: saveOrder, openChat: openChat).tag(1)
      }
      .tabViewStyle(.page(indexDisplayMode: .never))
      .safeAreaInset(edge: .bottom, spacing: 0) {
        HStack(spacing: 8) {
          tabButton(0, "项目", "folder")
          tabButton(1, "统计", "chart.bar")
        }.padding(.horizontal, 24).padding(.vertical, 5)
          .background(.bar).overlay(alignment: .top) { Divider() }
      }
      .background(Color.canvas).toolbar(.hidden, for: .navigationBar)
      .onChange(of: tab) { _, _ in searching = false }
      .onChange(of: groups) { _, names in
        if let selectedGroup, !names.contains(selectedGroup) { self.selectedGroup = nil }
      }
      .navigationDestination(for: Destination.self) { destination in
        switch destination {
        case .draft(let project):
          if client.data.projects.contains(where: { $0.id == project }) {
            Conversation(initialChat: .draft(project)) { id in
              guard path.last == destination else { return }
              collapsed.remove(project)
              // The draft becomes this conversation in place. A second
              // navigation animation can race the first streaming update.
              var transaction = Transaction()
              transaction.disablesAnimations = true
              withTransaction(transaction) { path = [.chat(id)] }
            }
          } else {
            ContentUnavailableView("项目已移出列表", systemImage: "folder")
          }
        case .chat(let id):
          if let c = client.data.chats.first(where: { $0.id == id }) {
            Conversation(initialChat: c).id(id)
          } else if client.data.selected == id && !client.loadingHistory {
            ContentUnavailableView(
              "会话已移出列表", systemImage: "archivebox", description: Text("会话可能已在桌面端归档。"))
          } else {
            ProgressView("正在载入会话")
          }
        }
      }
      .onChange(of: path) { _, ids in client.select(ids.last?.selected ?? "") }
      .onChange(of: client.data.chats.map(\.id)) { previous, current in
        if case .chat(let id) = path.last, previous.contains(id), !current.contains(id) {
          path.removeLast()
        }
      }
      .sheet(isPresented: $settings) { Pairing() }
      .alert(
        "新建项目分组",
        isPresented: Binding(get: { grouping != nil }, set: { if !$0 { grouping = nil } }),
        presenting: grouping
      ) { p in
        TextField("分组名称", text: $title)
        Button("新建并加入") { client.act("createGroup", project: p.id, text: title) }
          .disabled(
            !(1...32).contains(
              title.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count))
        Button("取消", role: .cancel) {}
      } message: { p in
        Text("将「\(p.name)」加入新分组。名称最多 32 个字符。")
      }
    }
  }

  // Both tabs open a single detail above the selected tab. Ignore extra
  // taps during a push so Back can never reveal another conversation.
  private func openChat(_ id: String) {
    guard path.isEmpty else { return }
    path = [.chat(id)]
  }

  func tabButton(_ index: Int, _ label: String, _ symbol: String) -> some View {
    let selected = tab == index
    return Button {
      withAnimation(.snappy) { tab = index }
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
    let project: Project
    let chats: [Chat]
    let groupCount: Int?
    var id: [String] { [project.group, project.id] }
  }

  private var projectRows: [ProjectRow] {
    let chats = Dictionary(grouping: client.data.chats, by: \.project)
    let projects = Dictionary(grouping: client.data.projects, by: \.group)
    var rows = [ProjectRow]()
    for group in groups where selectedGroup == nil || selectedGroup == group {
      var visible = [(Project, [Chat])]()
      for project in projects[group] ?? [] {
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
          ProjectRow(project: entry.0, chats: entry.1, groupCount: index == 0 ? visible.count : nil)
        )
      }
    }
    return rows
  }

  private func groupLabel(_ name: String?) -> String {
    guard let name else { return "全部" }
    return name == "全部" ? "全部（项目组）" : name
  }

  private var groupFilter: some View {
    Menu {
      Picker("项目组", selection: $selectedGroup) {
        Text("全部").tag(nil as String?)
        ForEach(groups, id: \.self) { name in
          Text(groupLabel(name)).tag(Optional(name))
        }
      }
    } label: {
      HStack(spacing: 7) {
        Image(systemName: "square.stack.3d.up").foregroundStyle(Color.iris)
        Text(groupLabel(selectedGroup)).fontWeight(.medium).lineLimit(1)
        Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondary)
      }
      .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
      .contentShape(Rectangle())
    }
    .menuOrder(.fixed)
    .buttonStyle(.plain).accessibilityLabel("项目组筛选").accessibilityValue(groupLabel(selectedGroup))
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
        .frame(minHeight: 44).background(Color.paper, in: Capsule())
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
              let group = row.project.group
              HStack(spacing: 6) {
                Image(systemName: group == "置顶项目" ? "pin.fill" : "square.stack.3d.up")
                Text(group)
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
        } else if rows.isEmpty {
          ContentUnavailableView("该项目组暂无项目", systemImage: "folder")
        }
      }.padding(.horizontal, 16).padding(.bottom, 16).frame(maxWidth: 720)
    }.scrollDismissesKeyboard(.interactively).refreshable { await client.refresh() }
  }

  func projectMenu(_ p: Project) -> some View {
    Menu {
      Menu {
        ForEach(groups, id: \.self) { name in
          Button {
            client.act("assignGroup", project: p.id, text: name)
          } label: {
            if name == p.group { Label(name, systemImage: "checkmark") } else { Text(name) }
          }.disabled(name == p.group)
        }
      } label: {
        Label("添加到项目分组", systemImage: "folder.badge.plus")
      }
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
    }.accessibilityLabel("\(p.name) 项目菜单").accessibilityValue(p.group)
      .menuOrder(.fixed)
      .id(groups)
  }

  func block(_ p: Project, chats: [Chat]) -> some View {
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
            Text(p.name).font(.headline).lineLimit(1)
            if p.mode == "serial" { SerialIndicator() }
            if !chats.isEmpty {
              Image(systemName: "chevron.down").font(.caption2.bold()).foregroundStyle(.secondary)
                .rotationEffect(.degrees(open ? 0 : -90))
            }
          }.frame(maxWidth: .infinity, minHeight: 46, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(chats.isEmpty)
          .accessibilityLabel(p.name).accessibilityValue(p.mode == "serial" ? "串行" : "并行")
        if p.readOnly == true {
          Image(systemName: "eye").foregroundStyle(.secondary).accessibilityLabel("仅查看")
        } else {
          Button {
            path = [.draft(p.id)]
          } label: {
            Image(systemName: "plus").font(.headline).frame(width: 44, height: 46).contentShape(
              Rectangle())
          }.accessibilityLabel("新建会话").accessibilityIdentifier("new-chat-\(p.id)")
        }
        projectMenu(p)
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
  let chat: Chat
  let openChat: (String) -> Void
  var body: some View {
    Button {
      openChat(chat.id)
    } label: {
      HStack(spacing: 9) {
        Image(
          systemName: chat.active
            ? "waveform"
            : (chat.pinned == true
              ? "pin.fill" : (chat.desktop == true ? "desktopcomputer" : "bubble.left"))
        )
        .foregroundStyle(chat.active ? Color.iris : .secondary).font(.footnote).frame(width: 20)
        .symbolEffect(.variableColor, isActive: chat.active)
        Text(chat.title).lineLimit(1).font(.subheadline).frame(
          maxWidth: .infinity, alignment: .leading)
        if chat.mode == "serial" { SerialIndicator() }
        if chat.waiting > 0 { Text("\(chat.waiting) 排队").foregroundStyle(Color.warningText) }
        if chat.active {
          Text(chat.running ? "执行中" : "桌面运行中").foregroundStyle(Color.iris)
        } else if chat.last == "failed" {
          Image(systemName: "exclamationmark.circle").foregroundStyle(Color.errorText)
        }
        Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(.tertiary)
      }.font(.caption).padding(.horizontal, 15).frame(minHeight: 44).contentShape(Rectangle())
    }.buttonStyle(.plain)
  }
}

private struct ShareSettings: View {
  @EnvironmentObject private var client: Client
  @Environment(\.dismiss) private var dismiss
  @State private var filter = ""
  @State private var error: String?
  let order: GroupOrder

  var body: some View {
    let projects = client.data.projects.filter {
      $0.readOnly != true
        && (filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter)
          || $0.group.localizedCaseInsensitiveContains(filter))
    }
    let current = projects.first { $0.id == client.shareProjectID }
    NavigationStack {
      List {
        if filter.isEmpty {
          Section {
            LabeledContent("主机", value: client.pair?.label ?? "")
            LabeledContent("默认项目", value: current?.name ?? "未设置")
            if client.shareProjectID != nil {
              Button("清除默认项目") { choose(nil) }
            }
          } header: {
            Text("接收分享")
          } footer: {
            Text("从其他应用分享照片、视频或文件时，会在下方选中的项目中打开新会话。点「发送」后才会上传附件并创建会话。")
          }
        }
        if projects.isEmpty {
          Text(filter.isEmpty ? "暂无可用项目" : "未找到匹配的项目").foregroundStyle(.secondary)
        }
        ForEach(order.visible, id: \.self) { group in
          let members = projects.filter { $0.group == group }
          if !members.isEmpty {
            Section(group) {
              ForEach(members) { project in
                let selected = project.id == client.shareProjectID
                Button {
                  choose(project)
                } label: {
                  HStack {
                    Label(project.name, systemImage: "folder").foregroundStyle(.primary)
                    Spacer()
                    if selected { Image(systemName: "checkmark").fontWeight(.semibold) }
                  }.contentShape(Rectangle())
                }
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("share-project-" + project.id)
                .disabled(
                  !client.online || (project.desktop == true && client.data.syncIssue != nil))
              }
            }
          }
        }
      }
      .searchable(text: $filter, prompt: "搜索项目或分组")
      .navigationTitle("设置").navigationBarTitleDisplayMode(.inline)
      .toolbar { Button("完成") { dismiss() } }
      .alert(
        "无法修改默认项目", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })
      ) {
        Button("好") { error = nil }
      } message: {
        Text(error ?? "")
      }
    }
  }

  private func choose(_ project: Project?) {
    do { try client.chooseShareProject(project) } catch { self.error = error.localizedDescription }
  }
}

struct Statistics: View {
  @State private var showSettings = false
  @EnvironmentObject var client: Client
  let order: GroupOrder
  let saveOrder: ([String]) -> Void
  let openChat: (String) -> Void

  var body: some View {
    let active = client.data.chats.filter { $0.active || $0.waiting > 0 }
    let projects = Dictionary(grouping: client.data.projects, by: \.group)
    let chatsByProject = client.data.chats.reduce(into: [String: Int]()) { counts, chat in
      counts[chat.project, default: 0] += 1
    }
    let canMove = order.visible.count > 1
    List {
      Section {
        Overview(groupCount: projects.count)
          .listRowInsets(EdgeInsets())
          .listRowBackground(Color.clear)
      }
      if !active.isEmpty {
        Section {
          // Each task owns its hit area, including when the active list changes.
          ForEach(active) { chat in
            ChatRow(chat: chat, openChat: openChat)
              .listRowInsets(EdgeInsets())
              .listRowBackground(Color.paper)
              .listRowSeparator(.hidden)
              .overlay(alignment: .bottom) {
                if chat.id != active.last?.id { Divider().padding(.leading, 44) }
              }
          }
        } header: {
          Text("当前任务").font(.headline).foregroundStyle(.primary)
            .textCase(nil).listRowInsets(EdgeInsets())
        }
      }
      Section {
        if projects.isEmpty {
          Text("暂无项目").font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity)
            .listRowBackground(Color.paper)
        } else {
          ForEach(order.visible, id: \.self) { name in
            let members = projects[name, default: []]
            let chats = members.reduce(0) { $0 + chatsByProject[$1.id, default: 0] }
            distribution(name, count: members.count, chats: chats)
              .listRowInsets(
                EdgeInsets(
                  top: name == order.visible.first ? 18 : 9, leading: 18,
                  bottom: name == order.visible.last ? 18 : 9, trailing: 18)
              )
              .listRowBackground(Color.paper)
              .listRowSeparator(.hidden)
              .moveDisabled(!canMove)
          }
          .onMove { offsets, destination in
            let names = order.moving(from: offsets, to: destination)
            if names != order.all { saveOrder(names) }
          }
        }
      } header: {
        HStack {
          Text("项目分布").font(.headline).foregroundStyle(.primary)
          Spacer()
          if canMove {
            Text("长按拖动排序").font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
          }
        }.textCase(nil).listRowInsets(EdgeInsets())
      }
    }
    .listStyle(.insetGrouped).listSectionSpacing(16)
    .contentMargins(.top, 8, for: .scrollContent)
    .safeAreaInset(edge: .top, spacing: 0) {
      HStack {
        Text("统计").font(.title2.bold()).accessibilityAddTraits(.isHeader)
        Spacer()
        Menu {
          Button {
            showSettings = true
          } label: {
            Label("设置", systemImage: "gearshape")
          }
        } label: {
          Image(systemName: "ellipsis.circle").font(.title2).frame(width: 44, height: 44)
        }.accessibilityLabel("统计菜单")
      }.padding(.leading, 20).padding(.trailing, 10).background(Color.canvas)
    }
    .sheet(isPresented: $showSettings) { ShareSettings(order: order) }
    .scrollContentBackground(.hidden).frame(maxWidth: 720)
    .refreshable { await client.refresh() }
  }

  private func distribution(_ name: String, count: Int, chats: Int) -> some View {
    let totals = "\(count) 个项目 · \(chats) 个会话"
    return VStack(spacing: 8) {
      ViewThatFits(in: .horizontal) {
        HStack {
          Text(name).fontWeight(.medium).fixedSize()
          Spacer(minLength: 12)
          Text(totals).fixedSize().foregroundStyle(.secondary)
        }
        VStack(alignment: .leading, spacing: 4) {
          Text(name).fontWeight(.medium)
          Text(totals).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
      }.font(.subheadline).monospacedDigit()
      ProgressView(value: Double(count), total: Double(client.data.projects.count))
        .tint(Color.iris)
    }
    .contentShape(Rectangle())
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(name).accessibilityValue(totals)
    .accessibilityIdentifier("distribution-\(name)")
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
