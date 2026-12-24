import SwiftUI

struct Sessions: View {
  @EnvironmentObject private var client: Client
  let groupCount: Int
  let openChat: (String) -> Void

  var body: some View {
    let lists = client.sessions
    List {
      Section {
        Overview(groupCount: groupCount)
          .listRowInsets(EdgeInsets())
          .listRowBackground(Color.clear)
      }
      section("当前任务", placeholder: lists.active.isEmpty ? "暂无执行中的任务" : nil) {
        ForEach(lists.active) { chat in
          ChatRow(chat: chat, openChat: openChat, showWaiting: false)
            .accessibilityIdentifier("active-" + chat.id)
        }
      }
      section("排队任务", placeholder: lists.queued.isEmpty ? "暂无排队消息" : nil) {
        ForEach(lists.queued) { chat in
          entry(chat, queued: true)
        }
      }
      section(
        "最近完成", placeholder: lists.unread.isEmpty && lists.read.isEmpty ? "暂无已完成的会话" : nil,
        canMarkAllRead: !lists.unread.isEmpty
      ) {
        ForEach(lists.unread) { chat in
          entry(chat, unread: true)
        }
        ForEach(lists.read) { chat in
          entry(chat)
        }
      }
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
    _ title: String, placeholder: String?, canMarkAllRead: Bool = false,
    @ViewBuilder rows: () -> Rows
  ) -> some View {
    Section {
      Group {
        if let placeholder {
          Text(placeholder).font(.subheadline).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 44)
        } else {
          rows()
        }
      }
      .listRowInsets(EdgeInsets())
      .listRowBackground(Color.paper)
    } header: {
      HStack {
        Text(title).font(.headline).foregroundStyle(.primary)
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
