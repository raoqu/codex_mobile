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
    ZStack {
      RoundedRectangle(cornerRadius: size * 0.28).fill(
        LinearGradient(
          colors: [
            Color(red: 0.47, green: 0.46, blue: 1), Color(red: 0.24, green: 0.21, blue: 0.74),
          ], startPoint: .topLeading, endPoint: .bottomTrailing))
      Image(systemName: "chevron.right").offset(x: -size * 0.115)
      Rectangle().frame(width: size * 0.24, height: size * 0.06).offset(
        x: size * 0.15, y: size * 0.17)
    }.frame(width: size, height: size).font(.system(size: size * 0.44, weight: .bold))
      .foregroundStyle(.white)
  }
}

@main struct MobileApp: App {
  @StateObject private var client = Client()
  @Environment(\.scenePhase) var phase
  var body: some Scene {
    WindowGroup {
      Group {
        if client.pair == nil { Pairing() } else { Workspace() }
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
  @State private var settings = false
  @State private var creating: Project?
  @State private var collapsed = Set<String>()
  @State private var showAll = Set<String>()
  @State private var title = ""
  @State private var filter = ""
  var groups: [String] {
    var seen = Set<String>()
    let groups = client.data.projects.map(\.group).filter { seen.insert($0).inserted }
    return groups.filter { $0 == "置顶项目" } + groups.filter { $0 != "置顶项目" }
  }
  var body: some View {
    NavigationStack(path: $path) {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 16) {
          HStack {
            Mark()
            Text("Codex Mobile").font(.system(.title3, design: .rounded, weight: .bold))
            Spacer()
            Button {
              settings = true
            } label: {
              HStack(spacing: 6) {
                Circle().fill(client.online ? .green : .orange).frame(width: 7, height: 7)
                Text(client.online ? "已连接" : "重连中")
                Image(systemName: "chevron.down").font(.caption2)
              }.font(.caption.weight(.medium)).foregroundStyle(.primary).padding(.horizontal, 12)
                .padding(.vertical, 9).background(Color.paper, in: Capsule())
            }.buttonStyle(.plain).accessibilityLabel("连接设置")
          }.padding(.top, 8)
          Overview()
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
          if client.data.chats.count > 4 {
            HStack {
              Image(systemName: "magnifyingglass")
              TextField("搜索项目或会话", text: $filter)
              if !filter.isEmpty {
                Button {
                  filter = ""
                } label: {
                  Image(systemName: "xmark.circle.fill")
                }
              }
            }.padding(12).foregroundStyle(.secondary).background(
              Color.paper, in: .rect(cornerRadius: 14))
          }
          ForEach(groups, id: \.self) { group in
            let projects = client.data.projects.filter { $0.group == group && matches($0) }
            if !projects.isEmpty {
              HStack(spacing: 6) {
                Image(systemName: group == "置顶项目" ? "pin.fill" : "square.stack.3d.up")
                Text(group)
                Text("\(projects.count)").foregroundStyle(.tertiary)
              }.font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 6)
              ForEach(projects) { project in block(project) }
            }
          }
          if !filter.isEmpty && !client.data.projects.contains(where: matches) {
            ContentUnavailableView.search(text: filter)
          }
          if client.data.projects.isEmpty && !client.online {
            ProgressView("正在连接主机").frame(maxWidth: .infinity).padding(.top, 64)
          }
        }.padding(.horizontal, 18).padding(.bottom, 36).frame(maxWidth: 720)
      }.background(Color.canvas).toolbar(.hidden, for: .navigationBar)
        .refreshable { client.watch() }
        .navigationDestination(for: String.self) { id in
          if let c = client.data.chats.first(where: { $0.id == id }) {
            Conversation(chat: c).id(id)
          } else {
            if client.data.selected == id && !client.loadingHistory {
              ContentUnavailableView(
                "会话已移出列表", systemImage: "archivebox", description: Text("会话可能已在桌面端归档。"))
            } else {
              ProgressView("正在载入会话")
            }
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
    }
  }
  func matches(_ p: Project) -> Bool {
    filter.isEmpty || p.name.localizedCaseInsensitiveContains(filter)
      || client.data.chats.contains {
        $0.project == p.id && $0.title.localizedCaseInsensitiveContains(filter)
      }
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
  func block(_ p: Project) -> some View {
    let chats = client.data.chats.filter {
      $0.project == p.id
        && (filter.isEmpty || p.name.localizedCaseInsensitiveContains(filter)
          || $0.title.localizedCaseInsensitiveContains(filter))
    }
    let open = !collapsed.contains(p.id) || !filter.isEmpty
    let full = showAll.contains(p.id) || !filter.isEmpty
    let visible = full ? chats : Array(chats.prefix(3))
    return VStack(spacing: 0) {
      HStack(spacing: 8) {
        Button {
          withAnimation(.snappy) {
            if open { collapsed.insert(p.id) } else { collapsed.remove(p.id) }
          }
        } label: {
          HStack(spacing: 9) {
            Image(systemName: open ? "folder.fill" : "folder").foregroundStyle(Color.iris)
            Text(p.name).font(.headline).lineLimit(1)
            Image(systemName: "chevron.down").font(.caption2.bold()).foregroundStyle(.secondary)
              .rotationEffect(.degrees(open ? 0 : -90))
          }.frame(minHeight: 44)
        }.buttonStyle(.plain)
        Spacer(minLength: 0)
        if p.readOnly == true {
          Label("仅查看", systemImage: "eye").font(.caption).foregroundStyle(.secondary)
        } else {
          Menu {
            ForEach(["serial", "parallel"], id: \.self) { mode in
              Button {
                client.act("projectMode", project: p.id, text: mode)
              } label: {
                Label(
                  mode == "serial" ? "默认串行" : "默认并行", systemImage: mode == p.mode ? "checkmark" : ""
                )
              }
            }
            Text("并行会话共用项目目录，请避免同时修改同一文件。")
          } label: {
            Text(p.mode == "serial" ? "串行" : "并行").font(.caption.weight(.medium)).padding(
              .horizontal, 10
            ).padding(.vertical, 7).background(Color.iris.opacity(0.09), in: Capsule())
          }
          Button {
            title = ""
            creating = p
          } label: {
            Image(systemName: "plus").font(.headline).frame(width: 34, height: 44)
          }.accessibilityLabel("新建会话")
        }
      }.padding(.horizontal, 16).padding(.vertical, 5)
      if open {
        Divider().padding(.horizontal, 16)
        if chats.isEmpty && p.readOnly == true {
          Text("暂无可查看的会话").font(.footnote).foregroundStyle(.secondary).padding()
        } else if chats.isEmpty {
          Button {
            title = ""
            creating = p
          } label: {
            VStack(spacing: 10) {
              Image(systemName: "bubble.left.and.text.bubble.right").font(.title).foregroundStyle(
                Color.iris)
              Text("开始第一个会话").font(.subheadline.bold())
              Text("独立保留上下文，随时继续任务").font(.footnote).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity).padding(.vertical, 30)
          }.buttonStyle(.plain)
        } else {
          ForEach(visible) { c in
            NavigationLink(value: c.id) {
              HStack(spacing: 13) {
                Image(
                  systemName: c.active
                    ? "waveform"
                    : (c.pinned == true
                      ? "pin.fill" : (c.desktop == true ? "desktopcomputer" : "bubble.left"))
                ).foregroundStyle(
                  c.active ? Color.iris : .secondary
                ).symbolEffect(.variableColor, isActive: c.active)
                VStack(alignment: .leading, spacing: 4) {
                  Text(c.title).lineLimit(2).font(.body.weight(.medium))
                  if let timestamp = c.updated, c.mode == "inherit" {
                    Text(
                      Date(timeIntervalSince1970: Double(timestamp) / 1000),
                      format: .dateTime.month().day().hour().minute()
                    ).font(.caption2).foregroundStyle(.secondary)
                  }
                  if c.mode != "inherit" {
                    Text(c.mode == "parallel" ? "允许并行" : "独占执行").font(.caption).foregroundStyle(
                      .secondary)
                  }
                }
                Spacer()
                if c.waiting > 0 { Text("\(c.waiting) 排队").foregroundStyle(.orange).font(.caption) }
                if c.active {
                  Text(c.running ? "执行中" : "桌面运行中").font(.caption).foregroundStyle(Color.iris)
                } else if c.last == "failed" {
                  Image(systemName: "exclamationmark.circle").foregroundStyle(.red)
                }
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
              }.padding(.horizontal, 18).padding(.vertical, 16).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if c.id != visible.last?.id { Divider().padding(.leading, 51) }
          }
          if chats.count > 3 && filter.isEmpty {
            Divider().padding(.horizontal, 16)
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
    }.background(Color.paper, in: .rect(cornerRadius: 20))
  }
}

struct Overview: View {
  @EnvironmentObject var client: Client
  var body: some View {
    VStack(alignment: .leading, spacing: 24) {
      HStack(spacing: 8) {
        Text("研发工作台").font(.title2.bold())
        Spacer()
      }
      HStack(spacing: 25) {
        number("会话", client.data.chats.count)
        number("执行中", client.data.chats.filter(\.active).count)
        number("排队中", client.data.chats.reduce(0) { $0 + $1.waiting })
      }
    }
    .padding(22).foregroundStyle(.white)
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
