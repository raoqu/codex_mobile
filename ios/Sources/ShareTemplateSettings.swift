import SwiftUI

struct ShareTemplateSettings: View {
  @EnvironmentObject private var client: Client
  @Environment(\.dismiss) private var dismiss
  @State private var editing: ShareTemplate?
  @State private var showingEditor = false
  @State private var error: String?

  var body: some View {
    NavigationStack {
      List {
        Section {
          ForEach(client.shareTemplates) { template in
            row(template)
          }
          .onMove { offsets, destination in
            var templates = client.shareTemplates
            templates.move(fromOffsets: offsets, toOffset: destination)
            save(templates)
          }
          .onDelete { offsets in
            var templates = client.shareTemplates
            templates.remove(atOffsets: offsets)
            save(templates)
          }
        } footer: {
          if !client.shareTemplates.isEmpty {
            Text("长按拖动可调整分享菜单中的顺序。轻点编辑，左滑删除。")
          }
        }
      }
      .overlay {
        if client.shareTemplates.isEmpty {
          ContentUnavailableView {
            Label("还没有快捷功能", systemImage: "text.quote")
          } description: {
            Text("添加「总结网页」或「处理照片」等快捷功能，分享链接或附件时就能从菜单中选择。")
          }
        }
      }
      .navigationTitle("快捷功能").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
        ToolbarItem(placement: .primaryAction) {
          Button("添加快捷功能", systemImage: "plus") {
            editing = nil
            showingEditor = true
          }
        }
      }
      .navigationDestination(isPresented: $showingEditor) {
        ShareTemplateEditor(template: editing, currentPin: client.pair?.pin ?? "")
      }
      .alert(
        "无法保存快捷功能", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })
      ) {
        Button("好") { error = nil }
      } message: {
        Text(error ?? "")
      }
    }
  }

  private func row(_ template: ShareTemplate) -> some View {
    let host = client.hosts.first { $0.pin == template.pin }
    let label = "\(host?.label ?? "主机不可用") · \(template.project.name)"
    let disabled =
      UserDefaults.standard.string(forKey: ShareDestination.preference(for: template.pin)) == ""
    return Button {
      editing = template
      showingEditor = true
    } label: {
      HStack(spacing: 14) {
        Image(systemName: "text.quote").font(.title3).foregroundStyle(Color.iris)
        VStack(alignment: .leading, spacing: 4) {
          Text(template.name).font(.body.weight(.medium))
          Text(label).font(.footnote).foregroundStyle(.secondary)
          if disabled || template.unavailable {
            Text(disabled ? "主机已关闭分享" : "项目不可用，请重新选择")
              .font(.footnote).foregroundStyle(Color.warningText)
          }
        }
        Spacer(minLength: 4)
        Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
      }.padding(.vertical, 4).contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityLabel(template.name).accessibilityValue(label)
  }

  private func save(_ templates: [ShareTemplate]) {
    do {
      try client.saveShareTemplates(templates)
    } catch { self.error = error.localizedDescription }
  }
}

private struct ShareTemplateEditor: View {
  @EnvironmentObject private var client: Client
  @Environment(\.dismiss) private var dismiss
  let template: ShareTemplate?
  @State private var name: String
  @State private var prompt: String
  @State private var pin: String
  @State private var projectID: String?
  @State private var choosingProject = false
  @State private var catalog: Snapshot?
  @State private var loadError: String?
  @State private var saveError: String?
  @State private var retry = 0

  init(template: ShareTemplate?, currentPin: String) {
    self.template = template
    _name = State(initialValue: template?.name ?? "")
    _prompt = State(initialValue: template?.prompt ?? "")
    _pin = State(initialValue: template?.pin ?? currentPin)
    _projectID = State(initialValue: template?.project.id)
  }

  private var project: Project? {
    guard let catalog, let project = catalog.projects.first(where: { $0.id == projectID }),
      project.readOnly != true, project.desktop != true || catalog.syncIssue == nil
    else { return nil }
    return project
  }

