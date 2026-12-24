import SwiftUI

struct Conversation: View {
  let initialChat: Chat
  var didCreate: ((String) -> Void)? = nil
  var isDraft: Bool { initialChat.id.isEmpty }
  var chat: Chat { client.data.chats.first { $0.id == initialChat.id } ?? initialChat }
  @EnvironmentObject var client: Client
  @AppStorage(Appearance.storageKey) private var appearance = Appearance.system
  @State private var draft = ""
  @State private var files: [DraftFile] = []
  @State private var importing = false
  @State private var requestID = UUID().uuidString
  @State private var legacyDraft: String?
  @State private var sending = false
  @State private var history = false
  @State private var replay: Job?
  @State private var queue = false
  @State private var steering: String?
  @State private var queueError: String?
  @State private var confirm = false
  @State private var confirmArchive = false
  @State private var archiving = false
  @State private var following = true
  @FocusState private var focused: Bool
  var jobs: [Job] { client.data.jobs.filter { $0.chat == chat.id } }
  var running: Job? { jobs.first { $0.status == "running" } }
  var waiting: [Job] { jobs.filter(\.waiting) }
  var project: Project? { client.data.projects.first { $0.id == chat.project } }
  var emptyDescription: String {
    if isDraft { return "发送第一条消息后才会保存会话。" }
    if chat.desktop == true { return "主机会自动同步桌面端的新消息。" }
    if project?.desktop == true { return "发送首条消息后，会话将同步到 Mac 上的 Codex App。" }
    return "发送第一个任务，后续消息会沿用本次会话的上下文。"
  }
  var unavailable: Bool {
    chat.readOnly == true || project?.readOnly == true
      || ((chat.desktop == true || project?.desktop == true) && client.data.syncIssue != nil)
  }
  var onDesktop: Bool { chat.busy == true && !chat.running }
  var current: Bool { client.online && !client.replaying }
  var canArchive: Bool {
    current && !sending && !importing && !archiving && !chat.active && chat.waiting == 0
  }
  var canSend: Bool {
    !sending && !importing && !archiving && current
      && (!files.isEmpty || !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
  }
  var body: some View {
    VStack(spacing: 0) {
      if !client.online {
        Label(
          jobs.isEmpty ? "主机连接中，恢复后同步进度" : "正在显示缓存，恢复连接后同步",
          systemImage: "wifi.exclamationmark"
        ).font(.footnote).foregroundStyle(Color.warningText).padding(.vertical, 6)
      } else if client.replaying {
        Label("已显示缓存，正在同步", systemImage: "arrow.triangle.2.circlepath")
          .font(.footnote).foregroundStyle(.secondary).padding(.vertical, 6)
      }
      if let warning = client.data.syncIssue {
        Text(warning).font(.caption).foregroundStyle(Color.warningText)
      }
      transcript
      if archiving {
        ProgressView("正在归档…").font(.footnote).padding(.vertical, 6)
      }
      if unavailable {
        Label("当前会话仅供查看", systemImage: "eye")
          .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding()
          .background(.bar)
      } else {
        composer
      }
    }
    .background(Color.canvas).navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .principal) {
        VStack(spacing: 1) {
          Text(chat.title).font(.headline).lineLimit(1)
          HStack(spacing: 5) {
            Text(project?.name ?? "").lineLimit(1)
            if chat.mode == "serial" || (chat.mode == "inherit" && project?.mode == "serial") {
              SerialIndicator()
            }
          }.font(.caption2).foregroundStyle(.secondary)
        }
      }
      if !isDraft {
        ToolbarItem(placement: .topBarTrailing) {
          Menu {
            if chat.desktop == true {
              Label("已关联 Codex 桌面会话", systemImage: "desktopcomputer")
            } else if project?.desktop == true {
              Label(
                chat.thread == nil ? "待首次发送" : "正在同步到桌面", systemImage: "arrow.triangle.2.circlepath"
              )
            }
            Button {
              confirmArchive = true
            } label: {
              Label("归档会话", systemImage: "archivebox")
            }.disabled(!canArchive)
            Section("同项目调度") {
              ForEach(["inherit", "serial", "parallel"], id: \.self) { mode in
                Button {
                  client.act("mode", chat: chat.id, text: mode)
                } label: {
                  Label(modeName(mode), systemImage: mode == chat.mode ? "checkmark" : "")
                }
              }
              Text("同一会话内始终逐条执行。并行会话请避免修改同一文件。")
            }
            Section("上下文 · 已压缩 \(chat.compactions) 次") {
              if chat.window > 0 { Text("最近一轮约 \(chat.used) / \(chat.window) tokens") }
              Button {
                confirm = true
              } label: {
                Label("压缩上下文", systemImage: "arrow.down.right.and.arrow.up.left")
              }.disabled(!current || chat.thread == nil || unavailable || onDesktop)
            }
            Section("已完成的任务") {
              Toggle("显示完整过程", isOn: $history)
            }
            Menu {
              Picker("外观", selection: $appearance) {
                ForEach(Appearance.allCases, id: \.self) { option in
                  Label(option.title, systemImage: option.symbol).tag(option)
                }
              }.pickerStyle(.inline)
            } label: {
              Label("外观", systemImage: appearance.symbol)
            }
          } label: {
            Image(systemName: "ellipsis.circle")
          }.accessibilityLabel("会话菜单")
        }
      }
    }
    .onAppear { if isDraft { focused = true } }
    .alert("归档会话？", isPresented: $confirmArchive) {
      Button("取消", role: .cancel) {}
      Button(chat.thread == nil ? "从手机移除" : "归档") {
        guard canArchive else { return }
        archiving = true
        let id = chat.id
        Task {
          defer { archiving = false }
          do {
            try await client.perform("archive", chat: id)
          } catch is CancellationError {
          } catch {
            client.alert = error.localizedDescription
          }
        }
      }
    } message: {
      if chat.thread == nil {
        Text("「\(chat.title)」没有关联的 Codex 线程。仅从这台主机的移动会话列表移除。")
      } else {
        Text("「\(chat.title)」将从会话列表移除。关联的桌面会话会同步归档，可在 Codex 桌面端取消归档。")
      }
    }
    .confirmationDialog(
      "压缩将概括较早的上下文，可能消耗 Token。历史输出仍可查看。", isPresented: $confirm, titleVisibility: .visible
    ) {
      Button("加入压缩任务") { client.act("compact", chat: chat.id) }
    }
    .sheet(item: $replay) { job in
      CachedReplay(job: job).preferredColorScheme(appearance.scheme)
    }
    .sheet(isPresented: $queue) {
      NavigationStack {
        queueList
          .navigationTitle("任务队列").navigationBarTitleDisplayMode(.inline).toolbar {
            Button("完成") { queue = false }
          }
          .alert(
            "引导未完成",
            isPresented: Binding(get: { queueError != nil }, set: { if !$0 { queueError = nil } })
          ) {
            Button("好") { queueError = nil }
          } message: {
            Text(queueError ?? "")
          }
      }.presentationDetents([.medium, .large]).preferredColorScheme(appearance.scheme)
    }
  }
  var queueList: some View {
    List {
      if waiting.isEmpty { ContentUnavailableView("队列已清空", systemImage: "checkmark.circle") }
      ForEach(Array(waiting.enumerated()), id: \.element.id) { n, j in
        let pending = j.status == "steering" || steering == j.id
        HStack(alignment: .top, spacing: 12) {
          Text("\(n + 1)").monospacedDigit().foregroundStyle(.secondary)
          VStack(alignment: .leading, spacing: 4) {
            Text(j.prompt).lineLimit(4)
            SentAttachments(job: j, files: j.attachments)
            if (j.writerRetries ?? 0) > 0 {
              Text("等待 Mac 释放会话，主机会自动重试。").font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
              if pending {
                ProgressView().controlSize(.small)
                Text("引导中").foregroundStyle(.secondary)
              } else if let current = running, chat.running, !current.compact, !j.compact {
                Button {
                  steerQueued(j, into: current)
                } label: {
                  Label("引导", systemImage: "arrow.turn.down.right")
                    .fontWeight(.semibold).frame(minHeight: 42)
                }.disabled(current.turn == nil || steering != nil || unavailable)
                  .accessibilityHint("将这条输入加入当前轮次，不再单独执行")
                  .accessibilityIdentifier("steer-queued-\(n)")
              }
              Spacer()
              Button {
                client.act("up", chat: chat.id, job: j.id)
              } label: {
                Image(systemName: "arrow.up").frame(width: 44, height: 42)
              }.disabled(n == 0 || pending).accessibilityLabel("上移")
              Button(role: .destructive) {
                client.act("cancel", chat: chat.id, job: j.id)
              } label: {
                Image(systemName: "trash").frame(width: 44, height: 42)
              }.disabled(pending).accessibilityLabel("取消排队")
            }.font(.subheadline).buttonStyle(.borderless).disabled(!current)
          }
        }.listRowBackground(Color.paper)
      }
    }.scrollContentBackground(.hidden).background(Color.canvas)
  }
  func steerQueued(_ input: Job, into current: Job) {
    guard steering == nil else { return }
    steering = input.id
    Task {
      defer { steering = nil }
      do {
        try await client.perform("steerQueued", chat: input.chat, job: current.id, queued: input.id)
      } catch {
        queueError = error.localizedDescription
      }
    }
  }
  func modeName(_ mode: String) -> String {
    switch mode {
    case "parallel": return "允许并行"
    case "serial": return "独占执行"
    default: return project?.mode == "parallel" ? "跟随项目（并行）" : "跟随项目（串行）"
    }
  }
  var transcript: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 21) {
          if !isDraft && client.loadingHistory {
            ProgressView("正在加载历史").font(.caption).frame(maxWidth: .infinity)
          } else if !isDraft && client.canLoadMore {
            Button("载入更早的任务") {
              following = false
              client.more()
            }.disabled(!current).frame(maxWidth: .infinity)
          }
          if isDraft || (jobs.isEmpty && client.data.selected == chat.id && !client.loadingHistory)
          {
            ContentUnavailableView {
              Label(
                isDraft ? "新会话" : (chat.desktop == true ? "暂无可见历史" : "未发送的草稿"),
                systemImage: "text.bubble")
            } description: {
              Text(emptyDescription)
            } actions: {
              if !isDraft && chat.desktop != true && chat.thread == nil && draft.isEmpty
                && !unavailable
              {
                Button("将标题填入输入框") {
                  draft = chat.title
                  focused = true
                }
              }
            }.padding(.top, 68)
          } else if !jobs.isEmpty && jobs.allSatisfy(\.waiting) {
            Label("首条消息已排队，等待执行", systemImage: "clock")
              .font(.callout).foregroundStyle(.secondary)
          }
          ForEach(jobs.filter { !$0.waiting }) { j in
            TurnView(job: j, all: history) { replay = j }
          }
          Color.clear.frame(height: 1).id("bottom")
        }.padding(.horizontal, 16).padding(.top, 18).frame(maxWidth: 760)
          .onGeometryChange(for: CGFloat.self) {
            $0.size.height
          } action: { _ in
            // Thumbnails can finish after the last stream update.
            if following { proxy.scrollTo("bottom", anchor: .bottom) }
          }
      }.scrollDismissesKeyboard(.interactively)
        .simultaneousGesture(DragGesture(minimumDistance: 14).onChanged { _ in following = false })
        .onChange(of: client.data.jobs, initial: true) { _, _ in
          if following { proxy.scrollTo("bottom", anchor: .bottom) }
        }
        .onChange(of: focused) { _, active in
          if active && following { withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
        }
        .overlay(alignment: .bottomTrailing) {
          if !following {
            Button {
              following = true
              withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
            } label: {
              Image(systemName: "arrow.down").padding(12).background(.regularMaterial, in: .circle)
            }.padding(12).accessibilityLabel("回到最新")
          }
        }
    }
  }
  var composer: some View {
    VStack(spacing: 8) {
      if onDesktop {
        Label("桌面端正在执行，发送后将排队", systemImage: "desktopcomputer")
          .font(.footnote).foregroundStyle(.secondary)
      } else if running == nil && (waiting.first?.writerRetries ?? 0) > 0 {
        Label("等待 Mac 释放会话，可在队列中取消", systemImage: "clock")
          .font(.footnote).foregroundStyle(.secondary)
      } else if let r = running {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text(r.compact ? "压缩中" : (r.turn == nil ? "恢复会话中" : "执行中")).font(.caption.weight(.medium))
          Spacer()
          Button {
            client.act("stop", chat: chat.id, job: r.id)
          } label: {
            Label("停止", systemImage: "stop.fill").font(.caption.bold())
          }.disabled(!current || r.turn == nil).tint(Color.errorText)
        }.padding(.horizontal, 6)
      }
      if !waiting.isEmpty {
        Button {
          queue = true
        } label: {
          HStack {
            Image(systemName: "text.line.first.and.arrowtriangle.forward")
            Text("队列 · \(waiting.count)").bold()
            Text(waiting.first?.prompt ?? "").foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            Image(systemName: "chevron.up")
          }.font(.footnote).padding(.vertical, 6)
        }.accessibilityIdentifier("waiting")
      }
      if !files.isEmpty {
        DraftAttachments(files: $files).disabled(sending || importing)
      }
      HStack(alignment: .bottom, spacing: 6) {
        AttachmentPicker(files: $files, loading: $importing).disabled(sending)
          .onChange(of: files.map(\.id)) { _, _ in requestID = UUID().uuidString }
        TextField(
          onDesktop ? "加入队列…" : running == nil ? "发送任务…" : "排队或引导当前任务…", text: $draft,
          axis: .vertical
        ).lineLimit(
          1...6
        ).accessibilityIdentifier("composer").focused($focused).disabled(isDraft && sending)
          .padding(.vertical, 9)
          .onChange(of: draft) { _, _ in requestID = UUID().uuidString }
        if let r = running, !r.compact {
          Button("引导") { send(steer: r.id) }.font(.subheadline.bold()).frame(minHeight: 38)
            .disabled(!canSend || r.turn == nil)
        }
        Button {
          send(steer: nil)
        } label: {
          Group {
            if sending {
              ProgressView().tint(Color.onIris)
            } else if !onDesktop && running == nil && waiting.isEmpty {
              Image(systemName: "arrow.up").font(.headline)
            } else {
              Text("排队").font(.subheadline.bold())
            }
          }.foregroundStyle(canSend ? Color.onIris : Color.secondary).frame(
            minWidth: 38, minHeight: 38
          ).padding(
            .horizontal, !onDesktop && running == nil && waiting.isEmpty ? 0 : 8
          )
          .background(canSend ? Color.iris : Color.secondary.opacity(0.16), in: Capsule())
        }.disabled(!canSend).accessibilityLabel("发送到任务队列")
      }.padding(7).background(
        Color.paper, in: .rect(cornerRadius: 23)
      )
      .overlay { RoundedRectangle(cornerRadius: 23).stroke(Color.secondary.opacity(0.16)) }
    }.padding(.horizontal, 14).padding(.vertical, 8).background(.bar)
  }
  func send(steer: String?) {
    guard canSend else { return }
    let original = draft
    let text =
      original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "请查看附件。" : original
    let attachments = files
    let key = requestID
    sending = true
    following = true
    Task {
      defer { sending = false }
      do {
        if isDraft {
          if legacyDraft == nil {
            let result = try await client.create(
              project: chat.project, prompt: text, id: key, files: attachments)
            if result.queued {
              didCreate?(result.chat)
              return
            }
            legacyDraft = result.chat
          }
          if let legacyDraft {
            try await client.perform(
              "enqueue", chat: legacyDraft, text: text, id: key, files: attachments)
            didCreate?(legacyDraft)
          }
          return
        }
        try await client.perform(
          steer == nil ? "enqueue" : "steer", chat: chat.id, job: steer ?? "", text: text, id: key,
          files: attachments)
        if draft == original { draft = "" }
        files.removeAll()
      } catch is CancellationError {
      } catch { client.alert = error.localizedDescription }
    }
  }
}

