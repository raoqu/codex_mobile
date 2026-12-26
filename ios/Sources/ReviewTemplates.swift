import SwiftUI

extension ReviewTemplate {
  static let key = "plan.reviewTemplates.v1"
  static func read(_ data: Data) -> [Self] {
    (try? JSONDecoder().decode([Self].self, from: data)) ?? []
  }
  var valid: Bool {
    !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.utf8.count <= 160
      && [review, design, goal].allSatisfy { $0.utf8.count <= 4096 }
      && [review, design, goal].contains {
        !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
  @AppStorage(ReviewTemplate.key) private var data = Data()
  @State private var edit: ReviewTemplate?
  private var items: [ReviewTemplate] { ReviewTemplate.read(data) }
  var body: some View {
    List {
      Section {
        Button("新建多阶段模板", systemImage: "plus") { edit = ReviewTemplate() }
        ForEach(items) { item in
          Button {
            edit = item
          } label: {
            VStack(alignment: .leading, spacing: 5) {
              Text(item.name).foregroundStyle(.primary)
              Text(
                [
                  item.review.isEmpty ? nil : "体检", item.design.isEmpty ? nil : "设计",
                  item.goal.isEmpty ? nil : "执行",
                ].compactMap { $0 }.joined(separator: " · ")
              ).font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
          }.buttonStyle(.plain)
        }.onDelete { indices in
          var all = items
          all.remove(atOffsets: indices)
          save(all)
        }
      } footer: {
        Text("模板存在此设备，可跨项目使用。左滑删除。已创建的计划和定期体检保留原有提示词。")
      }
    }.navigationTitle("多阶段模板").navigationBarTitleDisplayMode(.inline)
      .sheet(item: $edit) { item in
        ReviewTemplateEditor(item: item) { value in
          var all = items
          if let i = all.firstIndex(where: { $0.id == value.id }) {
            all[i] = value
          } else {
            all.append(value)
          }
          save(all)
        }
      }
  }
  private func save(_ all: [ReviewTemplate]) {
    if let bytes = try? JSONEncoder().encode(all) { data = bytes }
  }
}

private struct ReviewTemplateEditor: View {
  @State var item: ReviewTemplate
  let save: (ReviewTemplate) -> Void
  @Environment(\.dismiss) private var dismiss
  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("模板名称", text: $item.name)
        } footer: {
          Text("补充至少一个阶段的要求，每段最多 4096 字节。留空即使用默认要求。")
        }
        stage("1 · 只读体检", "例如优先检查离线操作和数据一致性", $item.review)
        stage("2 · 设计与讨论", "例如列出用户路径、失败恢复与回滚方案", $item.design)
        stage("3 · Goal 执行", "例如补充端到端测试并记录实际结果", $item.goal)
        Section {
          Text("模板无法跳过采纳、设计审批和启动确认。执行阶段会按所选项目的权限修改文件。").font(.footnote).foregroundStyle(.secondary)
        }
      }
      .navigationTitle("编辑多阶段模板").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("保存") {
            item.name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            save(item)
            dismiss()
          }.disabled(!item.valid)
        }
      }
    }
  }
  private func stage(_ title: String, _ hint: String, _ binding: Binding<String>) -> some View {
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
