import SwiftUI

private let automaticTitle = "自动选择最近项目"

struct WorkspaceSettings: View {
  @EnvironmentObject private var client: Client
  @AppStorage(Appearance.storageKey) private var appearance = Appearance.system
  @AppStorage(Appearance.assistantNameKey) private var assistantName = Mark.displayName
  @ObservedObject private var alerts = CompletionAlerts.shared
  @State private var notifications = false
  @ObservedObject private var reception = BackgroundReception.shared
  @State private var background = false
  @State private var editingName = false
  @State private var nameDraft = ""
  @State private var choosing = false
  @State private var managingTemplates = false
  @State private var tasks = false
  @State private var stages = false
  @State private var managingArchives = false
  let order: GroupOrder
  let showHosts: () -> Void

  private var current: Project? {
    client.data.projects.first { $0.id == client.shareProjectID }
  }

  private var selection: String {
    guard let preference = client.sharePreference else { return automaticTitle }
    if preference.isEmpty { return "已关闭" }
    return current?.name ?? "项目不可用"
  }

  private var archiveSummary: String {
    guard let rule = client.data.autoArchive else {
      return client.online ? "请升级主机" : "未连接"
    }
    return rule.enabled ? "每个项目保留 \(rule.keep) 个" : "未开启"
  }

  var body: some View {
    List {
      Section {
        row("主机", icon: "desktopcomputer", value: client.pair?.label ?? "", action: showHosts)
        row("任务完成通知", icon: "bell", value: alerts.summary) { notifications = true }
        row(
          "后台接收与缓存", icon: "arrow.triangle.2.circlepath",
          value: reception.enabled ? reception.systemStatus : "未开启"
        ) { background = true }
        row("任务模板", icon: "doc.on.doc", value: "全局") { tasks = true }
        row("多阶段配置", icon: "list.bullet.clipboard", value: "按项目") { stages = true }
        row("自动归档", icon: "archivebox", value: archiveSummary) {
          managingArchives = true
        }.disabled(client.data.autoArchive == nil)
        row("助手显示名称", icon: "person.text.rectangle", value: assistantName) {
          nameDraft = assistantName == Mark.displayName ? "" : assistantName
          editingName = true
        }.lineLimit(1)
      }.listRowBackground(Color.paper)
      Section {
        row("默认项目", icon: "folder", value: selection) { choosing = true }
        row("快捷功能", icon: "text.quote", value: "\(client.shareTemplates.count) 个") {
          managingTemplates = true
        }
      } header: {
        Text("接收分享").font(.headline).foregroundStyle(.primary)
          .textCase(nil).listRowInsets(EdgeInsets())
      } footer: {
        if client.sharePreference == "" {
          Text("当前主机已关闭分享。选择默认项目即可重新开启。")
        } else if let current {
          Text("当前主机默认使用「\(current.name)」。分享时可选择「创建会话」或快捷功能。")
        } else {
          Text("请连接主机并选择可写项目。")
        }
      }.listRowBackground(Color.paper)
      Section {
        AppearancePicker(appearance: $appearance)
          .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
      }
    }
    .listStyle(.insetGrouped).listSectionSpacing(20)
    .contentMargins(.top, 8, for: .scrollContent)
    .safeAreaInset(edge: .top, spacing: 0) {
      WeeklyQuotaHeader(quota: client.data.weeklyQuota, online: client.online)
        .id(client.pair?.pin)
        .frame(maxWidth: 224)
        .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 8)
        .frame(maxWidth: .infinity).background(Color.canvas)
    }
    .scrollContentBackground(.hidden).frame(maxWidth: 720)
    .refreshable { await client.refresh() }
    .alert("助手显示名称", isPresented: $editingName) {
      TextField(Mark.displayName, text: $nameDraft)
        .textInputAutocapitalization(.never).autocorrectionDisabled()
      Button("取消", role: .cancel) {}
      Button("保存") {
        let name = nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        assistantName = name.isEmpty ? Mark.displayName : name
      }
    } message: {
      Text("用于本机所有会话的新旧回复。留空保存可恢复「\(Mark.displayName)」。")
    }
    .sheet(isPresented: $background) {
      BackgroundReceptionSettings().preferredColorScheme(appearance.scheme)
    }
    .sheet(isPresented: $notifications) {
      CompletionAlertSettings().preferredColorScheme(appearance.scheme)
    }
    .sheet(isPresented: $choosing) {
      ShareProjectPicker(order: order).preferredColorScheme(appearance.scheme)
    }
    .sheet(isPresented: $stages) {
      NavigationStack {
        ReviewTemplates(scope: nil)
          .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("完成") { stages = false } }
          }
      }.preferredColorScheme(appearance.scheme)
    }
    .sheet(isPresented: $tasks) {
      NavigationStack {
        TaskTemplateSettings(scope: nil)
          .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("完成") { tasks = false } }
          }
      }.preferredColorScheme(appearance.scheme)
    }
    .sheet(isPresented: $managingTemplates) {
      ShareTemplateSettings().preferredColorScheme(appearance.scheme)
    }
    .sheet(isPresented: $managingArchives) {
      if let rule = client.data.autoArchive {
        ArchiveSettings(rule: rule).preferredColorScheme(appearance.scheme)
      }
    }
  }

  private func row(_ title: String, icon: String, value: String, action: @escaping () -> Void)
    -> some View
  {
    Button(action: action) {
      HStack(spacing: 10) {
        Image(systemName: icon).foregroundStyle(Color.iris).frame(width: 24)
        Text(title).layoutPriority(1)
        Spacer(minLength: 0)
        Text(value).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
      }.frame(minHeight: 36).contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityLabel(title).accessibilityValue(value)
  }
}

