import SwiftUI

extension Color {
  static let canvas = Color(uiColor: .systemGroupedBackground)
  static let paper = Color(uiColor: .secondarySystemGroupedBackground)
  static let iris = Color(
    UIColor {
      $0.userInterfaceStyle == .dark
        ? UIColor(red: 0.65, green: 0.67, blue: 1, alpha: 1)
        : UIColor(red: 0.29, green: 0.30, blue: 0.84, alpha: 1)
    })
}
struct Mark: View {
  var size: CGFloat = 36
  var body: some View {
    Image("Terminal").resizable().frame(width: size, height: size)
      .clipShape(.rect(cornerRadius: size * 0.23, style: .continuous)).accessibilityHidden(true)
  }
}

struct ScheduleGlyph: View {
  let mode: String
  var body: some View {
    Image(systemName: mode == "parallel" ? "arrow.triangle.branch" : "arrow.right")
      .accessibilityLabel(mode == "parallel" ? "并行" : "串行")
  }
}

@main struct MobileApp: App {
  @StateObject private var client = Client()
  @Environment(\.scenePhase) var phase
  var body: some Scene {
    WindowGroup {
      Group {
        if client.pair == nil { Pairing() } else { Workspace().id(client.pair?.pin) }
      }
      .environmentObject(client).tint(.iris)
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

struct Workspace: View {
  @EnvironmentObject var client: Client
  @State private var path = [String]()
  @State private var tab = 0
  @State private var settings = false
  @State private var creating: Project?
  @State private var grouping: Project?
  @State private var collapsed = Set<String>()
  @State private var showAll = Set<String>()
  @State private var title = ""
  @State private var filter = ""
  @FocusState private var searching: Bool

  var groups: [String] {
    var seen = Set<String>()
    let names = client.data.groups ?? client.data.projects.map(\.group)
    let ordered = names.contains("置顶项目") ? ["置顶项目"] + names : names
    return ordered.filter { seen.insert($0).inserted }
  }

  var body: some View {
    NavigationStack(path: $path) {
      TabView(selection: $tab) {
        projects.tag(0)
        Statistics(groups: groups).tag(1)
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
      .navigationDestination(for: String.self) { id in
        if let c = client.data.chats.first(where: { $0.id == id }) {
          Conversation(chat: c).id(id)
        } else if client.data.selected == id && !client.loadingHistory {
          ContentUnavailableView(
            "会话已移出列表", systemImage: "archivebox", description: Text("会话可能已在桌面端归档。"))
        } else {
          ProgressView("正在载入会话")
        }
      }
      .onChange(of: path) { _, ids in client.select(ids.last ?? "") }
      .sheet(isPresented: $settings) { Pairing() }
      .alert(
        "新建会话",
        isPresented: Binding(get: { creating != nil }, set: { if !$0 { creating = nil } }),
        presenting: creating
      ) { p in
        TextField("会话标题", text: $title)
        Button("创建") { create(p, title) }.disabled(
          title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        Button("取消", role: .cancel) {}
      } message: { p in
        Text(p.name)
      }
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
        .background(selected ? Color.iris.opacity(0.1) : .clear, in: Capsule())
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
    for group in groups {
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

  var projects: some View {
    let rows = projectRows
    return ScrollView {
      LazyVStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 10) {
          HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索项目或会话", text: $filter).focused($searching).submitLabel(.search)
            if !filter.isEmpty {
              Button {
                filter = ""
              } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
              }.accessibilityLabel("清空搜索")
            }
          }.font(.subheadline).padding(.horizontal, 12).frame(minHeight: 42)
            .background(Color.paper, in: .rect(cornerRadius: 14))
          Button {
            settings = true
          } label: {
            HStack(spacing: 6) {
              Circle().fill(client.online ? .green : .orange).frame(width: 7, height: 7)
              Text(client.pair?.label ?? "连接").lineLimit(1).truncationMode(.tail).frame(
                maxWidth: 108)
              Image(systemName: "chevron.down").font(.caption2)
            }.font(.caption.weight(.medium)).padding(.horizontal, 12)
              .frame(minHeight: 42).background(Color.paper, in: Capsule())
          }.buttonStyle(.plain).accessibilityLabel("连接设置")
            .accessibilityValue((client.pair?.label ?? "") + (client.online ? " 已连接" : " 重连中"))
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
            .orange)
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
        if !filter.isEmpty && rows.isEmpty {
          ContentUnavailableView.search(text: filter)
        }
        if client.data.projects.isEmpty {
          if client.online {
            ContentUnavailableView(
              "暂无项目", systemImage: "folder", description: Text("请先在 Mac 上添加项目。"))
          } else {
            ProgressView("正在连接主机").frame(maxWidth: .infinity).padding(.top, 64)
          }
        }
      }.padding(.horizontal, 16).padding(.bottom, 16).frame(maxWidth: 720)
    }.scrollDismissesKeyboard(.interactively).refreshable { client.watch() }
  }

  func create(_ p: Project, _ name: String) {
    Task {
      do {
        let id = try await client.perform("new", project: p.id, text: name)
        collapsed.remove(p.id)
        path = [id]
      } catch { client.alert = error.localizedDescription }
    }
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
    } label: {
      VStack(spacing: 3) {
        ForEach(0..<3, id: \.self) { _ in
          Circle().frame(width: 3.5, height: 3.5)
        }
      }.frame(width: 44, height: 46).contentShape(Rectangle())
    }.accessibilityLabel("\(p.name) 项目菜单").accessibilityValue(p.group)
      .id(groups)
  }

  func modeMenu(_ p: Project) -> some View {
    Menu {
      ForEach(["serial", "parallel"], id: \.self) { mode in
        Button {
          client.act("projectMode", project: p.id, text: mode)
        } label: {
          Label(
            mode == "serial" ? "默认串行" : "默认并行",
            systemImage: mode == p.mode
              ? "checkmark" : (mode == "serial" ? "arrow.right" : "arrow.triangle.branch"))
        }
      }
      Text("并行会话共用项目目录，请避免同时修改同一文件。")
    } label: {
      ScheduleGlyph(mode: p.mode).font(.subheadline.bold()).frame(width: 32, height: 28)
        .background(Color.iris.opacity(0.09), in: .rect(cornerRadius: 9))
        .frame(width: 44, height: 46).contentShape(Rectangle())
    }.accessibilityLabel("项目调度").accessibilityValue(p.mode == "parallel" ? "并行" : "串行")
  }

  func block(_ p: Project, chats: [Chat]) -> some View {
    let open = !collapsed.contains(p.id) || !filter.isEmpty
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
            Image(systemName: "chevron.down").font(.caption2.bold()).foregroundStyle(.secondary)
              .rotationEffect(.degrees(open ? 0 : -90))
          }.frame(maxWidth: .infinity, minHeight: 46, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain)
        if p.readOnly == true {
          Image(systemName: "eye").foregroundStyle(.secondary).accessibilityLabel("仅查看")
        } else {
          modeMenu(p)
          Button {
            title = ""
            creating = p
          } label: {
            Image(systemName: "plus").font(.headline).frame(width: 44, height: 46).contentShape(
              Rectangle())
          }.accessibilityLabel("新建会话")
        }
        projectMenu(p)
      }.padding(.leading, 14).padding(.trailing, 2)
      if open {
        Divider().padding(.horizontal, 14)
        if chats.isEmpty && p.readOnly == true {
          Text("暂无可查看的会话").font(.footnote).foregroundStyle(.secondary).frame(minHeight: 44)
        } else if chats.isEmpty {
          Button {
            title = ""
            creating = p
          } label: {
            Label("开始第一个会话", systemImage: "bubble.left.and.text.bubble.right")
              .font(.subheadline).frame(maxWidth: .infinity, minHeight: 44)
          }
        } else {
          ForEach(visible) { c in
            ChatRow(chat: c)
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
      }
    }.background(Color.paper, in: .rect(cornerRadius: 17))
  }
}

struct ChatRow: View {
  let chat: Chat
  var body: some View {
    NavigationLink(value: chat.id) {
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
        if chat.mode != "inherit" {
          ScheduleGlyph(mode: chat.mode).foregroundStyle(.secondary)
        }
        if chat.waiting > 0 { Text("\(chat.waiting) 排队").foregroundStyle(.orange) }
        if chat.active {
          Text(chat.running ? "执行中" : "桌面运行中").foregroundStyle(Color.iris)
        } else if chat.last == "failed" {
          Image(systemName: "exclamationmark.circle").foregroundStyle(.red)
        }
        Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(.tertiary)
      }.font(.caption).padding(.horizontal, 15).frame(minHeight: 44).contentShape(Rectangle())
    }.buttonStyle(.plain)
  }
}

struct Statistics: View {
  @EnvironmentObject var client: Client
  let groups: [String]
  var body: some View {
    let active = client.data.chats.filter { $0.active || $0.waiting > 0 }
    let counts = Dictionary(grouping: client.data.projects, by: \.group).mapValues(\.count)
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 12) {
        Overview()
        if !active.isEmpty {
          Text("当前任务").font(.headline).padding(.top, 8)
          VStack(spacing: 0) {
            ForEach(active) { c in
              ChatRow(chat: c)
              if c.id != active.last?.id { Divider().padding(.leading, 44) }
            }
          }.background(Color.paper, in: .rect(cornerRadius: 17))
        }
        HStack {
          Text("项目分布").font(.headline)
          Spacer()
          Text("\(client.data.projects.count) 个项目").font(.subheadline).foregroundStyle(.secondary)
        }.padding(.top, 8)
        VStack(spacing: 18) {
          if counts.isEmpty {
            Text("暂无项目").font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity)
          }
          ForEach(groups, id: \.self) { name in
            if let count = counts[name] {
              VStack(spacing: 8) {
                HStack {
                  Text(name)
                  Spacer()
                  Text("\(count)").monospacedDigit().foregroundStyle(.secondary)
                }.font(.subheadline)
                ProgressView(value: Double(count), total: Double(client.data.projects.count))
              }
            }
          }
        }.padding(18).background(Color.paper, in: .rect(cornerRadius: 17))
      }.padding(16).frame(maxWidth: 720)
    }.refreshable { client.watch() }
  }
}

struct Overview: View {
  @EnvironmentObject var client: Client
  var body: some View {
    HStack(spacing: 25) {
      number("会话", client.data.chats.count)
      number("执行中", client.data.chats.filter(\.active).count)
      number("排队中", client.data.chats.reduce(0) { $0 + $1.waiting })
    }
    .frame(maxWidth: .infinity, alignment: .leading).padding(22).foregroundStyle(.white)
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
      }.allowsHitTesting(false)
    }
    .background(
      LinearGradient(
        colors: [
          Color(red: 0.14, green: 0.14, blue: 0.32), Color(red: 0.32, green: 0.31, blue: 0.78),
        ], startPoint: .leading, endPoint: .trailing)
    )
    .clipShape(.rect(cornerRadius: 24))
  }
  func number(_ label: String, _ value: Int) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      Text("\(value)").font(.system(.title, design: .rounded, weight: .semibold)).monospacedDigit()
      Text(label).font(.caption).opacity(0.8)
    }
  }
}
