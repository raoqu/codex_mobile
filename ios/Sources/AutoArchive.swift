import SwiftUI

struct ArchiveProjects: View {
  @EnvironmentObject private var client: Client
  @Environment(\.dismiss) private var dismiss
  @State private var filter = ""
  let order: GroupOrder

  var body: some View {
    let projects = client.data.projects.filter { $0.autoArchive != nil }
    NavigationStack {
      Group {
        if projects.isEmpty {
          ContentUnavailableView(
            "暂无可设置的项目", systemImage: "archivebox",
            description: Text(client.online ? "请确认 Mac 主机已升级并添加了项目。" : "请连接 Mac 主机。"))
        } else if projects.count > 10 {
          rows(projects, query: filter.trimmingCharacters(in: .whitespacesAndNewlines))
            .searchable(
              text: $filter, placement: .navigationBarDrawer(displayMode: .always),
              prompt: "搜索项目或分组")
        } else {
          rows(projects, query: "")
        }
      }
      .navigationTitle("自动归档").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
      }
    }
    .presentationDragIndicator(.visible)
  }

  private func rows(_ projects: [Project], query: String) -> some View {
    let matches = projects.filter {
      query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)
        || $0.group.localizedCaseInsensitiveContains(query)
    }
    let groups = Dictionary(grouping: matches, by: \.group)
    return List {
      if matches.isEmpty {
        Text("未找到匹配的项目").foregroundStyle(.secondary)
      }
      ForEach(order.visible, id: \.self) { group in
        if let members = groups[group] {
          Section(group) {
            ForEach(members) { project in
              if let rule = project.autoArchive {
                let value = rule.enabled ? "保留 \(rule.keep) 个" : "未开启"
                NavigationLink {
                  ArchiveEditor(project: project, rule: rule)
                } label: {
                  LabeledContent {
                    if rule.retry == true {
                      Image(systemName: "exclamationmark.circle").foregroundStyle(Color.warningText)
                    }
                    Text(project.readOnly == true && !rule.enabled ? "只读" : value)
                  } label: {
                    Text(project.name)
                  }
                }
                .accessibilityIdentifier("archive-" + project.id)
                .accessibilityLabel(project.name).accessibilityValue(value)
                .disabled(project.readOnly == true && !rule.enabled)
              }
            }
          }
        }
      }
    }
  }
}

private struct ArchiveEditor: View {
  @EnvironmentObject private var client: Client
  @Environment(\.dismiss) private var dismiss
  @State private var enabled: Bool
  @State private var quantity: String
  @State private var confirming = false
  @State private var saving = false
  @State private var error: String?
  let project: Project

  init(project: Project, rule: ArchiveStatus) {
    self.project = project
    _enabled = State(initialValue: rule.enabled)
    _quantity = State(initialValue: String(rule.keep))
  }

  private var keep: Int? {
    guard let n = Int(quantity), (1...9999).contains(n) else { return nil }
    return n
  }

  var body: some View {
    let current = client.data.projects.first { $0.id == project.id }
    let rule = current?.autoArchive
    let count = rule?.count ?? 0
    let excess = enabled ? max(0, count - (keep ?? count)) : 0
    let available = current?.readOnly != true && client.data.syncIssue == nil
    Form {
      if let rule {
        Section {
          Toggle("自动归档旧会话", isOn: $enabled)
          HStack {
            Text("保留数量")
            Spacer()
            TextField("1–9999", text: $quantity)
              .multilineTextAlignment(.trailing).keyboardType(.numberPad)
              .monospacedDigit().accessibilityLabel("保留数量")
              .accessibilityIdentifier("archive-keep")
            Text("个").foregroundStyle(.secondary)
            Stepper(
              "调整保留数量",
              value: Binding(get: { keep ?? rule.keep }, set: { quantity = String($0) }),
              in: 1...9999
            ).labelsHidden()
          }.disabled(!enabled)
        } footer: {
          if !client.online {
            Text("正在连接主机，连接后可保存。")
          } else if !available {
            Text("项目暂不可用，自动归档已暂停。")
          } else if enabled && keep == nil {
            Text("请输入 1 至 9999 的整数。").foregroundStyle(Color.warningText)
          } else if enabled {
            Text("当前有 \(rule.count) 个符合条件的会话，预计归档 \(excess) 个。")
          } else {
            Text("关闭后，已归档的会话会保留在归档中。")
          }
        }
        Section {
          Text("按最近活动时间保留会话。置顶、只读、执行中、排队中的会话和草稿不计入保留数量。")
          Text("Mac 主机在线时会自动归档超出的旧会话。桌面项目的归档会同步到 Codex App，可在桌面端恢复。")
          if rule.retry == true {
            Text("部分会话暂时无法归档，主机会自动重试。").foregroundStyle(Color.warningText)
          }
        }.font(.footnote).foregroundStyle(.secondary)
      } else {
        Text("项目已移出列表。")
      }
    }
    .disabled(saving)
    .interactiveDismissDisabled(saving)
    .navigationTitle(current?.name ?? project.name).navigationBarTitleDisplayMode(.inline)
    .toolbar {
      if let rule {
        ToolbarItem(placement: .confirmationAction) {
          Button("保存") {
            if excess > 0 { confirming = true } else { save(rule) }
          }
          .disabled(
            saving || !client.online || (enabled && (!available || keep == nil))
              || (enabled == rule.enabled && (!enabled || keep == rule.keep)))
        }
      }
    }
    .alert("归档旧会话？", isPresented: $confirming, presenting: rule) { rule in
      Button("取消", role: .cancel) {}
      Button("保存并归档") { save(rule) }
    } message: { rule in
      Text("「\(current?.name ?? project.name)」将保留最近 \(keep ?? rule.keep) 个会话，预计归档 \(excess) 个。")
    }
    .alert(
      "无法保存自动归档设置", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })
    ) {
      Button("好") { error = nil }
    } message: {
      Text(error ?? "")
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
        try await client.setAutoArchive(project: project.id, enabled: enabled, keep: count)
        dismiss()
      } catch {
        self.error = error.localizedDescription
      }
    }
  }
}
