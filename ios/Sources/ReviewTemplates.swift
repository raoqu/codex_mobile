import SwiftUI

extension ReviewTemplate: EditableTemplate {
  static let title = "多阶段模板"
  static var blank: Self { .init() }
  mutating func trim() {
    name = name.trimmingCharacters(in: .whitespacesAndNewlines)
  }
  var valid: Bool {
    !name.isEmpty && name.utf8.count <= 160
      && [review, design, goal].allSatisfy { $0.utf8.count <= 4096 }
      && [review, design, goal].contains {
        !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      }
  }
  static func fields(_ item: Binding<Self>) -> some View {
    stage("1 · 只读体检", "例如优先检查离线操作和数据一致性", item.review)
    stage("2 · 设计与讨论", "例如列出用户路径、失败恢复与回滚方案", item.design)
    stage("3 · Goal 执行", "例如补充端到端测试并记录实际结果", item.goal)
    Section {
      Text("补充至少一个阶段的要求，每段最多 4096 字节。留空即使用默认要求。模板无法跳过采纳、设计审批和启动确认。执行阶段会按所选项目的权限修改文件。").font(
        .footnote
      ).foregroundStyle(.secondary)
    }
  }
  private static func stage(_ title: String, _ hint: String, _ binding: Binding<String>)
    -> some View
  {
    Section {
      TextField(hint, text: binding, axis: .vertical).lineLimit(2...8)
      if binding.wrappedValue.utf8.count > 4096 {
        Text("超出 4096 字节限制").font(.caption).foregroundStyle(Color.errorText)
      }
    } header: {
      Text(title).textCase(nil)
    }
  }
}

struct ReviewTemplateDetail: View {
  let template: ReviewTemplate
  var body: some View {
    DisclosureGroup("模板 · " + template.name) {
      ReviewStages(template: template)
    }
  }
}

private struct ReviewStages: View {
  let template: ReviewTemplate

  var body: some View {
    if !template.review.isEmpty { field("只读体检", template.review) }
    if !template.design.isEmpty { field("设计与讨论", template.design) }
    if !template.goal.isEmpty { field("执行 /goal", template.goal) }
  }

  private func field(_ title: String, _ prompt: String) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title).font(.caption).foregroundStyle(.secondary)
      Text(prompt).font(.subheadline).textSelection(.enabled)
    }
  }
}

struct ReviewTemplates: View {
  let scope: TemplateScope?
  @EnvironmentObject private var client: Client
  @State private var choosing = false
  @State private var projectID: String?
  @State private var copy: ReviewTemplate?

  private var target: TemplateScope? {
    if let scope { return scope }
    guard let pin = client.pair?.pin,
      let project = client.data.projects.first(where: { $0.id == projectID && $0.readOnly != true })
    else { return nil }
    return TemplateScope(pin: pin, project: project.id, name: project.name)
  }

  var body: some View {
    let library = TemplateLibrary<ReviewTemplate>(scope: scope)
    TemplateManager(library: library) {
      Section {
        if scope == nil {
          Button {
            choosing = true
          } label: {
            LabeledContent("应用到项目", value: target?.name ?? "选择项目")
          }
          .accessibilityIdentifier("reviewProject")
          .disabled(!client.online || client.data.reviews == nil)
        }
        if let target {
          ReviewDefault(scope: target).id(target.project)
          if scope == nil {
            NavigationLink("管理项目模板") { ReviewTemplates(scope: target) }
          }
        }
      } footer: {
        if client.data.reviews == nil {
          Text(client.online ? "使用多阶段配置需要 1.60 或更高版本的主机。" : "连接主机后可选择项目。")
        } else {
          Text("选好项目和默认模板后，去「项目计划」开始体检。已有计划和定期体检保持原样。")
        }
      }
      if scope == nil {
        Section {
          ForEach(ReviewTemplate.presets) { preset in
            DisclosureGroup(preset.name) {
              ReviewStages(template: preset)
              Button("另存为模板", systemImage: "doc.on.doc") { copy = preset.editableCopy }
            }.accessibilityIdentifier(preset.id)
          }
        } header: {
          Text("常用预设")
        } footer: {
          Text("先只读分析，由你逐项采纳、讨论并通过设计。确认执行 /goal 后，每项独立验证、Git 提交和部署，核验通过再继续。")
        }
      }
    }
    .navigationTitle(scope == nil ? "多阶段配置" : "多阶段模板")
    .navigationBarTitleDisplayMode(.inline)
    .sheet(item: $copy) { TemplateEditor(item: $0, library: library) }
    .navigationDestination(isPresented: $choosing) {
      if let pin = client.pair?.pin {
        let order = GroupOrder(
          groups: client.data.groups, projects: client.data.projects,
          preferred: UserDefaults.standard.stringArray(forKey: "groupOrder." + pin) ?? [])
        ShareProjectList(
          order: order, count: client.data.projects.filter { $0.readOnly != true }.count,
          selected: projectID, online: client.online, syncIssue: client.data.syncIssue,
          choose: {
            projectID = $0.id
            choosing = false
          }
        ) { EmptyView() }
        .navigationTitle("应用到项目").navigationBarTitleDisplayMode(.inline)
      }
    }
  }
}

private struct ReviewDefault: View {
  private var library: TemplateLibrary<ReviewTemplate>

  init(scope: TemplateScope) {
    library = .init(scope: scope)
  }

  var body: some View {
    ReviewMenu(title: "项目默认", library: library, selection: library.preferredReview) { template in
      library.update { $0.preferredID = template?.id }
    }.accessibilityIdentifier("defaultReviewTemplate")
  }
}

private struct ReviewMenu: View {
  let title: String
  let library: TemplateLibrary<ReviewTemplate>
  let selection: ReviewTemplate?
  let select: (ReviewTemplate?) -> Void

  var body: some View {
    Menu {
      let items = library.choices
      Button("标准流程") { select(nil) }
      choices("常用预设", ReviewTemplate.presets)
      choices("项目专属", items.local)
      choices("全局模板", items.global)
    } label: {
      LabeledContent(title, value: selection?.name ?? "标准流程")
    }
  }

  @ViewBuilder private func choices(_ title: String, _ items: [ReviewTemplate]) -> some View {
    if !items.isEmpty {
      Section(title) {
        ForEach(items) { item in Button(item.name) { select(item) } }
      }
    }
  }
}

struct ReviewTemplatePicker: View {
  let scope: TemplateScope
  @Binding var template: ReviewTemplate?

  var body: some View {
    Section {
      ReviewMenu(title: "多阶段模板", library: .init(scope: scope), selection: template) {
        template = $0
      }.accessibilityIdentifier("chooseReviewTemplate")
      if let template { ReviewTemplateDetail(template: template) }
      NavigationLink("管理多阶段模板") { ReviewTemplates(scope: scope) }
    } footer: {
      if template != nil { Text("本次使用所选模板的副本。修改模板后，请重新选择以应用更新。") }
    }
  }
}