struct TurnView: View {
  let job: Job
  let all: Bool
  let replay: () -> Void
  @State private var detail: Bool?
  var expanded: Bool { detail ?? all }
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Spacer(minLength: 30)
        VStack(alignment: .leading, spacing: 6) {
          SentAttachments(job: job, files: job.attachments)
          if !job.prompt.isEmpty { Text(job.prompt).textSelection(.enabled) }
        }.padding(.horizontal, 15).padding(.vertical, 11)
          .background(Color.prompt, in: .rect(cornerRadius: 18))
      }
      HStack(spacing: 8) {
        Mark(size: 24)
        Text("Codex").font(.subheadline.bold())
        Text(
          Date(timeIntervalSince1970: job.created), format: .dateTime.month().day().hour().minute()
        ).font(.caption).foregroundStyle(
          .secondary)
        Spacer()
        if job.items?.isEmpty == false {
          Button(action: replay) {
            Image(systemName: "play.circle").frame(width: 40, height: 40)
          }.accessibilityLabel("回放缓存").accessibilityHint("按顺序播放本轮已收到的步骤")
        }
        if job.status == "completed" && !(job.items ?? []).isEmpty {
          Button {
            detail = !expanded
          } label: {
            Label(
              expanded ? "仅总结" : "全过程", systemImage: expanded ? "text.alignleft" : "list.bullet"
            ).font(.caption.weight(.medium))
          }
        }
        if job.status == "canceled" { Text("已取消").font(.caption).foregroundStyle(.secondary) }
      }
      if job.status == "completed" && !expanded, let summary = job.summary, !summary.isEmpty {
        Prose(job: job, text: summary)
        if !summary.contains("![") {
          ForEach((job.items ?? []).filter { $0.kind == "image" }) { item in
            Output(job: job, item: item)
          }
        }
      } else {
        ForEach(job.items ?? []) { item in
          Output(job: job, item: item)
        }
        if (job.items ?? []).isEmpty, let summary = job.summary { Prose(job: job, text: summary) }
      }
      if let error = job.error {
        Label(error, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(
          Color.errorText
        )
        .textSelection(.enabled)
      }
    }.onChange(of: all) { _, _ in detail = nil }
  }
}
struct Output: View {
  let job: Job
  let item: Item
  @State private var open = false
  var body: some View {
    switch item.kind {
    case "message": Prose(job: job, text: item.text)
    case "image":
      if !item.text.isEmpty { Prose(job: job, text: item.text) }
      SentAttachments(job: job, files: item.attachments, compact: false)
    case "activity":
      Label(item.text, systemImage: "terminal").font(.caption).foregroundStyle(.secondary)
    case "steer":
      SentAttachments(job: job, files: item.attachments)
      Label("引导 · " + item.text, systemImage: "arrow.turn.down.right").font(.callout)
        .foregroundStyle(Color.iris)
    case "compact":
      Label(item.text, systemImage: "arrow.down.right.and.arrow.up.left").font(.caption)
        .foregroundStyle(.secondary)
    default:
      DisclosureGroup(isExpanded: $open) {
        Text([item.text, item.detail].compactMap { $0 }.joined(separator: "\n")).font(
          .system(.caption, design: .monospaced)
        ).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
      } label: {
        Label(
          item.text.isEmpty ? "执行详情" : item.text,
          systemImage: item.kind == "files"
            ? "doc.text" : item.kind == "plan" ? "checklist" : "terminal"
        )
        .font(.footnote).lineLimit(1).foregroundStyle(
          item.kind == "failed" ? Color.errorText : Color.secondary)
      }.padding(12).background(Color.paper, in: .rect(cornerRadius: 12))
    }
  }
}