private struct WeeklyQuotaHeader: View {
  let quota: WeeklyQuota?
  let online: Bool
  @State private var expanded = false

  var body: some View {
    TimelineView(.everyMinute) { timeline in
      let now = timeline.date
      if let quota, (0...100).contains(quota.remainingPercent), quota.timeFraction(at: now) > 0 {
        let stale = now.timeIntervalSince1970 - quota.updatedAt >= 3600
        let status = !online ? "离线缓存" : (stale ? "缓存已过期" : "")
        let countdown = quota.countdown(at: now) + "后重置"
        VStack(spacing: 10) {
          Button {
            withAnimation(.snappy) { expanded.toggle() }
          } label: {
            VStack(spacing: 5) {
              bars(quota, now: now)
              HStack(spacing: 4) {
                Text(countdown)
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                  .font(.caption2.weight(.semibold))
              }.font(.caption).foregroundStyle(.secondary)
              if !status.isEmpty {
                Text(status).font(.caption).foregroundStyle(Color.warningText)
              }
            }.frame(minHeight: 44).contentShape(Rectangle())
          }
          .buttonStyle(.plain).accessibilityLabel("周剩余额度")
          .accessibilityValue(
            "\(quota.remainingPercent)%，\(countdown)" + (status.isEmpty ? "" : "，" + status)
          )
          .accessibilityHint(expanded ? "收起详情" : "查看重置和更新时间")
          .accessibilityIdentifier("weekly-quota")
          if expanded {
            VStack(spacing: 6) {
              LabeledContent("重置时间", value: timestamp(quota.resetsAt))
              LabeledContent("上次更新", value: timestamp(quota.updatedAt))
            }.font(.footnote).monospacedDigit()
          }
        }
      } else {
        Text(online ? "周额度暂不可用" : "未连接")
          .font(.caption).foregroundStyle(.secondary).frame(minHeight: 44)
      }
    }
  }

  private func bars(_ quota: WeeklyQuota, now: Date) -> some View {
    VStack(spacing: 3) {
      Text("\(quota.remainingPercent)%").font(.footnote.bold()).monospacedDigit()
        .foregroundStyle(.black).padding(.vertical, 2).frame(maxWidth: .infinity)
        .background {
          bar(Double(quota.remainingPercent) / 100, color: .green, track: .quotaTrack)
        }
      bar(quota.timeFraction(at: now), color: .quotaTime, track: .secondary.opacity(0.22))
        .frame(height: 5)
    }
  }

