import SwiftUI

struct Conversation: View {
  let initialChat: Chat
  let incoming: IncomingShare?
  let openChat: (String) -> Void
  @Environment(\.scenePhase) private var phase

  init(initialChat: Chat, incoming: IncomingShare? = nil, openChat: @escaping (String) -> Void) {
    self.initialChat = initialChat
    self.incoming = incoming
    self.openChat = openChat
    _draft = State(initialValue: incoming?.text ?? "")
    _files = State(initialValue: incoming?.files ?? [])
    _requestID = State(initialValue: (incoming?.id ?? UUID()).uuidString)
  }

  // Taps start in the transcript. Swiped drafts keep the normal composer
  // (including its focus and transfer bar) through a manual send.
  @State private var sendingAutomatically = false
  @State private var accepted: String?

  private var received: String? {
    guard let accepted, client.data.selected == accepted, !client.loadingHistory else { return nil }
    return accepted
  }

  private var showOutgoingShare: Bool { sendingAutomatically || incoming?.automatic == true }
  private var promptText: String {
    draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "请查看附件。" : draft
  }

  var chat: Chat { client.data.chats.first { $0.id == initialChat.id } ?? initialChat }
  @EnvironmentObject var client: Client
  @AppStorage(Appearance.storageKey) private var appearance = Appearance.system
  @AppStorage(Appearance.assistantNameKey) private var assistantName = Mark.displayName
  @State private var openedShare = false
  @State private var draft = ""
  @State private var files: [DraftFile] = []
  @State private var reading: FileProgress?
  @State private var transfer: FileProgress?
  @State private var requestID = UUID().uuidString
  @State private var lastSentID: String?
  @State private var sending = false
  @State private var retrying: String?
  @State private var branchSource: Job?
  @State private var history = false
  @State private var replay: Job?
  @State private var queue = false
  @State private var steering: String?
  @State private var queueMove: QueueMove?
  @State private var queueEdit: QueueEdit?
  @State private var sortJobID: String?
  @State private var queueError: String?
  @State private var confirm = false
  @State private var confirmArchive = false
  @State private var archiving = false
  @State private var following = true
  @FocusState private var focused: Bool
  var jobs: [Job] { incoming != nil ? [] : client.data.jobs.filter { $0.chat == chat.id } }
  var running: Job? { jobs.first { $0.status == "running" } }
  var waiting: [Job] { jobs.filter(\.waiting) }
  var project: Project? {
    client.data.projects.first { $0.id == chat.project } ?? incoming?.destination.project
  }
  var emptyDescription: String {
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
  var canSubmit: Bool {
    (current || incoming != nil) && !sending && reading == nil && !archiving && retrying == nil
  }
  var canArchive: Bool {
    canSubmit && !chat.active && chat.waiting == 0
  }
  var canSend: Bool {
    canSubmit
      && (!files.isEmpty || !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
  }
  var body: some View {
    VStack(spacing: 0) {
      if !client.online && !showOutgoingShare {
        Label(
          jobs.isEmpty ? "主机连接中，恢复后同步进度" : "正在显示缓存，恢复连接后同步",
          systemImage: "wifi.exclamationmark"
        ).font(.footnote).foregroundStyle(Color.warningText).padding(.vertical, 6)
      } else if client.replaying && !showOutgoingShare {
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
      if unavailable && incoming == nil {
        Label("当前会话仅供查看", systemImage: "eye")
          .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding()
          .background(.bar)
      } else {
        composer
      }
    }
    .background(Color.canvas).navigationBarTitleDisplayMode(.inline)
    .navigationBarBackButtonHidden(
      incoming != nil && accepted == nil && (sending || showOutgoingShare)
    )
    .onChange(of: received) { _, id in
      if let id { openChat(id) }
    }
    .task(id: phase) {
      guard let incoming, phase == .active, !openedShare else { return }
      if incoming.consumeSend() {
        sendingAutomatically = true
        openedShare = true
        send(steer: nil)
      } else {
        // When sharing from this app, the system sheet is still resigning
        // first responder as the URL arrives. Focus only after it has closed.
        try? await Task.sleep(for: .milliseconds(550))
        guard !Task.isCancelled, !sending else { return }
        openedShare = true
        focused = true
      }
    }
    .toolbar {
      ToolbarItem(placement: .principal) {
        VStack(spacing: 1) {
          Text(chat.title).font(.headline).lineLimit(1)
          HStack(spacing: 5) {
            if let incoming {
              Text(incoming.destination.pair.label)
              Text("·")
            }
            Text(project?.name ?? "").lineLimit(1)
            if chat.mode == "serial" || (chat.mode == "inherit" && project?.mode == "serial") {
              SerialIndicator()
            }
          }.font(.caption2).foregroundStyle(.secondary)
        }
      }
      if incoming == nil {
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
    .alert(
      "在分支中继续？",
      isPresented: Binding(get: { branchSource != nil }, set: { if !$0 { branchSource = nil } }),
      presenting: branchSource
    ) { job in
      Button("创建分支并发送") { retry(job, fork: true) }
      Button("取消", role: .cancel) {}
    } message: { _ in
      Text("新分支会保留原会话的上下文。这条消息和原附件只会发送到新分支。")
    }
    .sheet(item: $replay) { job in
      CachedReplay(job: job).preferredColorScheme(appearance.scheme)
    }
    .sheet(isPresented: $queue) {
      NavigationStack {
        queueList
          .navigationTitle("任务队列").navigationBarTitleDisplayMode(.inline)
          .sheet(item: $queueEdit) { edit in QueueEditor(edit: edit) }
          .alert(
            "队列操作未完成",
            isPresented: Binding(get: { queueError != nil }, set: { if !$0 { queueError = nil } })
          ) {
            Button("好") { queueError = nil }
          } message: {
            Text(queueError ?? "")
          }
      }
      .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
      .preferredColorScheme(appearance.scheme)
    }
  }
  private var canSortQueue: Bool {
    current && queueMove == nil && steering == nil && waiting.count > 1
      && waiting.allSatisfy { $0.status == "queued" }
  }

  var queueList: some View {
    let rows = queueMove?.result ?? waiting
    let sortable = canSortQueue
    let versions = client.data.versions
    return List {
      ForEach(rows) { job in
        let pending = job.status == "steering" || steering == job.id
        VStack(alignment: .leading, spacing: 4) {
          Text(InlineSyntax.prompt(job.prompt)).lineLimit(4)
          SentAttachments(job: job, files: job.attachments)
          if pending {
            HStack {
              ProgressView().controlSize(.small)
              Text("引导中").font(.caption).foregroundStyle(.secondary)
            }
          } else if (job.writerRetries ?? 0) > 0 {
            Text("等待 Mac 释放会话，主机会自动重试。").font(.caption).foregroundStyle(.secondary)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
        .listRowBackground(Color.paper)
        .moveDisabled(!sortable)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
          if current && !pending && queueMove == nil {
            // A destructive swipe removes the cell immediately. Only the host
            // snapshot should remove it, after cancellation is confirmed.
            Button("删除", systemImage: "trash") {
              Task {
                do {
                  try await client.perform("cancel", chat: job.chat, job: job.id)
                } catch {
                  queueError = error.localizedDescription
                }
              }
            }.tint(.red).accessibilityHint("取消这条排队任务")
            if !job.compact, job.goal != true, !unavailable, let version = versions?[job.id] {
              Button("修改", systemImage: "pencil") {
                queueEdit = QueueEdit(job: job, version: version, title: chat.title)
              }.tint(Color(red: 0, green: 0.47, blue: 0.46))
            }
            if sortable {
              Button("排序", systemImage: "arrow.up.arrow.down") {
                sortJobID = job.id
              }.tint(.indigo)
            }
            if let active = running, chat.running, !active.compact, !job.compact, job.goal != true,
              active.turn != nil, steering == nil, !unavailable
            {
              Button("引导", systemImage: "arrow.turn.down.right") {
                steerQueued(job, into: active)
              }.tint(.blue).accessibilityHint("将这条输入加入当前轮次，不再单独执行")
            }
          }
        }
      }
      .onMove { offsets, destination in
        moveQueue(rows, from: offsets, to: destination)
      }
    }
    .overlay {
      if rows.isEmpty { ContentUnavailableView("队列已清空", systemImage: "checkmark.circle") }
    }
    .environment(\.defaultMinListRowHeight, 44)
    .contentMargins(.top, 0, for: .scrollContent)
    .scrollContentBackground(.hidden).background(Color.canvas)
    .confirmationDialog(
      "长按任务上下拖动可调整顺序",
      isPresented: Binding(get: { sortJobID != nil }, set: { if !$0 { sortJobID = nil } }),
      titleVisibility: .visible, presenting: sortJobID
    ) { id in
      if sortable, let index = rows.firstIndex(where: { $0.id == id }) {
        if index > 0 {
          Button("移至队首") { moveQueue(rows, from: IndexSet(integer: index), to: 0) }
        }
        if index < rows.count - 1 {
          Button("移至队尾") { moveQueue(rows, from: IndexSet(integer: index), to: rows.count) }
        }
      }
      Button("取消", role: .cancel) {}
    }
  }

  private func moveQueue(_ rows: [Job], from offsets: IndexSet, to destination: Int) {
    guard canSortQueue, let move = QueueMove(rows, from: offsets, to: destination) else { return }
    queueMove = move
    Task {
      defer { queueMove = nil }
      do {
        try await client.moveQueued(move, chat: chat.id)
      } catch {
        queueError = error.localizedDescription
      }
    }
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
    let jobs = self.jobs
    let turns = jobs.transcriptTurns
    let target = running ?? turns.last
    let prompt = unavailable || onDesktop ? nil : target.flatMap(ReplyPrompt.init)
    let messages = TranscriptScroll(following: $following) {
      VStack(alignment: .leading, spacing: 21) {
        if showOutgoingShare {
          HStack {
            Spacer(minLength: 30)
            VStack(alignment: .leading, spacing: 8) {
              if !files.isEmpty {
                ScrollView(.horizontal) {
                  HStack {
                    ForEach(files) { file in
                      DraftTile(file: file).frame(width: 100, height: 100)
                    }
                  }
                }.scrollBounceBehavior(.basedOnSize)
              }
              Text(promptText).textSelection(.enabled)
              FileProgress.Bar(step: transfer ?? FileProgress("正在连接 Mac"))
            }
            .padding(.horizontal, 15).padding(.vertical, 11)
            .background(Color.prompt, in: .rect(cornerRadius: 18))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("outgoing-share")
          }
        } else if client.loadingHistory && incoming == nil {
          ProgressView("正在加载历史").font(.caption).frame(maxWidth: .infinity)
        } else if client.canLoadMore && incoming == nil {
          Button("载入更早的任务") {
            following = false
            client.more()
          }.disabled(!current).frame(maxWidth: .infinity)
        }
        if incoming == nil && jobs.isEmpty && client.data.selected == chat.id
          && !client.loadingHistory
        {
          ContentUnavailableView {
            Label(
              chat.desktop == true ? "暂无可见历史" : "未发送的草稿",
              systemImage: "text.bubble")
          } description: {
            Text(emptyDescription)
          } actions: {
            if chat.desktop != true && chat.thread == nil && draft.isEmpty
              && !unavailable
            {
              Button("将标题填入输入框") {
                draft = chat.title
                focused = true
              }
            }
          }.padding(.top, 68)
        } else if !jobs.isEmpty && turns.isEmpty {
          Label("首条消息已排队，等待执行", systemImage: "clock")
            .font(.callout).foregroundStyle(.secondary)
        }
        if turns.count > 1 {
          LazyVStack(alignment: .leading, spacing: 21) {
            ForEach(turns.dropLast()) { job in
              turn(job, prompt: job.id == target?.id ? prompt : nil)
            }
          }
          // On cached entry a tall row can extend past the stack's estimated
          // height. Keep both drawing and taps out of the live turn below.
          .clipped()
          .contentShape(Rectangle())
        }
        // The last turn can shrink by many screens when its summary replaces
        // the live output. Always lay it out, even at the previous offset.
        if let last = turns.last {
          turn(last, prompt: last.id == target?.id ? prompt : nil).id(last.id)
        }
      }
      .padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 22).frame(maxWidth: 760)
    }
    .overlay(alignment: .bottomTrailing) {
      if !following {
        Button {
          following = true
        } label: {
          Image(systemName: "arrow.down").padding(12).background(.regularMaterial, in: .circle)
        }.padding(12).accessibilityLabel("回到最新")
      }
    }
    // Only the transcript follows streaming output. Keep the focused field
    // and its scroll position independent of both the transcript and its overlay.
    return GeometryReader { viewport in
      VStack(spacing: 0) {
        messages.frame(minHeight: viewport.size.height * 0.3)
        if let prompt, let target {
          ReplyCard(
            prompt: prompt, job: target,
            enabled: canSubmit
              && (target.status != "running" || target.turn != nil),
            sending: $sending, following: $following
          )
          .id(prompt).id(target.id)
          .padding(.horizontal, 16).padding(.bottom, 8)
          .frame(maxWidth: 760)
          .layoutPriority(1)
        }
      }
    }
  }
  @ViewBuilder private func turn(_ job: Job, prompt: ReplyPrompt? = nil) -> some View {
    TurnView(
      job: job, assistantName: assistantName, all: history, onExpand: { following = false },
      replay: { replay = job },
      replaced: prompt?.replacesMessage == true ? prompt?.id : nil)
    if let branch = job.branch, client.data.chats.contains(where: { $0.id == branch }) {
      Button {
        openChat(branch)
      } label: {
        Label("查看分支", systemImage: "arrow.triangle.branch")
      }.buttonStyle(.bordered)
    } else if job.retryID != nil && !unavailable {
      HStack {
        Button {
          retry(job)
        } label: {
          if retrying == job.id {
            ProgressView().controlSize(.small)
          } else {
            Label("重试", systemImage: "arrow.clockwise")
          }
        }
        .accessibilityHint("在当前会话重新发送这条消息和原附件")
        if job.retry == "fork" {
          Button {
            branchSource = job
          } label: {
            Label("在分支中继续", systemImage: "arrow.triangle.branch")
          }
        }
      }
      .font(.subheadline.weight(.semibold)).buttonStyle(.bordered).tint(Color.iris)
      .controlSize(.large).disabled(!canSubmit)
    }
  }
  private func retry(_ job: Job, fork: Bool = false) {
    guard canSubmit, !unavailable, chat.id == job.chat else { return }
    retrying = job.id
    Task {
      defer {
        retrying = nil
        transfer = nil
      }
      do {
        if let branch = try await client.retry(job, fork: fork, progress: { transfer = $0 }) {
          openChat(branch)
        }
        following = true
      } catch is CancellationError {
      } catch { client.alert = error.localizedDescription }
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
          if chat.needsInput == true {
            Button {
              following = true
            } label: {
              Label("待回复", systemImage: "questionmark.bubble.fill").font(.footnote.bold())
            }
          } else if let folder = r.waitingForFolder {
            Label(
              "请在 Mac 上允许 host 访问「\(folder)」文件夹，授权后自动继续", systemImage: "folder.badge.questionmark"
            )
            .font(.footnote).fixedSize(horizontal: false, vertical: true)
          } else {
            ProgressView().controlSize(.small)
            Text(r.compact ? "压缩中" : (r.turn == nil ? "恢复会话中" : "执行中")).font(
              .caption.weight(.medium))
          }
          Spacer()
          Button {
            client.act("stop", chat: chat.id, job: r.id)
          } label: {
            Label("停止", systemImage: "stop.fill").font(.caption.bold())
          }.disabled(!current || (r.turn == nil && r.waitingForFolder == nil)).tint(Color.errorText)
        }.padding(.horizontal, 6)
      }
      if !waiting.isEmpty {
        Button {
          queue = true
        } label: {
          HStack {
            Image(systemName: "text.line.first.and.arrowtriangle.forward")
            Text("队列 · \(waiting.count)").bold()
            Text(String(InlineSyntax.prompt(waiting.first?.prompt ?? "").characters))
              .foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            Image(systemName: "chevron.up")
          }.font(.footnote).padding(.vertical, 6)
        }.accessibilityIdentifier("waiting")
      }
      if let incoming, !showOutgoingShare, !incoming.files.isEmpty, files.isEmpty {
        Button("恢复分享的附件", systemImage: "arrow.uturn.backward") { files = incoming.files }
          .disabled(reading != nil)
      }
      MessageComposer(
        draft: showOutgoingShare ? .constant("") : $draft,
        files: showOutgoingShare ? .constant([]) : $files,
        reading: $reading, transfer: showOutgoingShare ? nil : transfer, requestID: $requestID,
        focused: $focused, sending: sending, canSend: canSend && !showOutgoingShare,
        newChat: incoming != nil, sharing: incoming != nil,
        linkDraft: incoming?.hasLinks == true && !showOutgoingShare, onDesktop: onDesktop,
        running: running, queued: !waiting.isEmpty, send: send
      )
      // Restoring the original files after a failed tap is not a user edit.
      // Recreate the editor so its change handlers keep the same request ID.
      .id(showOutgoingShare ? incoming?.id.uuidString : lastSentID)
      .disabled(sending || showOutgoingShare)
    }.padding(.horizontal, 14).padding(.vertical, 8).background(.bar)
  }
  func send(steer: String?) {
    guard canSend else { return }
    let text = promptText
    let attachments = files
    let key = requestID
    sending = true
    following = true
    if let incoming {
      Task {
        do {
          let id = try await client.sendShare(
            incoming, prompt: text, id: key, files: attachments, progress: { transfer = $0 })
          // Keep the local message visible until the first chat snapshot is
          // ready, including when the POST wins the race with the catalog.
          accepted = id
          transfer = FileProgress("已发送，正在同步")
          client.select(id)
        } catch {
          sending = false
          sendingAutomatically = false
          transfer = nil
          if !(error is CancellationError) { client.alert = error.localizedDescription }
        }
      }
      return
    }
    Task {
      defer {
        sending = false
        transfer = nil
      }
      do {
        try await client.perform(
          steer == nil ? "enqueue" : "steer", chat: chat.id, job: steer ?? "", text: text, id: key,
          files: attachments, progress: { transfer = $0 })
        draft = ""
        files.removeAll()
        // Reset the text field's editing buffer only after the host accepts the message.
        lastSentID = key
        requestID = UUID().uuidString
      } catch is CancellationError {
      } catch { client.alert = error.localizedDescription }
    }
  }
}

// The height of a lazy stack includes estimates for offscreen turns. Keep
// the scroll position at the edge instead of chasing each revised estimate.
private struct TranscriptScroll<Content: View>: View {
  @Binding var following: Bool
  @ViewBuilder let content: Content

  var body: some View {
    if #available(iOS 18, *) {
      ScrollView { content }
        .scrollDismissesKeyboard(.interactively)
        .modifier(TranscriptPosition(following: $following))
    } else {
      GeometryReader { viewport in
        ScrollViewReader { proxy in
          ScrollView {
            content.frame(minHeight: viewport.size.height, alignment: .top)
            Color.clear.frame(height: 1).id("bottom")
          }
          .defaultScrollAnchor(following ? .bottom : nil)
          .scrollDismissesKeyboard(.interactively)
          .simultaneousGesture(
            DragGesture(minimumDistance: 14).onChanged { drag in
              if drag.translation.height > 0 { following = false }
            }
          )
          .onChange(of: following) { _, resume in
            if resume { proxy.scrollTo("bottom", anchor: .bottom) }
          }
        }
      }
    }
  }
}

@available(iOS 18, *)
private struct TranscriptPosition: ViewModifier {
  @Binding var following: Bool
  @State private var position = ScrollPosition(edge: .bottom)

  func body(content: Content) -> some View {
    content
      .scrollPosition($position)
      .defaultScrollAnchor(.bottom, for: .initialOffset)
      .defaultScrollAnchor(following ? .bottom : nil, for: .sizeChanges)
      .defaultScrollAnchor(.top, for: .alignment)
      // On cache hits the older turns can finish layout after the bottom
      // anchor has been applied. Correct only a transition away from the edge.
      .onScrollGeometryChange(for: Bool.self) { geometry in
        geometry.contentSize.height - geometry.visibleRect.maxY > 8
      } action: { _, away in
        if away && following { position.scrollTo(edge: .bottom) }
      }
      .onScrollPhaseChange { old, phase, context in
        if phase == .interacting {
          following = false
        } else if phase == .idle && (old == .interacting || old == .decelerating) {
          let geometry = context.geometry
          following = geometry.contentSize.height - geometry.visibleRect.maxY <= 8
        }
      }
      .onChange(of: following) { _, resume in
        if resume {
          position.scrollTo(edge: .bottom)
        } else if !position.isPositionedByUser {
          // Expanding a group or loading older turns pauses automatic following.
          position = ScrollPosition()
        }
      }
  }
}

struct TurnView: View {
  private static let replyTime: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = .autoupdatingCurrent
    formatter.dateFormat = "MM.dd HH:mm"
    return formatter
  }()

  let job: Job
  let assistantName: String
  let all: Bool
  let onExpand: () -> Void
  let replay: () -> Void
  let replaced: String?
  @State private var detail: Bool?
  var expanded: Bool { detail ?? all }
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Spacer(minLength: 30)
        VStack(alignment: .leading, spacing: 6) {
          SentAttachments(job: job, files: job.attachments)
          PromptText(job: job)
        }.padding(.horizontal, 15).padding(.vertical, 11)
          .background(Color.prompt, in: .rect(cornerRadius: 18))
      }
      HStack(spacing: 8) {
        Mark(size: 24).accessibilityHidden(true)
        let name = Text(assistantName).font(.subheadline.bold()).lineLimit(1)
        let time = Text(Self.replyTime.string(from: Date(timeIntervalSince1970: job.created)))
          .font(.caption).foregroundStyle(.secondary)
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 8) {
            name
            time
          }
          VStack(alignment: .leading, spacing: 2) {
            name
            time
          }
        }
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
        ForEach((job.items ?? []).filter { $0.kind == "question" && $0.status == "answered" }) {
          item in
          if let reply = item.detail {
            Label("回复 · " + reply, systemImage: "arrowshape.turn.up.left")
              .font(.callout).foregroundStyle(Color.iris).textSelection(.enabled)
          }
        }
        if replaced == nil { Prose(job: job, text: summary) }
        if !summary.contains("![") {
          ForEach((job.items ?? []).filter { $0.kind == "image" }) { item in
            Output(job: job, item: item)
          }
        }
      } else {
        ForEach(OutputGroup.split((job.items ?? [])[...])) { group in
          if group.id != replaced {
            GroupedOutput(job: job, group: group, onExpand: onExpand)
          }
        }
        if (job.items ?? []).isEmpty, let summary = job.summary { Prose(job: job, text: summary) }
      }
      if let error = job.error {
        let message = job.retryID == nil ? error : job.retryMessage
        Label(message, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(
          Color.errorText
        )
        .textSelection(.enabled)
      }
    }.onChange(of: all) { _, _ in detail = nil }
  }
}