// Freeze a value copy at open. The live conversation keeps receiving SSE
// updates underneath, including completion or a correction to an earlier item.
private struct CachedReplay: View {
  let job: Job
  @Environment(\.dismiss) private var dismiss
  @State private var step = 0
  @State private var playing = true

  var body: some View {
    let items = job.items ?? []
    NavigationStack {
      VStack(spacing: 0) {
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
              VStack(alignment: .leading, spacing: 6) {
                SentAttachments(job: job, files: job.attachments)
                if !job.prompt.isEmpty { Text(job.prompt).textSelection(.enabled) }
              }.padding(14).background(Color.prompt, in: .rect(cornerRadius: 18))
              ForEach(items.prefix(step)) { item in
                Output(job: job, item: item)
              }
              Color.clear.frame(height: 1).id("end")
            }.padding(16).frame(maxWidth: 760, alignment: .leading)
          }.onChange(of: step) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
        }
        HStack(spacing: 12) {
          Button {
            if step == items.count { step = 0 }
            playing.toggle()
          } label: {
            Image(
              systemName: playing
                ? "pause.fill" : step == items.count ? "arrow.counterclockwise" : "play.fill"
            )
            .frame(width: 44, height: 44)
          }.accessibilityLabel(playing ? "暂停" : step == items.count ? "重播" : "继续播放")
          Slider(
            value: Binding(
              get: { Double(step) },
              set: {
                playing = false
                step = Int($0)
              }),
            in: 0...Double(items.count), step: 1
          ).accessibilityLabel("回放进度")
          Text("\(step) / \(items.count)").font(.caption.monospacedDigit()).foregroundStyle(
            .secondary)
        }.padding(.horizontal).padding(.vertical, 8).background(.bar)
      }
      .background(Color.canvas)
      .navigationTitle("回放缓存").navigationBarTitleDisplayMode(.inline)
      .toolbar { Button("完成") { dismiss() } }
      .task(id: playing) {
        guard playing else { return }
        while step < items.count {
          do { try await Task.sleep(for: .seconds(2)) } catch { return }
          guard playing else { return }
          step += 1
        }
        playing = false
      }
    }
  }
}