  private var menuName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var instructions: String { prompt.trimmingCharacters(in: .whitespacesAndNewlines) }

  private var selectedHost: Binding<String> {
    Binding(
      get: { pin },
      set: { next in
        guard next != pin else { return }
        projectID = nil
        catalog = nil
        loadError = nil
        pin = next
      })
  }

  var body: some View {
    Form {
      Section("菜单名称") {
        TextField("例如，朋友圈照片处理", text: $name)
          .accessibilityIdentifier("template-name")
      }
      Section {
        Picker("主机", selection: selectedHost) {
          ForEach(client.hosts) { host in Text(host.label).tag(host.pin) }
        }.accessibilityIdentifier("template-host")
        Button {
          choosingProject = true
        } label: {
          HStack {
            LabeledContent("项目", value: project?.name ?? "选择项目")
            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
          }.contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(catalog == nil).accessibilityIdentifier("template-project")
        if loadError != nil {
          Button("重新加载项目") { retry += 1 }
        } else if catalog == nil {
          ProgressView("正在加载项目…")
        }
      } header: {
        Text("新会话")
      } footer: {
        if let loadError {
          Text(loadError).foregroundStyle(Color.warningText)
        } else if catalog != nil, projectID != nil, project == nil {
          Text("项目不可用，请重新选择。").foregroundStyle(Color.warningText)
        }
      }
      Section {
        TextField("输入处理链接或附件的要求", text: $prompt, axis: .vertical)
          .lineLimit(4...12).accessibilityIdentifier("template-prompt")
      } header: {
        Text("提示词")
      } footer: {
        Text("分享时轻点快捷功能，直接发送网址、附件和提示词。左右滑动可先修改再发送。")
      }
    }
    .navigationTitle(template == nil ? "添加快捷功能" : "编辑快捷功能")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .confirmationAction) {
        Button("保存") { save() }
          .disabled(menuName.isEmpty || instructions.isEmpty || project == nil)
      }
    }
    .task(id: "\(pin)-\(retry)") {
      if catalog == nil { await loadProjects() }
    }
    .navigationDestination(isPresented: $choosingProject) {
      if let catalog {
        let order = GroupOrder(
          groups: catalog.groups, projects: catalog.projects,
          preferred: UserDefaults.standard.stringArray(forKey: "groupOrder." + pin) ?? [])
        ShareProjectList(
          order: order, count: catalog.projects.filter { $0.readOnly != true }.count,
          selected: projectID, online: true, syncIssue: catalog.syncIssue,
          choose: {
            projectID = $0.id
            choosingProject = false
          }
        ) { EmptyView() }
        .navigationTitle("选择项目").navigationBarTitleDisplayMode(.inline)
      }
    }
    .alert(
      "无法保存快捷功能",
      isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })
    ) {
      Button("好") { saveError = nil }
    } message: {
      Text(saveError ?? "")
    }
  }

  private func loadProjects() async {
    loadError = nil
    guard let host = client.hosts.first(where: { $0.pin == pin }) else { return }
    guard UserDefaults.standard.string(forKey: ShareDestination.preference(for: pin)) != "" else {
      loadError = "这台主机已关闭分享。请切换主机，或在这台主机的「默认项目」中开启分享。"
      return
    }
    do {
      let result = try await client.templateCatalog(for: host)
      guard !Task.isCancelled, pin == host.pin else { return }
      catalog = result
    } catch {
      if !Task.isCancelled, pin == host.pin { loadError = error.localizedDescription }
    }
  }

  private func save() {
    guard let project else { return }
    let value = ShareTemplate(
      id: template?.id ?? UUID(), name: menuName, prompt: instructions, pin: pin, project: project)
    var templates = client.shareTemplates
    if let index = templates.firstIndex(where: { $0.id == value.id }) {
      templates[index] = value
    } else {
      templates.append(value)
    }
    do {
      try client.saveShareTemplates(templates)
      dismiss()
    } catch { saveError = error.localizedDescription }
  }
}
