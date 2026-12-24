import SwiftUI

struct SerialIndicator: View {
  var body: some View {
    Image(systemName: "arrow.right").font(.caption2.weight(.semibold))
      .foregroundStyle(.secondary).accessibilityLabel("串行")
  }
}

// Both entry points mount this draft. Opening it never creates a host chat.
struct NewConversation: View {
  struct Share {
    let destination: ShareDestination
    let load: () async throws -> [DraftFile]
    let cancel: () -> Void
  }

  let project: Project
  var share: Share? = nil
  let didCreate: (String) -> Void
  @EnvironmentObject private var client: Client
  @FocusState private var focused: Bool
  @State private var draft = ""
  @State private var files = [DraftFile]()
  @State private var original: [DraftFile]?
  @State private var loadError: String?
  @State private var importing = false
  @State private var sending = false
  @State private var requestID = UUID().uuidString
  @State private var legacyDraft: String?

  private var loading: Bool { share != nil && original == nil && loadError == nil }
  private var canSend: Bool {
    guard !sending, !importing, !loading, project.readOnly != true else { return false }
    if share == nil && (!client.online || client.replaying) { return false }
    return !files.isEmpty || !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  var body: some View {
    VStack(spacing: 0) {
      if let loadError {
        ContentUnavailableView(
          "无法读取附件", systemImage: "doc.badge.ellipsis", description: Text(loadError))
      } else {
        ViewThatFits(in: .vertical) {
          VStack(spacing: 10) {
            Image(systemName: "text.bubble").font(.largeTitle).foregroundStyle(.secondary)
            Text(project.name).font(.title3.bold()).lineLimit(2)
            if let host = client.pair?.label {
              Text("\(host) · \(project.group)").font(.subheadline).foregroundStyle(.secondary)
            }
          }.multilineTextAlignment(.center).padding()
          Text(project.name).font(.headline).lineLimit(1)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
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
            if loading {
              ProgressView("正在读取分享内容…").controlSize(.small)
            } else if let original, files.isEmpty {
              Button("恢复分享的附件", systemImage: "arrow.uturn.backward") { files = original }
                .disabled(importing)
            }
            if share != nil, let error = client.alert {
              Label(error, systemImage: "exclamationmark.circle")
                .font(.footnote).foregroundStyle(Color.errorText)
            }
            MessageComposer(
              draft: $draft, files: $files, importing: $importing, requestID: $requestID,
              focused: $focused, sending: sending, canSend: canSend, newChat: true,
              sharing: share != nil, loading: loading
            ) { _ in send() }
          }
        }.padding(.horizontal, 14).padding(.vertical, 8).background(.bar)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.canvas)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      if let share {
        ToolbarItem(placement: .cancellationAction) {
          Button("取消", action: share.cancel).disabled(sending)
        }
      }
      ToolbarItem(placement: .principal) {
        HStack(spacing: 5) {
          Text("新会话").font(.headline)
          if project.mode == "serial" { SerialIndicator() }
        }
      }
    }
    .interactiveDismissDisabled(sending)
    .onAppear { focused = true }
    .task {
      guard let share, loading else { return }
      do {
        let received = try await share.load()
        try Task.checkCancellation()
        original = received
        files = received
      } catch is CancellationError {
      } catch {
        focused = false
        loadError = error.localizedDescription
      }
    }
  }

  private func send() {
    guard canSend else { return }
    let text = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "请查看附件。" : draft
    let key = requestID
    sending = true
    if share != nil { client.alert = nil }
    Task {
      do {
        if let share {
          let id = try await client.sendShare(
            to: share.destination, prompt: text, id: key, files: files)
          didCreate(id)
          return
        }
        if legacyDraft == nil {
          let result = try await client.create(
            project: project.id, prompt: text, id: key, files: files)
          if result.queued {
            didCreate(result.chat)
            return
          }
          legacyDraft = result.chat
        }
        if let legacyDraft {
          try await client.perform(
            "enqueue", chat: legacyDraft, text: text, id: key, files: files)
          didCreate(legacyDraft)
        }
      } catch is CancellationError {
        sending = false
      } catch {
        sending = false
        client.alert = error.localizedDescription
      }
    }
  }
}

struct MessageComposer: View {
  @Binding var draft: String
  @Binding var files: [DraftFile]
  @Binding var importing: Bool
  @Binding var requestID: String
  let focused: FocusState<Bool>.Binding
  let sending: Bool
  let canSend: Bool
  var newChat = false
  var sharing = false
  var loading = false
  var onDesktop = false
  var running: Job?
  var queued = false
  let send: (String?) -> Void

  var body: some View {
    if !files.isEmpty {
      DraftAttachments(files: $files).disabled(sending || importing)
    }
    HStack(alignment: .bottom, spacing: 6) {
      AttachmentPicker(files: $files, loading: $importing).disabled(sending || loading)
        .onChange(of: files.map(\.id)) { _, _ in requestID = UUID().uuidString }
      TextField(
        onDesktop ? "加入队列…" : running == nil ? "发送任务…" : "排队或引导当前任务…", text: $draft,
        axis: .vertical
      ).lineLimit(
        1...6
      ).accessibilityIdentifier(sharing ? "share-composer" : "composer").focused(focused).disabled(
        newChat && sending
      )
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
    }.padding(7).background(
      Color.paper, in: .rect(cornerRadius: 23)
    )
    .overlay { RoundedRectangle(cornerRadius: 23).stroke(Color.secondary.opacity(0.16)) }
  }
}
