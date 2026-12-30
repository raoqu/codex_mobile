import SwiftUI

struct SerialIndicator: View {
  var body: some View {
    Image(systemName: "arrow.right").font(.caption2.weight(.semibold))
      .foregroundStyle(.secondary).accessibilityLabel("串行")
  }
}

// Only an explicit tap on a share template submits the initial draft.
struct NewConversation: View {
  struct Share {
    struct Actions {
      let options: () -> Void
      let shortcuts: [ShareDestination]
      let choose: (ShareDestination, Bool, String, [DraftFile]) -> Void
    }

    let destination: ShareDestination
    let text: String
    let linkDraft: Bool
    let files: [DraftFile]
    let sendImmediately: Bool
    let loading: FileProgress?
    let actions: Actions?
    let cancel: () -> Void
  }

  let project: Project
  let share: Share?
  let openPlan: ((String) -> Void)?
  let didCreate: (String) -> Void
  @EnvironmentObject private var client: Client
  @FocusState private var focused: Bool
  @State private var openedSharePage = false
  @State private var draft = ""
  @State private var files = [DraftFile]()
  @State private var reading: FileProgress?
  @State private var transfer: FileProgress?
  private var importing: Bool { reading != nil || share?.loading != nil }
  @State private var sending = false
  @State private var templates: Bool
  #if !SHARE_EXTENSION
    @State private var staged: ReviewTemplate?

    private var canStartPlan: Bool {
      openPlan != nil && files.isEmpty && !importing && !sending && client.data.reviews != nil
    }

    private var templateScope: TemplateScope? {
      guard let pin = client.pair?.pin else { return nil }
      return TemplateScope(pin: pin, project: project.id, name: project.name)
    }
  #endif
  @State private var sendOnOpen: Bool
  @State private var requestID = UUID().uuidString
  @State private var legacyDraft: String?

  init(
    project: Project, share: Share? = nil, templates: Bool = false,
    openPlan: ((String) -> Void)? = nil,
    didCreate: @escaping (String) -> Void
  ) {
    _templates = State(initialValue: templates)
    self.openPlan = openPlan
    self.project = project
    self.share = share
    self.didCreate = didCreate
    _files = State(initialValue: share?.files ?? [])
    _sendOnOpen = State(
      initialValue: share?.sendImmediately == true && share?.destination.template != nil)
    var text = share?.text ?? ""
    if let prompt = share?.destination.template?.prompt {
      if let last = text.last, !last.isWhitespace { text += "\n" }
      text += prompt
    }
    _draft = State(initialValue: text)
  }

