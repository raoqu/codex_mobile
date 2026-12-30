import SwiftUI

struct QueueManager: View {
  let completed: [String]
  @EnvironmentObject private var client: Client
  @State private var editing: QueueEdit?
  @State private var deleting = false
  @State private var move: (version: String, rows: [Job])?
  @State private var issue: String?

  private var ready: Bool {
    client.online && !client.loadingHistory && !client.replaying && move == nil && !deleting
  }

  var body: some View {
    let snapshot = client.data
    VStack(spacing: 0) {
      if !client.online {
        Label(client.issue ?? "正在连接主机", systemImage: "wifi.exclamationmark")
          .font(.footnote).foregroundStyle(Color.warningText).padding()
      }
      if let version = snapshot.queueVersion {
        if snapshot.jobs.isEmpty && completed.isEmpty {
          ContentUnavailableView("队列已清空", systemImage: "checkmark.circle")
        } else {
          list(snapshot, version: version)
        }
      } else if client.loadingHistory || !client.online {
        ProgressView("正在载入排队任务").frame(maxHeight: .infinity)
      } else {
        ContentUnavailableView(
          "请更新 Mac 主机", systemImage: "desktopcomputer",
          description: Text("管理全部排队任务需要 1.53 或更新版本的主机。仍可返回会话查看各自的队列。"))
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.canvas)
    .navigationTitle("排队任务").navigationBarTitleDisplayMode(.inline)
    .sheet(item: $editing) { edit in QueueEditor(edit: edit) }
    .alert(
      "队列操作未完成",
      isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })
    ) {
      Button("好") { issue = nil }
    } message: {
      Text(issue ?? "")
    }
  }

  private func list(_ snapshot: Snapshot, version: String) -> some View {
    let rows = move.flatMap { $0.version == version ? $0.rows : nil } ?? snapshot.jobs
    let chats = Dictionary(uniqueKeysWithValues: snapshot.chats.map { ($0.id, $0) })
    let projects = Dictionary(uniqueKeysWithValues: snapshot.projects.map { ($0.id, $0) })
    return List {
      if !completed.isEmpty {
        let finished = completed.compactMap { chats[$0] }
        Section("本次完成") {
          ForEach(finished) { chat in
            NavigationLink(value: Destination.chat(chat.id)) {
              VStack(alignment: .leading, spacing: 4) {
                Text(chat.title).font(.body).lineLimit(2)
                if let project = projects[chat.project] {
                  Text(project.name).font(.caption).foregroundStyle(.secondary)
                }
              }
            }.listRowBackground(Color.paper)
          }
          if finished.count < completed.count {
            Text("部分会话已移出列表").foregroundStyle(.secondary)
          }
        }
      }
      if !rows.isEmpty {
        Section {
          ForEach(rows) { job in
            if let chat = chats[job.chat], let project = projects[chat.project] {
              QueueRow(job: job, chat: chat, project: project)
                .listRowBackground(Color.paper)
                .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                .moveDisabled(!ready || rows.count < 2 || job.status != "queued")
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                  if ready, job.status == "queued", let token = snapshot.versions?[job.id] {
                    Button("删除", systemImage: "trash") {
                      cancel(job, version: token)
                    }.tint(.red).accessibilityHint("取消这条排队任务")
                    if !job.compact && job.goal != true && chat.readOnly != true
                      && project.readOnly != true
                    {
                      Button("修改", systemImage: "pencil") {
                        editing = QueueEdit(job: job, version: token, title: chat.title)
                      }.tint(.indigo)
                    }
                  }
                }
            }
          }
          .onMove { offsets, destination in
            reorder(rows, from: offsets, to: destination, version: version)
          }
        } header: {
          HStack {
            Text("共 \(rows.count) 条").font(.subheadline.weight(.medium))
            Spacer()
            if move != nil || deleting {
              ProgressView().controlSize(.small)
            } else {
              Text(rows.count > 1 ? "长按拖动排序 · 左滑管理" : "左滑管理").font(.caption)
            }
          }.textCase(nil).listRowInsets(EdgeInsets())
        } footer: {
          Text("同一会话始终串行，不同项目互不等待。同一项目中，并行会话可以同时执行，独占任务会等待其他会话结束并阻止后续任务插队。")
        }
      }
    }
    .listStyle(.insetGrouped).contentMargins(.top, 12, for: .scrollContent)
    .scrollContentBackground(.hidden).frame(maxWidth: 720)
    .refreshable { await client.refresh() }
  }

  private func reorder(_ rows: [Job], from offsets: IndexSet, to destination: Int, version: String)
  {
    guard ready, offsets.count == 1, let from = offsets.first, rows.indices.contains(from),
      (0...rows.count).contains(destination)
    else { return }
    let to = destination > from ? destination - 1 : destination
    guard to != from else { return }
    guard rows[min(from, to)...max(from, to)].allSatisfy({ $0.status == "queued" }) else {
      issue = "正在确认引导，请稍后再调整顺序。"
      return
    }
    var result = rows
    result.move(fromOffsets: offsets, toOffset: destination)
    move = (version, result)
    Task {
      defer { move = nil }
      do {
        try await client.updateQueue("moveQueued", job: rows[from], version: version, position: to)
      } catch { issue = error.localizedDescription }
    }
  }

  private func cancel(_ job: Job, version: String) {
    guard ready else { return }
    deleting = true
    Task {
      defer { deleting = false }
      do {
        try await client.updateQueue("cancel", job: job, version: version)
      } catch { issue = error.localizedDescription }
    }
  }
}

