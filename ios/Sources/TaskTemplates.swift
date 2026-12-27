import SwiftUI

struct TaskTemplate: EditableTemplate {
  // Older UUIDs were encoded as strings. Built-ins need stable IDs even when
  // the global list has never been edited or written to disk.
  let id: String
  var name: String
  var prompt: String
  var summary: String { prompt }
  static let title = "任务模板"
  static var blank: Self { .init(id: UUID().uuidString, name: "", prompt: "") }
  static let key = "taskTemplates.v1"
  static let defaults = [
    TaskTemplate(
      id: "CD86CB39-6A91-4C26-B4C4-5205B234AF18", name: "代码审查",
      prompt: "请审查当前项目的实现，按严重程度列出可复现的缺陷、文件位置、影响和修复建议。本轮只分析，不修改文件。"),
    TaskTemplate(
      id: "05D8D3CB-B652-4BF3-82E2-75349DD1BD6B", name: "分析项目架构",
      prompt: "请梳理当前项目的模块、依赖、主要数据流与架构风险，引用实际代码位置。"),
    TaskTemplate(
      id: "D73A9F7A-3286-49AF-B5D0-DDFC49C8B2A2", name: "总结最近提交",
      prompt: "请按功能归纳本项目最近 10 次 Git 提交，指出需要关注的行为变化和回归风险。"),
    TaskTemplate(
      id: "A011C6C1-E01A-47B9-8DB6-F40A357D2648", name: "检查测试覆盖",
      prompt: "对照关键用户路径和现有测试，列出最值得补充的测试场景及依据。"),
    TaskTemplate(
      id: "1F008FF0-E7C8-4BB6-9102-96274843E904", name: "完善项目文档",
      prompt: "请对照当前实现完善项目文档，检查运行与发布命令。遵守项目的验证和交付约定。"),
  ]

  mutating func trim() {
    name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  var valid: Bool {
    !name.isEmpty && name.count <= 40 && !prompt.isEmpty && prompt.utf8.count <= 32768
  }

  static func fields(_ item: Binding<Self>) -> some View {
    Section("提示词") {
      TextEditor(text: item.prompt).frame(minHeight: 180).accessibilityLabel("任务提示词")
    }
  }
}

struct TaskTemplateSettings: View {
  let scope: TemplateScope?

  var body: some View {
    TemplateManager(library: TemplateLibrary<TaskTemplate>(scope: scope)) {
      Section {
        NavigationLink("多阶段模板") { ReviewTemplates(scope: scope) }
      }
    }.navigationTitle(scope == nil ? "任务模板" : "项目模板").navigationBarTitleDisplayMode(.inline)
  }
}

struct TaskTemplateList: View {
  let scope: TemplateScope
  let choose: (TaskTemplate) -> Void
  let openPlan: ((String) -> Void)?
  @EnvironmentObject private var client: Client
  @Environment(\.dismiss) private var dismiss
  @State private var edit: TaskTemplate?

  var body: some View {
    let library = TemplateLibrary<TaskTemplate>(scope: scope)
    NavigationStack {
      List {
        Section {
          NavigationLink {
            TaskTemplateSettings(scope: scope)
          } label: {
            Label("管理项目模板", systemImage: "slider.horizontal.3")
          }
        } header: {
          Text(scope.name).textCase(nil)
        } footer: {
          Text("普通任务模板填入草稿，确认发送后才会创建会话。")
        }
        TaskTemplateChoices(library: library) { item in
          choose(item)
          dismiss()
        }
        if let openPlan {
          ReviewChoices(library: .init(scope: scope)) { id in
            dismiss()
            openPlan(id)
          }
          .disabled(!client.online || client.replaying)
        }
      }
      .navigationTitle("任务模板").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
        ToolbarItem(placement: .primaryAction) {
          Button("新建项目模板", systemImage: "plus") { edit = TaskTemplate.blank }
        }
      }
      .sheet(item: $edit) { TemplateEditor(item: $0, library: library) }
    }
  }
}