  private var canSend: Bool {
    guard !sending, !importing, project.readOnly != true else { return false }
    if share == nil && (!client.online || client.replaying) { return false }
    return !files.isEmpty || !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  var body: some View {
    if sendOnOpen {
      FileProgress.Bar(step: transfer ?? FileProgress("正在发送"))
        .frame(maxWidth: 360).padding()
        .navigationBarBackButtonHidden()
        .interactiveDismissDisabled()
        .onAppear { send() }
    } else {
      editor
    }
  }

  private var showSuggestions: Bool {
    share == nil && draft.isEmpty && project.readOnly != true
  }

  private var introduction: some View {
    VStack(spacing: 10) {
      Image(systemName: "text.bubble").font(.largeTitle).foregroundStyle(.secondary)
      Text(project.name).font(.title3.bold()).lineLimit(2)
      if let host = client.pair?.label {
        Text("\(host) · \(project.displayGroup)").font(.subheadline).foregroundStyle(.secondary)
      }
      #if !SHARE_EXTENSION
        if showSuggestions, let templateScope {
          TaskSuggestions(
            library: .init(scope: templateScope), reviews: .init(scope: templateScope),
            insert: insert, canStartPlan: canStartPlan
          ) { template in
            focused = false
            staged = template
          }
        }
      #endif
    }.multilineTextAlignment(.center).padding()
  }

  @ViewBuilder private var header: some View {
    #if SHARE_EXTENSION
      if let share, let actions = share.actions, !actions.shortcuts.isEmpty {
        // Once the draft changes, even a tap must allow review on the chosen host.
        let edited = draft != share.text || files.map(\.id) != share.files.map(\.id)
        ShareShortcuts(destination: share.destination, shortcuts: actions.shortcuts, edited: edited)
        {
          target, sendImmediately in
          guard !importing, !sending else { return }
          focused = false
          openedSharePage = true
          actions.choose(target, sendImmediately, draft, files)
        }.disabled(importing || sending)
      } else {
        standardHeader
      }
    #else
      standardHeader
    #endif
  }

  private var standardHeader: some View {
    ViewThatFits(in: .vertical) {
      introduction
      if showSuggestions {
        ScrollView { introduction.frame(maxWidth: .infinity) }
          .scrollDismissesKeyboard(.never)
      } else {
        Text(project.name).font(.headline).lineLimit(1)
      }
    }
  }

  private var editor: some View {
    VStack(spacing: 0) {
      header.frame(maxWidth: .infinity, maxHeight: .infinity)
      VStack(spacing: 8) {
        if share == nil && !client.online {
          Label("主机连接中，恢复后同步进度", systemImage: "wifi.exclamationmark")
            .font(.footnote).foregroundStyle(Color.warningText)
        }
        if let issue = client.data.syncIssue, share == nil {
          Text(issue).font(.caption).foregroundStyle(Color.warningText)
        }
        if project.readOnly == true
          || (share == nil && project.desktop == true && client.data.syncIssue != nil)
        {
          Label("当前项目仅供查看", systemImage: "eye").font(.footnote).foregroundStyle(.secondary)
        } else {
          if let share, !share.files.isEmpty, files.isEmpty {
            Button("恢复分享的附件", systemImage: "arrow.uturn.backward") { files = share.files }
              .disabled(importing)
          }
          if share != nil, let error = client.alert {
            Label(error, systemImage: "exclamationmark.circle")
              .font(.footnote).foregroundStyle(Color.errorText)
          }
          MessageComposer(
            draft: $draft, files: $files, reading: $reading, transfer: share?.loading ?? transfer,
            requestID: $requestID,
            focused: $focused, sending: sending, canSend: canSend, newChat: true,
            sharing: share != nil, linkDraft: share?.linkDraft == true
          ) { _ in send() }
        }
      }.padding(.horizontal, 14).padding(.vertical, 8).background(.bar)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.canvas)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      #if !SHARE_EXTENSION
        if share == nil && project.readOnly != true {
          ToolbarItem(placement: .topBarTrailing) {
            Button("任务模板", systemImage: "doc.on.doc") {
              focused = false
              templates = true
            }.disabled(sending)
          }
        }
      #endif
      if let share {
        if let options = share.actions?.options {
          ToolbarItem(placement: .topBarLeading) {
            Button("分享选项", systemImage: "ellipsis.circle") {
              focused = false
              openedSharePage = true
              options()
            }.disabled(sending || importing)
          }
        }
        ToolbarItem(placement: .topBarTrailing) {
          Button("取消", action: share.cancel).disabled(sending)
        }
      }
      ToolbarItem(placement: .principal) {
        if share != nil {
          ShareMark()
        } else {
          HStack(spacing: 5) {
            Text("新会话").font(.headline)
            if project.mode == "serial" { SerialIndicator() }
          }
        }
      }
    }
    .navigationBarBackButtonHidden(sending)
    .interactiveDismissDisabled(sending)
    // Refocusing during a navigation pop can leave the keyboard covering
    // the attachment strip inside the extension's remote hosting view.
    .onAppear { focused = !templates && !openedSharePage }
    .onChange(of: share?.loading != nil) { wasLoading, loading in
      if wasLoading, !loading, let share { files = share.files }
    }
    #if !SHARE_EXTENSION
      .sheet(item: $staged, onDismiss: { focused = true }) { template in
        if let openPlan {
          NavigationStack {
            PlanStart(project: project.id, initial: template) { id in
              staged = nil
              openPlan(id)
            }.toolbar {
              ToolbarItem(placement: .cancellationAction) { Button("取消") { staged = nil } }
            }
          }
        }
      }
      .sheet(isPresented: $templates) {
        if let templateScope {
          TaskTemplateList(
            scope: templateScope, choose: insert,
            openPlan: draft.isEmpty && canStartPlan ? openPlan : nil
          ).onDisappear { focused = true }
        }
      }
    #endif
  }

  #if !SHARE_EXTENSION
    private func insert(_ template: TaskTemplate) {
      draft += (draft.isEmpty ? "" : "\n\n") + template.prompt
      requestID = UUID().uuidString
      focused = true
    }
  #endif

  private func send() {
    guard canSend else { return }
    let text = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "请查看附件。" : draft
    let key = requestID
    sending = true
    if share != nil { client.alert = nil }
    Task {
      defer { transfer = nil }
      do {
        if let share {
          let id = try await client.sendShare(
            to: share.destination, prompt: text, id: key, files: files, progress: { transfer = $0 })
          didCreate(id)
          return
        }
        if legacyDraft == nil {
          let result = try await client.create(
            project: project.id, prompt: text, id: key, files: files, progress: { transfer = $0 })
          if result.queued {
            didCreate(result.chat)
            return
          }
          legacyDraft = result.chat
        }
        if let legacyDraft {
          try await client.perform(
            "enqueue", chat: legacyDraft, text: text, id: key, files: files,
            progress: { transfer = $0 })
          didCreate(legacyDraft)
        }
      } catch is CancellationError {
        sending = false
        sendOnOpen = false
      } catch {
        sending = false
        sendOnOpen = false
        client.alert = error.localizedDescription
      }
    }
  }
}

