import SwiftUI

struct Sessions: View {
  @EnvironmentObject private var client: Client
  @AppStorage("sessionProjectNames") private var showProjectNames = false
  let order: GroupOrder
  let saveOrder: ([String]) -> Void
  let openChat: (String) -> Void
  let newChat: (String) -> Void
  let manageQueue: () -> Void

  var body: some View {
    let lists = client.sessions
    let projects = Dictionary(uniqueKeysWithValues: client.data.projects.map { ($0.id, $0) })
    let noTasks = lists.active.isEmpty && lists.queued.isEmpty
    let hasCompleted = !lists.unread.isEmpty || !lists.read.isEmpty
    List {
      Section {
        VStack(alignment: .trailing, spacing: 8) {
          Overview(groupCount: order.visible.count)
          if noTasks && !hasCompleted { listMode }
        }.listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
      }
      let pending = (client.data.plans ?? []).filter { $0.needsReview }
      if !pending.isEmpty {
        Section("待我处理") {
          ForEach(pending.reversed()) { p in
            PlanRow(plan: p, project: projects[p.project], inSessions: true)
          }
        }
      }
      if !lists.active.isEmpty {
        section("当前任务", count: lists.active.count, first: true) {
          ForEach(lists.active) { chat in
            entry(chat, .active, projects[chat.project])
          }
        }
      }
      if !lists.queued.isEmpty {
        section("排队任务", count: lists.queued.count, first: lists.active.isEmpty, queue: true) {
          ForEach(lists.queued) { chat in
            entry(chat, .queued, projects[chat.project])
          }
        }
      }
      if hasCompleted {
        section(
          "最近完成", count: lists.unread.count, first: noTasks,
          canMarkAllRead: !lists.unread.isEmpty
        ) {
          ForEach(lists.unread) { chat in
            entry(chat, .unread, projects[chat.project])
          }
          ForEach(lists.read) { chat in
            entry(chat, .read, projects[chat.project])
          }
        }
      }
      ProjectDistribution(order: order, saveOrder: saveOrder)
    }
    .listStyle(.insetGrouped).listSectionSpacing(16)
    .contentMargins(.top, 8, for: .scrollContent)
    .scrollContentBackground(.hidden).frame(maxWidth: 720)
    .refreshable { await client.refresh() }
  }

  private var listMode: some View {
    Button {
      showProjectNames.toggle()
    } label: {
      Image(systemName: showProjectNames ? "list.bullet.rectangle.fill" : "list.bullet")
        .font(.title3).foregroundStyle(Color.iris)
        .frame(width: 44, height: 44).contentShape(Rectangle())
    }.buttonStyle(.plain)
      .accessibilityLabel(showProjectNames ? "隐藏项目名称" : "显示项目名称")
      .accessibilityIdentifier("session-list-mode")
  }

  private func section<Rows: View>(
    _ title: String, count: Int, first: Bool, queue: Bool = false, canMarkAllRead: Bool = false,
    @ViewBuilder rows: () -> Rows
  ) -> some View {
    Section {
      rows()
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.paper)
    } header: {
      HStack {
        Text(count > 0 ? "\(title)(\(count))" : title).font(.headline).foregroundStyle(.primary)
        Spacer()
        if canMarkAllRead {
          Button {
            client.markAllRead()
          } label: {
            Image(systemName: "checkmark.circle").font(.title3).foregroundStyle(Color.iris)
              .frame(width: 44, height: 44).contentShape(Rectangle())
          }.buttonStyle(.plain).accessibilityLabel("全部已读")
        }
        if first { listMode }
        if queue {
          Button(action: manageQueue) {
            Image(systemName: "list.bullet.clipboard").font(.title3).foregroundStyle(Color.iris)
              .frame(width: 44, height: 44).contentShape(Rectangle())
          }.buttonStyle(.plain).accessibilityLabel("管理排队任务")
            .accessibilityIdentifier("manage-queue")
        }
      }.textCase(nil).listRowInsets(EdgeInsets())
    }
  }

  private func entry(_ chat: Chat, _ kind: ChatRow.Kind, _ project: Project?) -> some View {
    let name = showProjectNames ? project?.name : nil
    let row = ChatRow(chat: chat, openChat: openChat, kind: kind, projectName: name)
    let id = (kind == .active ? "active-" : kind == .queued ? "queued-" : "completed-") + chat.id
    return HStack(spacing: 0) {
      if kind == .active {
        row.accessibilityIdentifier(id)
      } else {
        row.accessibilityLabel(name.map { "\(chat.title)，\($0)" } ?? chat.title)
          .accessibilityValue(
            kind == .queued ? "\(chat.waiting) 条排队消息" : (kind == .unread ? "未读" : "已读")
          )
          .accessibilityIdentifier(id)
      }
      Menu {
        Section(project?.name ?? "项目不可用") {
          Button("新建会话", systemImage: "square.and.pencil") {
            newChat(chat.project)
          }.disabled(project == nil || project?.readOnly == true)
        }
      } label: {
        Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(.tertiary)
          .frame(width: 44, height: 44).contentShape(Rectangle())
      }.buttonStyle(.plain)
        .accessibilityLabel("会话操作").accessibilityValue(chat.title)
        .accessibilityIdentifier("menu-" + id)
    }
  }
}

private struct ProjectDistribution: View {
  @State private var expanded = false
  @EnvironmentObject var client: Client
  let order: GroupOrder
  let saveOrder: ([String]) -> Void

  var body: some View {
    let canMove = order.visible.count > 1
    Section {
      if expanded {
        let chatsByProject = client.data.chats.reduce(into: [String: Int]()) { counts, chat in
          counts[chat.project, default: 0] += 1
        }
        if order.visible.isEmpty {
          Text("暂无项目").font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity)
            .listRowBackground(Color.paper)
        } else {
          ForEach(order.visible, id: \.self) { name in
            let members = order.members[name, default: []]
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
      }
    } header: {
      HStack {
        Text("项目分布").font(.headline).foregroundStyle(.primary)
        Spacer()
        if expanded && canMove {
          Text("长按拖动排序").font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
        }
        Button {
          withAnimation(.snappy) { expanded.toggle() }
        } label: {
          Image(systemName: expanded ? "chevron.up" : "chevron.down")
            .font(.body.weight(.semibold)).foregroundStyle(Color.iris)
            .frame(width: 44, height: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(expanded ? "收起项目分布" : "展开项目分布")
      }.textCase(nil).listRowInsets(EdgeInsets())
    }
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
