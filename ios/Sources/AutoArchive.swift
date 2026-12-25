import SwiftUI

struct ArchiveSettings: View {
  @EnvironmentObject private var client: Client
  @Environment(\.dismiss) private var dismiss
  @State private var enabled: Bool
  @State private var quantity: String
  @State private var confirming = false
  @State private var saving = false
  @State private var error: String?

  init(rule: ArchiveStatus) {
    _enabled = State(initialValue: rule.enabled)
    _quantity = State(initialValue: String(rule.keep))
  }

  private var keep: Int? {
    guard let n = Int(quantity), (1...9999).contains(n) else { return nil }
    return n
  }

  var body: some View {
    NavigationStack {
      Group {
        if let rule = client.data.autoArchive {
          editor(rule)
        } else {
          ContentUnavailableView("正在连接主机", systemImage: "desktopcomputer")
        }
      }
      .navigationTitle("自动归档").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("取消") { dismiss() }.disabled(saving)
        }
      }
    }
    .interactiveDismissDisabled(saving)
    .presentationDragIndicator(.visible)
    .alert(
      "无法保存自动归档设置", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })
    ) {
      Button("好") { error = nil }
    } message: {
      Text(error ?? "")
    }
  }

  private func editor(_ rule: ArchiveStatus) -> some View {
    let preview = rule.preview(keeping: keep ?? rule.keep)
    let available = client.data.syncIssue == nil
    return Form {
      Section {
        Toggle("自动归档旧会话", isOn: $enabled)
        HStack {
          Text("每个项目保留").layoutPriority(1)
          TextField("1–9999", text: $quantity)
            .multilineTextAlignment(.trailing).keyboardType(.numberPad)
            .monospacedDigit().accessibilityLabel("每个项目保留的会话数量")
            .accessibilityIdentifier("archive-keep")
          Text("个").foregroundStyle(.secondary)
          Stepper(
            "调整保留数量",
            value: Binding(get: { keep ?? rule.keep }, set: { quantity = String($0) }),
            in: 1...9999
          ).labelsHidden()
        }.disabled(!enabled)
      } header: {
        Text("当前主机的所有项目")
      } footer: {
        if !client.online {
          Text("正在连接主机，连接后可保存。")
        } else if !available {
          Text("桌面索引暂不可用，自动归档已暂停。")
        } else if enabled && keep == nil {
          Text("请输入 1 至 9999 的整数。").foregroundStyle(Color.warningText)
        } else if enabled && preview.chats > 0 {
          Text("预计归档 \(preview.projects) 个项目中的 \(preview.chats) 个会话。")
        } else if enabled {
          Text("当前没有超出保留数量的会话。")
        } else {
          Text("关闭后，已归档的会话会保留在归档中。")
        }
      }
      Section {
        Text("此规则也适用于以后新增的项目。每个项目分别保留最近活动的会话，超出数量后从最旧的开始归档。")
        Text("置顶、只读、执行中、排队中的会话和草稿不占名额。桌面项目的归档会同步到 Codex App，可在桌面端恢复。")
        if rule.retry == true {
          Text("部分会话暂时无法归档，主机会自动重试。").foregroundStyle(Color.warningText)
        }
      }.font(.footnote).foregroundStyle(.secondary)
    }
    .disabled(saving)
    .toolbar {
      ToolbarItem(placement: .confirmationAction) {
        Button("保存") {
          if enabled && preview.chats > 0 { confirming = true } else { save(rule) }
        }
        .disabled(
          saving || !client.online || (enabled && (!available || keep == nil))
            || (enabled == rule.enabled && (!enabled || keep == rule.keep)))
      }
    }
    .alert("为所有项目启用此规则？", isPresented: $confirming) {
      Button("取消", role: .cancel) {}
      Button("保存并归档") { save(rule) }
    } message: {
      Text("每个项目保留最近 \(keep ?? rule.keep) 个会话，预计归档 \(preview.projects) 个项目中的 \(preview.chats) 个会话。")
    }
  }

  private func save(_ rule: ArchiveStatus) {
    guard let count = enabled ? keep : rule.keep, !saving else { return }
    saving = true
    let pin = client.pair?.pin
    Task {
      defer { saving = false }
      guard client.pair?.pin == pin else { return }
      do {
        try await client.setAutoArchive(enabled: enabled, keep: count)
        dismiss()
      } catch {
        self.error = error.localizedDescription
      }
    }
  }
}
