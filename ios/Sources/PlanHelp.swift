import SwiftUI

struct PlanHelp: View {
  let scheduling: Bool
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      List {
        Section("运行方式") {
          if scheduling {
            entry(
              "运行间隔", "clock",
              "每天、每周或每 30 天运行一次。到期后等 Mac 在线、项目空闲时生成提案。错过多次只补一次。关闭后，已开始的任务可在项目计划中停止。")
          }
          entry("提案上限", "list.number", "默认最多 5 条，可设为 1 至 10 条。按价值、影响和成本排序，过滤已有提案。证据不足时可能没有新提案。")
          entry(
            "只分析新提交", "arrow.triangle.branch",
            scheduling
              ? "首次分析整个项目。项目和提案要求相同时，从上次成功分析的提交开始。没有新提交就跳过模型请求。"
              : "默认分析整个项目。沿用相同提案要求并有上次成功分析的 Git 提交时，可开启此项。若要包含未提交的修改，请保持关闭。")
          entry("查看结果", "checklist", "在「项目计划」或「会话」的「待我处理」中评审提案。生成提案会使用模型额度，执行前仍需你批准。")
        }
        Section {
          entry("1 · 生成提案（只读）", "eye", "找出离线编辑后可能丢失笔记的路径，给出复现步骤和代码位置。")
          entry("2 · 设计与讨论", "bubble.left.and.bubble.right", "比较自动合并和手动选择两种方案，说明如何保留冲突版本，列出验收条件。")
          entry("3 · Goal 执行", "flag", "按通过的设计实现，补充断网重连和双设备同时编辑的回归测试，记录实测结果。")
        } header: {
          Text("多阶段模板示例 · 笔记同步").textCase(nil)
        } footer: {
          Text("预设和全局模板自动出现在项目计划中。左滑可修改、复制或删除，只影响当前项目。已有计划和定时任务保留保存时的内容。")
        }
      }
      .navigationTitle(scheduling ? "定时多阶段任务说明" : "多阶段任务说明")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
      }
    }
  }

  private func entry(_ title: String, _ symbol: String, _ detail: String) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Label(title, systemImage: symbol).font(.headline)
      Text(detail).font(.subheadline).lineSpacing(2).textSelection(.enabled)
    }.padding(.vertical, 4)
  }
}
