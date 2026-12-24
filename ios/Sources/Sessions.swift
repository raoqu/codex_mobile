import SwiftUI

struct Sessions: View {
  @EnvironmentObject private var client: Client
  let order: GroupOrder
  let saveOrder: ([String]) -> Void
  let openChat: (String) -> Void

  var body: some View {
    let lists = client.sessions
    List {
      Section {
        Overview(groupCount: order.visible.count)
          .listRowInsets(EdgeInsets())
          .listRowBackground(Color.clear)
      }
      if !lists.active.isEmpty {
        section("当前任务", count: lists.active.count) {
          ForEach(lists.active) { chat in
            ChatRow(chat: chat, openChat: openChat, showWaiting: false)
              .accessibilityIdentifier("active-" + chat.id)
          }
        }
      }
      if !lists.queued.isEmpty {
        section("排队任务", count: lists.queued.count) {
          ForEach(lists.queued) { chat in
            entry(chat, queued: true)
          }
        }
      }
      if !lists.unread.isEmpty || !lists.read.isEmpty {
        section("最近完成", count: lists.unread.count, canMarkAllRead: !lists.unread.isEmpty) {
          ForEach(lists.unread) { chat in
            entry(chat, unread: true)
          }
          ForEach(lists.read) { chat in
            entry(chat)
          }
        }
      }
      ProjectDistribution(order: order, saveOrder: saveOrder)
    }
    .listStyle(.insetGrouped).listSectionSpacing(16)
    .contentMargins(.top, 8, for: .scrollContent)
    .safeAreaInset(edge: .top, spacing: 0) {
      Text("会话").font(.title2.bold()).accessibilityAddTraits(.isHeader)
        .padding(.horizontal, 20).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .background(Color.canvas)
    }
    .scrollContentBackground(.hidden).frame(maxWidth: 720)
    .refreshable { await client.refresh() }
  }

  private func section<Rows: View>(
    _ title: String, count: Int, canMarkAllRead: Bool = false,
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
      }.textCase(nil).listRowInsets(EdgeInsets())
    }
  }

  private func entry(_ chat: Chat, queued: Bool = false, unread: Bool = false) -> some View {
    Button {
      openChat(chat.id)
    } label: {
      HStack(spacing: 9) {
        Group {
          if queued {
            Image(systemName: "clock").foregroundStyle(Color.warningText)
          } else if unread {
            Circle().fill(.green).frame(width: 9, height: 9)
          } else {
            Image(systemName: "checkmark").foregroundStyle(.secondary)
          }
        }.font(.footnote).frame(width: 20)
        Text(chat.title).font(.subheadline).fontWeight(unread ? .semibold : .regular)
          .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        if queued {
          Text("\(chat.waiting) 条").font(.caption.weight(.semibold)).monospacedDigit()
            .foregroundStyle(Color.warningText).fixedSize()
        }
        Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(.tertiary)
      }.padding(.horizontal, 15).frame(minHeight: 44).contentShape(Rectangle())
    }
    .buttonStyle(.plain).accessibilityLabel(Text(chat.title))
    .accessibilityValue(queued ? "\(chat.waiting) 条排队消息" : (unread ? "未读" : "已读"))
    .accessibilityIdentifier((queued ? "queued-" : "completed-") + chat.id)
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
        let projects = Dictionary(grouping: client.data.projects, by: \.group)
        let chatsByProject = client.data.chats.reduce(into: [String: Int]()) { counts, chat in
          counts[chat.project, default: 0] += 1
        }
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
