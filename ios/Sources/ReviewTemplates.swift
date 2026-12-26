import SwiftUI

extension ReviewTemplate: EditableTemplate {
  static let key = "plan.reviewTemplates.v1"
  static let defaults = [ReviewTemplate]()
  static let title = "多阶段模板"
  static var blank: Self { .init() }
  var summary: String {
    [review.isEmpty ? nil : "体检", design.isEmpty ? nil : "设计", goal.isEmpty ? nil : "执行"]
      .compactMap { $0 }.joined(separator: " · ")
  }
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
      if !template.review.isEmpty { field("只读体检", template.review) }
      if !template.design.isEmpty { field("设计与讨论", template.design) }
      if !template.goal.isEmpty { field("Goal 执行", template.goal) }
    }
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

  var body: some View {
    TemplateManager(library: TemplateLibrary<ReviewTemplate>(scope: scope)) {
      Section {
        Text("已创建的计划和定期体检保留原有提示词。").font(.footnote).foregroundStyle(.secondary)
      }
    }.navigationTitle("多阶段模板").navigationBarTitleDisplayMode(.inline)
  }
}

struct ReviewTemplatePicker: View {
  let scope: TemplateScope
  @Binding var template: ReviewTemplate?
  private var library: TemplateLibrary<ReviewTemplate>

  init(scope: TemplateScope, template: Binding<ReviewTemplate?>) {
    self.scope = scope
    _template = template
    library = .init(scope: scope)
  }

  var body: some View {
    Section {
      Menu {
        let items = library.choices
        Button("标准流程") { template = nil }
        if !items.local.isEmpty {
          Section("项目专属") {
            ForEach(items.local) { item in Button(item.name) { template = item } }
          }
        }
        if !items.global.isEmpty {
          Section("全局模板") {
            ForEach(items.global) { item in Button(item.name) { template = item } }
          }
        }
      } label: {
        LabeledContent("多阶段模板", value: template?.name ?? "标准流程")
      }.accessibilityIdentifier("chooseReviewTemplate")
      if let template { ReviewTemplateDetail(template: template) }
      NavigationLink("管理多阶段模板") { ReviewTemplates(scope: scope) }
    } footer: {
      if template != nil { Text("本次使用所选模板的副本。修改模板后，请重新选择以应用更新。") }
    }
  }
}