private struct TaskTemplateChoices: View {
  let library: TemplateLibrary<TaskTemplate>
  let choose: (TaskTemplate) -> Void

  var body: some View {
    let items = library.choices
    if items.local.isEmpty && items.global.isEmpty {
      ContentUnavailableView(
        "暂无普通任务模板", systemImage: "doc.on.doc",
        description: Text("点右上角新建，或在「管理项目模板」中添加全局模板。"))
    } else {
      if !items.local.isEmpty { section("项目专属", items.local) }
      if !items.global.isEmpty { section("全局模板", items.global) }
    }
  }

  private func section(_ title: String, _ items: [TaskTemplate]) -> some View {
    Section(title) {
      ForEach(items) { item in
        Button {
          choose(item)
        } label: {
          TemplateRow(item: item)
        }.buttonStyle(.plain).accessibilityLabel(item.name)
      }
    }
  }
}

private struct ReviewChoices: View {
  let library: TemplateLibrary<ReviewTemplate>
  let open: (String) -> Void

  var body: some View {
    let items = library.available
    if let scope = library.scope, !items.isEmpty {
      Section("多阶段任务") {
        ForEach(items) { item in
          NavigationLink {
            PlanStart(project: scope.project, initial: item, open: open)
          } label: {
            Label(item.name, systemImage: "square.stack.3d.up").foregroundStyle(Color.multiStage)
          }
        }
      }
    }
  }
}

struct TaskSuggestions: View {
  let library: TemplateLibrary<TaskTemplate>
  let reviews: TemplateLibrary<ReviewTemplate>
  let insert: (TaskTemplate) -> Void
  let canStartPlan: Bool
  let start: (ReviewTemplate) -> Void

  var body: some View {
    let templates = library.available
    let stages = canStartPlan ? reviews.available : []
    if !templates.isEmpty || !stages.isEmpty {
      VStack(spacing: 10) {
        if !templates.isEmpty {
          TemplateFlow {
            ForEach(templates) { template in
              Button(template.name) { insert(template) }.tint(Color.iris)
            }
          }
        }
        if !stages.isEmpty {
          TemplateFlow {
            ForEach(stages) { template in
              Button(template.name, systemImage: "square.stack.3d.up") { start(template) }
                .tint(Color.multiStage)
                .accessibilityLabel(template.name)
                .accessibilityHint("多阶段任务")
            }
          }
        }
      }.buttonStyle(.bordered)
    }
  }
}

private struct TemplateFlow: Layout {
  private let spacing: CGFloat = 10

  private struct Row {
    var buttons: [(LayoutSubview, CGSize)] = []
    var width: CGFloat = 0
    var height: CGFloat = 0
  }

  private func rows(_ subviews: Subviews, width: CGFloat?) -> [Row] {
    var rows: [Row] = []
    var row = Row()
    let limit = width ?? .infinity
    for button in subviews {
      // Measure against a full row so only titles wider than the row wrap internally.
      let size = button.sizeThatFits(ProposedViewSize(width: width, height: nil))
      if !row.buttons.isEmpty, row.width + spacing + size.width > limit {
        rows.append(row)
        row = Row()
      }
      if !row.buttons.isEmpty { row.width += spacing }
      row.buttons.append((button, size))
      row.width += size.width
      row.height = max(row.height, size.height)
    }
    if !row.buttons.isEmpty { rows.append(row) }
    return rows
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let rows = rows(subviews, width: proposal.width)
    let width = rows.map(\.width).max() ?? 0
    let height = rows.reduce(0) { $0 + $1.height } + CGFloat(max(0, rows.count - 1)) * spacing
    return CGSize(width: width, height: height)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    var y = bounds.minY
    for row in rows(subviews, width: proposal.width) {
      var x = bounds.midX - row.width / 2
      for (button, size) in row.buttons {
        button.place(
          at: CGPoint(x: x, y: y + row.height / 2), anchor: .leading,
          proposal: ProposedViewSize(size))
        x += size.width + spacing
      }
      y += row.height + spacing
    }
  }
}