  private func bar(_ fraction: Double, color: Color, track: Color) -> some View {
    GeometryReader { bounds in
      color.frame(width: bounds.size.width * fraction)
    }.background(track).clipShape(.rect(cornerRadius: 4))
  }

  private func timestamp(_ seconds: TimeInterval) -> String {
    Date(timeIntervalSince1970: seconds).formatted(
      .dateTime.month().day().hour().minute().locale(Locale(identifier: "zh_CN@hours=h23")))
  }
}

private struct ShareProjectPicker: View {
  @EnvironmentObject private var client: Client
  @Environment(\.dismiss) private var dismiss
  @State private var error: String?
  let order: GroupOrder

  var body: some View {
    let projects = client.data.projects.filter { $0.readOnly != true }
    NavigationStack {
      ShareProjectList(
        order: order, count: projects.count, selected: client.sharePreference,
        online: client.online, syncIssue: client.data.syncIssue, choose: { choose($0) }
      ) {
        Section {
          shareProjectOption(
            automaticTitle, icon: "clock.arrow.circlepath", selected: client.sharePreference == nil
          ) {
            choose(nil, automatic: true)
          }.accessibilityIdentifier("share-automatic").disabled(!client.online)
          shareProjectOption("关闭分享", icon: "nosign", selected: client.sharePreference == "") {
            choose(nil)
          }
        }
      }
      .navigationTitle("默认项目").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
      }
      .alert(
        "无法修改默认项目", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })
      ) {
        Button("好") { error = nil }
      } message: {
        Text(error ?? "")
      }
    }
    .presentationDetents(projects.count > 4 ? [.large] : [.medium, .large])
    .presentationDragIndicator(.visible)
  }

  private func choose(_ project: Project?, automatic: Bool = false) {
    do {
      try client.chooseShareProject(project, automatic: automatic)
      dismiss()
    } catch {
      self.error = error.localizedDescription
    }
  }
}

struct ShareProjectList<Options: View>: View {
  let order: GroupOrder
  let count: Int
  let selected: String?
  let online: Bool
  let syncIssue: String?
  let choose: (Project) -> Void
  @ViewBuilder let options: Options
  @State private var filter = ""

  var body: some View {
    if count > 10 {
      choices(query: filter.trimmingCharacters(in: .whitespacesAndNewlines))
        .searchable(
          text: $filter, placement: .navigationBarDrawer(displayMode: .always),
          prompt: "搜索项目或分组")
    } else {
      choices(query: "")
    }
  }

  private func choices(query: String) -> some View {
    var groups = [String: [Project]]()
    for name in order.visible {
      let matchesGroup = query.isEmpty || name.localizedCaseInsensitiveContains(query)
      let matches = order.members[name, default: []].filter {
        $0.readOnly != true && (matchesGroup || $0.name.localizedCaseInsensitiveContains(query))
      }
      if !matches.isEmpty { groups[name] = matches }
    }
    return List {
      if query.isEmpty { options }
      if groups.isEmpty {
        Text(query.isEmpty ? "暂无可用项目" : "未找到匹配的项目").foregroundStyle(.secondary)
      }
      ForEach(order.visible, id: \.self) { group in
        if let members = groups[group] {
          Section(group) {
            ForEach(members) { project in
              shareProjectOption(project.name, icon: "folder", selected: project.id == selected) {
                choose(project)
              }
              .accessibilityIdentifier("share-project-" + project.id)
              .disabled(!online || (project.desktop == true && syncIssue != nil))
            }
          }
        }
      }
    }
  }
}

private func shareProjectOption(
  _ title: String, icon: String, selected: Bool, action: @escaping () -> Void
) -> some View {
  Button(action: action) {
    HStack {
      Label(title, systemImage: icon).foregroundStyle(.primary)
      Spacer()
      if selected { Image(systemName: "checkmark").fontWeight(.semibold) }
    }.contentShape(Rectangle())
  }.accessibilityLabel(title).accessibilityAddTraits(selected ? .isSelected : [])
}
