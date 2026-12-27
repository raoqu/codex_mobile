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
    stage("1 · 生成提案（只读）", "例如优先检查离线操作和数据一致性", item.review)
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
    if !template.review.isEmpty { field("生成提案（只读）", template.review) }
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
  @State private var edit: ReviewTemplate?

  var body: some View {
    let library = TemplateLibrary<ReviewTemplate>(scope: scope)
    Group {
      if let scope {
        List { ProjectReviewSection(scope: scope, edit: $edit) }
      } else {
        TemplateManager(library: library) {
          Section {
            ForEach(ReviewTemplate.presets) { preset in
              DisclosureGroup(preset.name) {
                ReviewStages(template: preset)
                Button("另存为模板", systemImage: "doc.on.doc") { edit = preset.editableCopy }
              }.accessibilityIdentifier(preset.id)
            }
          } header: {
            Text("常用预设")
          } footer: {
            Text("预设和全局模板会自动出现在各项目中。在项目内左滑可修改、复制或删除，仅对该项目生效。")
          }
        }
      }
    }
    .navigationTitle(scope == nil ? "多阶段配置" : "多阶段模板")
    .navigationBarTitleDisplayMode(.inline)
    .sheet(item: $edit) { TemplateEditor(item: $0, library: library) }
  }
}

struct ProjectReviewSection: View {
  private var library: TemplateLibrary<ReviewTemplate>
  private let start: ((ReviewTemplate) -> Void)?
  @Binding private var edit: ReviewTemplate?

  init(
    scope: TemplateScope, edit: Binding<ReviewTemplate?>, start: ((ReviewTemplate) -> Void)? = nil
  ) {
    library = .init(scope: scope)
    _edit = edit
    self.start = start
  }

  var body: some View {
    let items = library.available
    Section {
      ForEach(items) { item in
        Button {
          if let start { start(item) } else { edit = item }
        } label: {
          HStack {
            Image(systemName: "square.stack.3d.up").foregroundStyle(Color.multiStage)
            TemplateRow(item: item)
          }.contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(item.name)
        .accessibilityHint(start == nil ? "修改模板" : "查看并启动多阶段任务")
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
          Button("删除", systemImage: "trash", role: .destructive) { library.removeReview(item) }
            .tint(.red)
          Button("复制", systemImage: "doc.on.doc") { edit = item.editableCopy }.tint(
            Color.multiStage)
          Button("修改", systemImage: "pencil") { edit = item }.tint(.indigo)
        }
      }
      .onMove { from, to in
        var ids = items.map(\.id)
        ids.move(fromOffsets: from, toOffset: to)
        library.update { $0.order = ids }
      }
      Button("新建多阶段模板", systemImage: "plus") { edit = .blank }
      if library.project.overrides.values.contains(false) {
        Button("恢复已删除的预设和全局模板", systemImage: "arrow.uturn.backward") {
          library.update { $0.overrides = [:] }
        }
      }
    } header: {
      Text("多阶段模板")
    } footer: {
      Text("左滑可修改、复制或删除，长按拖动排序。更改仅在当前项目生效。")
    }
  }
}

struct ReviewTemplatePicker: View {
  let library: TemplateLibrary<ReviewTemplate>
  @Binding var template: ReviewTemplate?

  var body: some View {
    Section {
      Menu {
        Button("标准流程") { template = nil }
        ForEach(library.available) { item in
          Button(item.name) { template = item }.accessibilityIdentifier("reviewOption-" + item.id)
        }
      } label: {
        LabeledContent("多阶段模板", value: template?.name ?? "标准流程")
      }.accessibilityIdentifier("chooseReviewTemplate")
      if let template { ReviewTemplateDetail(template: template) }
    }
  }
}