private struct GroupedOutput: View {
  let job: Job
  let group: OutputGroup
  var onExpand: () -> Void = {}
  @State private var expanded = false

  private var symbol: String {
    switch group.first.groupKind {
    case .files: return "doc.text"
    case .tool: return "wrench.and.screwdriver"
    default: return "terminal"
    }
  }

  var body: some View {
    if let label = group.label(jobStatus: job.status) {
      VStack(alignment: .leading, spacing: 6) {
        Button {
          if !expanded { onExpand() }
          expanded.toggle()
        } label: {
          HStack(spacing: 7) {
            Image(systemName: symbol)
            Text(label)
            Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
              .rotationEffect(.degrees(expanded ? 90 : 0))
          }
          .font(.subheadline).foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(label)
        .accessibilityValue(expanded ? "已展开" : "已折叠")
        if expanded {
          VStack(alignment: .leading, spacing: 6) {
            if group.first.groupKind == .files {
              fileList
            } else {
              ForEach(group.items) { item in
                Output(job: job, item: item)
              }
            }
          }.padding(.leading, 12).overlay(alignment: .leading) {
            Rectangle().fill(.quaternary).frame(width: 1)
          }.padding(.leading, 7)
        }
      }
    } else {
      Output(job: job, item: group.first)
    }
  }

  private var fileList: some View {
    let paths = group.filePaths
    return VStack(alignment: .leading, spacing: 9) {
      if paths.isEmpty {
        Text("暂无文件路径").font(.footnote).foregroundStyle(.secondary)
      }
      ForEach(paths, id: \.self) { path in
        if path != paths.first { Divider() }
        Text(verbatim: path).font(.system(.footnote, design: .monospaced))
          .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(12).background(Color.paper, in: .rect(cornerRadius: 12))
  }
}

struct Output: View {
  let job: Job
  let item: Item
  @State private var open = false
  var body: some View {
    switch item.kind {
    case "message":
      Prose(
        job: job, text: item.text,
        streaming: (job.status == "running" || job.status == "desktop")
          && item.id == job.items?.last?.id)
    case "image":
      if !item.text.isEmpty { Prose(job: job, text: item.text) }
      SentAttachments(job: job, files: item.attachments, compact: false)
    case "activity":
      Label(item.text, systemImage: "terminal").font(.caption).foregroundStyle(.secondary)
    case "question":
      VStack(alignment: .leading, spacing: 8) {
        Prose(job: job, text: item.text)
        if item.status == "answered", let reply = item.detail {
          Label("回复 · " + reply, systemImage: "arrowshape.turn.up.left")
            .font(.callout).foregroundStyle(Color.iris).textSelection(.enabled)
        } else if item.status == "expired" {
          Text("提问已结束").font(.caption).foregroundStyle(.secondary)
        }
      }.frame(maxWidth: .infinity, alignment: .leading)
        .padding(14).background(Color.paper, in: .rect(cornerRadius: 18))
    case "steer":
      SentAttachments(job: job, files: item.attachments)
      Label {
        PromptText(job: job, steer: item)
      } icon: {
        Image(systemName: "arrow.turn.down.right")
      }.font(.callout).foregroundStyle(Color.iris)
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
          systemImage: item.kind == "plan" ? "checklist" : "terminal"
        )
        .font(.footnote).lineLimit(1).foregroundStyle(
          item.kind == "failed" || item.status == "failed" ? Color.errorText : Color.secondary)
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
                PromptText(job: job)
              }.padding(14).background(Color.prompt, in: .rect(cornerRadius: 18))
              ForEach(OutputGroup.split(items.prefix(step))) { group in
                GroupedOutput(job: job, group: group)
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
