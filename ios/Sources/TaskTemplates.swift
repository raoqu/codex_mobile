import SwiftUI

struct TaskTemplate: Identifiable, Codable {
  let id: UUID
  var name: String
  var prompt: String

  init(_ name: String = "", _ prompt: String = "") {
    self.id = UUID()
    self.name = name
    self.prompt = prompt
  }

  static let key = "taskTemplates.v1"
  static let defaults = [
    TaskTemplate("代码审查", "请审查当前项目的实现，按严重程度列出可复现的缺陷、文件位置、影响和修复建议。本轮只分析，不修改文件。"),
    TaskTemplate("分析项目架构", "请梳理当前项目的模块、依赖、主要数据流与架构风险，引用实际代码位置。"),
    TaskTemplate("总结最近提交", "请按功能归纳本项目最近 10 次 Git 提交，指出需要关注的行为变化和回归风险。"),
    TaskTemplate("检查测试覆盖", "对照关键用户路径和现有测试，列出最值得补充的测试场景及依据。"),
    TaskTemplate("完善项目文档", "请对照当前实现完善项目文档，检查运行与发布命令。遵守项目的验证和交付约定。"),
  ]

  static func read(_ data: Data) -> [Self] {
    (try? JSONDecoder().decode([Self].self, from: data)) ?? defaults
  }
}

struct TaskTemplateList: View {
  var choose: ((TaskTemplate) -> Void)?
  var project: String?
  var openPlan: ((String) -> Void)?
  @EnvironmentObject private var client: Client
  @AppStorage(TaskTemplate.key) private var data = Data()
  @Environment(\.dismiss) private var dismiss
  @State private var edit: TaskTemplate?

  private var templates: [TaskTemplate] { TaskTemplate.read(data) }

  var body: some View {
    NavigationStack {
      List {
        if choose == nil {
          Section { NavigationLink("多阶段模板") { ReviewTemplates() } }
        }
        if let project, let openPlan {
          Section("项目计划") {
            NavigationLink {
              PlanStart(project: project) { id in
                dismiss()
                openPlan(id)
              }
            } label: {
              Label("项目体检", systemImage: "sparkle.magnifyingglass")
            }
            .disabled(client.data.plans == nil || !client.online)
          }
        }
        Section {
          ForEach(templates) { template in
            Button {
              if let choose {
                choose(template)
                dismiss()
              } else {
                edit = template
              }
            } label: {
              HStack(spacing: 12) {
                Image(systemName: "text.quote").foregroundStyle(Color.iris)
                VStack(alignment: .leading, spacing: 4) {
                  Text(template.name).font(.headline)
                  Text(template.prompt).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 0)
              }.contentShape(Rectangle()).padding(.vertical, 3)
            }.buttonStyle(.plain).accessibilityLabel(template.name)
          }
          .onMove(perform: choose == nil ? move : nil)
          .onDelete(perform: choose == nil ? delete : nil)
        } footer: {
          Text(choose == nil ? "保存在此设备，适用于所有项目。轻点编辑，长按拖动排序，左滑删除。" : "填入当前项目的草稿，确认发送后才会创建会话。")
        }
      }
      .navigationTitle("任务模板").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
        ToolbarItem(placement: .primaryAction) {
          Button("新建模板", systemImage: "plus") { edit = TaskTemplate() }
        }
      }
      .sheet(item: $edit) { template in
        TaskTemplateEditor(template: template) { item in
          var all = templates
          if let index = all.firstIndex(where: { $0.id == item.id }) {
            all[index] = item
          } else {
            all.append(item)
          }
          save(all)
        }
      }
    }
  }

  private func save(_ items: [TaskTemplate]) {
    if let encoded = try? JSONEncoder().encode(items) { data = encoded }
  }

  private func move(_ from: IndexSet, _ to: Int) {
    var all = templates
    all.move(fromOffsets: from, toOffset: to)
    save(all)
  }

  private func delete(_ offsets: IndexSet) {
    var all = templates
    all.remove(atOffsets: offsets)
    save(all)
  }
}

private struct TaskTemplateEditor: View {
  @State var template: TaskTemplate
  let save: (TaskTemplate) -> Void
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    let name = template.name.trimmingCharacters(in: .whitespacesAndNewlines)
    let prompt = template.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    NavigationStack {
      Form {
        Section("名称") { TextField("模板名称", text: $template.name) }
        Section("提示词") {
          TextEditor(text: $template.prompt).frame(minHeight: 180).accessibilityLabel("任务提示词")
        }
      }
      .navigationTitle("编辑任务模板").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("保存") {
            var result = template
            result.name = name
            result.prompt = prompt
            save(result)
            dismiss()
          }.disabled(name.isEmpty || name.count > 40 || prompt.isEmpty || prompt.utf8.count > 32768)
        }
      }
    }
  }
}