private struct QueueRow: View {
  let job: Job
  let chat: Chat
  let project: Project

  private var policy: (name: String, color: Color) {
    switch chat.mode {
    case "serial": return ("独占项目", .warningText)
    case "parallel": return ("允许并行", .iris)
    default: return project.mode == "serial" ? ("项目串行", .warningText) : ("项目并行", .iris)
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack(spacing: 6) {
        Text(project.name).foregroundStyle(Color.iris)
        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
        Text(chat.title).foregroundStyle(.secondary)
        Spacer(minLength: 0)
        Text(policy.name).fontWeight(.medium).fixedSize()
          .foregroundStyle(policy.color)
          .padding(.horizontal, 7).padding(.vertical, 3)
          .background(
            policy.color.opacity(0.12), in: Capsule())
      }.font(.caption).lineLimit(1)
      Text(InlineSyntax.prompt(job.prompt)).fixedSize(horizontal: false, vertical: true)
      SentAttachments(job: job, files: job.attachments)
      if job.status == "steering" {
        Label("引导中", systemImage: "arrow.turn.down.right")
          .font(.caption).foregroundStyle(.secondary)
      } else if (job.writerRetries ?? 0) > 0 {
        Text("等待 Mac 释放会话，主机会自动重试。").font(.caption).foregroundStyle(.secondary)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
  }
}

struct QueueEdit: Identifiable {
  let job: Job
  let version, title: String
  var id: String { job.id }
}

struct QueueEditor: View {
  let edit: QueueEdit
  @EnvironmentObject private var client: Client
  @Environment(\.dismiss) private var dismiss
  @State private var text: String
  @State private var saving = false
  @State private var issue: String?
  @FocusState private var focused: Bool

  init(edit: QueueEdit) {
    self.edit = edit
    _text = State(initialValue: edit.job.prompt)
  }

  var body: some View {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let changed = client.data.versions?[edit.id] != edit.version
    NavigationStack {
      VStack(alignment: .leading, spacing: 12) {
        Text(edit.title).lineLimit(2).font(.subheadline).foregroundStyle(.secondary)
        TextEditor(text: $text).focused($focused).scrollContentBackground(.hidden)
          .padding(10).background(Color.paper, in: .rect(cornerRadius: 16))
          .accessibilityLabel("任务内容").disabled(saving)
        if let files = edit.job.attachments, !files.isEmpty {
          Label("保留原有的 \(files.count) 个附件", systemImage: "paperclip")
            .font(.footnote).foregroundStyle(.secondary)
        }
        if !saving {
          if changed {
            Text("任务已变化或已离开队列。可复制修改的内容后返回。").foregroundStyle(Color.warningText)
          } else if !client.online {
            Text("正在重新连接主机，恢复后可保存。").foregroundStyle(Color.warningText)
          } else if client.replaying {
            Text("正在同步队列，完成后可保存。").foregroundStyle(Color.warningText)
          } else if let issue {
            Text(issue).foregroundStyle(Color.errorText)
            if client.data.queueVersion == nil {
              Text("修改排队任务需要 1.53 或更新版本的 Mac 主机。").font(.footnote).foregroundStyle(.secondary)
            }
          }
        }
      }
      .padding().background(Color.canvas)
      .navigationTitle("修改排队任务").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("取消") { dismiss() }.disabled(saving)
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("保存") {
            saving = true
            Task {
              defer { saving = false }
              do {
                try await client.updateQueue(
                  "editQueued", job: edit.job, version: edit.version, text: trimmed)
                dismiss()
              } catch { issue = error.localizedDescription }
            }
          }.disabled(
            saving || !client.online || client.replaying || changed || trimmed.isEmpty
              || trimmed == edit.job.prompt)
        }
      }
      .onAppear { focused = true }
    }
    .interactiveDismissDisabled(saving || text != edit.job.prompt)
  }
}