struct MessageComposer: View {
  @Binding var draft: String
  @Binding var files: [DraftFile]
  @Binding var reading: FileProgress?
  let transfer: FileProgress?
  @Binding var requestID: String
  let focused: FocusState<Bool>.Binding
  let sending: Bool
  let canSend: Bool
  var newChat = false
  var sharing = false
  var linkDraft = false
  var onDesktop = false
  var running: Job?
  var queued = false
  let send: (String?) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      if let step = reading ?? transfer {
        FileProgress.Bar(step: step).padding(.horizontal, 8).padding(.top, 3)
      }
      if !files.isEmpty {
        DraftAttachments(files: $files, sending: sending).disabled(
          sending || reading != nil || transfer != nil)
      }
      HStack(alignment: .bottom, spacing: 6) {
        AttachmentPicker(files: $files, reading: $reading).disabled(sending || transfer != nil)
          .onChange(of: files.map(\.id)) { _, _ in requestID = UUID().uuidString }
        Group {
          if linkDraft {
            LinkDraftEditor(text: $draft)
              .overlay(alignment: .leading) {
                if draft.isEmpty {
                  Text("发送任务…").foregroundStyle(.tertiary).allowsHitTesting(false)
                }
              }
          } else {
            TextField(
              onDesktop ? "加入队列…" : running == nil ? "发送任务…" : "排队或引导当前任务…", text: $draft,
              axis: .vertical
            ).lineLimit(1...6)
          }
        }.accessibilityIdentifier(sharing ? "share-composer" : "composer").focused(focused)
          .disabled(newChat && sending)
          .padding(.vertical, 9)
          .onChange(of: draft) { _, _ in requestID = UUID().uuidString }
        if let r = running, !r.compact {
          Button("引导") { send(r.id) }.font(.subheadline.bold()).frame(minHeight: 38)
            .disabled(!canSend || r.turn == nil)
        }
        Button {
          send(nil)
        } label: {
          Group {
            if sending {
              ProgressView().tint(Color.onIris)
            } else if !onDesktop && running == nil && !queued {
              Image(systemName: "arrow.up").font(.headline)
            } else {
              Text("排队").font(.subheadline.bold())
            }
          }.foregroundStyle(canSend ? Color.onIris : Color.secondary).frame(
            minWidth: 38, minHeight: 38
          ).padding(
            .horizontal, !onDesktop && running == nil && !queued ? 0 : 8
          )
          .background(canSend ? Color.iris : Color.secondary.opacity(0.16), in: Capsule())
        }.disabled(!canSend).accessibilityLabel(newChat ? "发送" : "发送到任务队列")
          .accessibilityIdentifier(sharing ? "share-send" : "发送到任务队列")
      }
    }.padding(7).background(
      Color.paper, in: .rect(cornerRadius: 23)
    )
    .overlay { RoundedRectangle(cornerRadius: 23).stroke(Color.secondary.opacity(0.16)) }
  }
}

// Keep the editable string as the message. Link attributes are local to the
// text view, so neither the separating space nor instructions carry formatting.
private struct LinkDraftEditor: UIViewRepresentable {
  @Binding var text: String

  func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

  func makeUIView(context: Context) -> UITextView {
    let view = UITextView()
    view.backgroundColor = .clear
    view.font = .preferredFont(forTextStyle: .body)
    view.adjustsFontForContentSizeCategory = true
    view.textContainerInset = .zero
    view.textContainer.lineFragmentPadding = 0
    view.linkTextAttributes = [
      .foregroundColor: UIColor.link, .underlineStyle: NSUnderlineStyle.single.rawValue,
    ]
    view.text = text
    context.coordinator.styleLinks(view)
    view.selectedRange = NSRange(location: text.utf16.count, length: 0)
    view.delegate = context.coordinator
    return view
  }

  func updateUIView(_ view: UITextView, context: Context) {
    // Changing isEditable here can synchronously resign focus during SwiftUI layout.
    context.coordinator.canEdit = context.environment.isEnabled
  }

  func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
    guard let width = proposal.width, let font = uiView.font else { return nil }
    let height = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
    return CGSize(width: width, height: ceil(min(height, font.lineHeight * 6)))
  }

  final class Coordinator: NSObject, UITextViewDelegate {
    let text: Binding<String>
    var canEdit = true
    init(text: Binding<String>) { self.text = text }

    func textView(
      _ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String
    ) -> Bool { canEdit }

    func textViewDidChange(_ view: UITextView) {
      if view.markedTextRange == nil { styleLinks(view) }
      text.wrappedValue = view.text
    }

    func styleLinks(_ view: UITextView) {
      let storage = view.textStorage
      let value = storage.string
      storage.beginEditing()
      storage.removeAttribute(.link, range: NSRange(location: 0, length: storage.length))
      for word in value.split(whereSeparator: \.isWhitespace) {
        if let url = URL.webLink(String(word)) {
          storage.addAttribute(
            .link, value: url, range: NSRange(word.startIndex..<word.endIndex, in: value))
        }
      }
      storage.endEditing()
    }
  }
}
