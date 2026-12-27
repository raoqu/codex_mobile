import SwiftUI

struct PlanHelp: View {
  let scheduling: Bool
  let supportsTemplates: Bool
  @Environment(\.dismiss) private var dismiss
  @State private var topic = Topic.settings

  private enum Topic: String, CaseIterable {
    case settings = "配置说明"
    case project = "项目模板"
    case stages = "多阶段模板"
  }

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        Picker("说明内容", selection: $topic) {
          ForEach(Topic.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented).padding(.horizontal, 20).padding(.vertical, 8)
        List {
          switch topic {
          case .settings: settings
          case .project: projectExamples
          case .stages: stageExample
          }
        }
        .contentMargins(.top, 12, for: .scrollContent)
        .id(topic)
      }
      .background(Color(uiColor: .systemGroupedBackground))
      .navigationTitle(scheduling ? "定期体检说明" : "项目体检说明")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
      }
    }
  }

  @ViewBuilder private var settings: some View {
    Section {
      entry("分析范围", "scope", "留空检查当前整个项目，或写明模块和场景，例如「笔记离线编辑后重新联网」。最多 8192 字节。")
      entry("提案上限", "list.number", "可选 1 至 10 条，默认 5 条。提案按价值、影响范围和成本排序。证据不足或有重复时，实际条数可能更少。")
      if supportsTemplates {
        entry("多阶段模板", "doc.on.doc", "选「标准流程」可使用默认要求。想让每次体检都关注数据丢失风险，可以把这条要求写进模板的「只读体检」。")
      }
    }
    Section {
      if scheduling {
        entry(
          "检查间隔", "calendar", "每个项目可选每天、每周或每 30 天，从保存或更新时算起。周一上午 9 点保存「每周」，首次到期就是下周一上午 9 点。"
        )
        entry("到期与补检", "clock", "Mac 在线且项目空闲时才运行，错过多次只补一次。关闭定期体检会取消后续安排，已启动的体检可在项目计划中停止。")
      }
      entry(
        "增量体检", "arrow.triangle.branch",
        scheduling
          ? "Mac 按项目、分析范围和「只读体检」要求查找上次成功体检的 Git 提交。找不到就完整检查，找到后只查新提交。没有新提交时不调用模型。"
          : "默认完整检查。如果本项目上次成功体检记录了 Git 提交，沿用相同的分析范围和「只读体检」要求就会显示开关。开启后只查新提交，没有新提交时不调用模型。要查未提交的改动，请关闭开关。"
      )
      entry("查看结果", "checklist", "体检只读，可能消耗模型额度。到「项目计划」评审提案，采纳后进入待办。设计和执行都需另行确认。")
    }
  }

  @ViewBuilder private var projectExamples: some View {
    Section {
      entry("笔记应用 · 离线同步", "note.text", "检查离线编辑的笔记在恢复网络后是否会丢失、重复或覆盖其他设备的修改。")
      entry("购物网站 · 订单支付", "cart", "检查付款超时后重新提交订单的流程，重点关注重复扣款和订单状态不一致。")
    } header: {
      Text("按场景和风险写「分析范围」，长按可复制")
    } footer: {
      Text(
        scheduling
          ? "例如，检查笔记同步时，设为最多 3 条提案，选择「每周」，再点「开启定期体检」或「更新定期体检」。"
          : "例如，检查笔记同步时，设为最多 3 条提案，点「开始体检」。对 Git 项目，下次沿用相同范围和体检要求，即可检查新增提交。")
    }
    Section {
      entry(
        "普通任务模板", "text.quote",
        "在「设置」→「任务模板」创建全局模板。项目菜单的「管理项目模板」可以增减全局模板，或新建只用于本项目的模板。选「从模板创建任务」再点模板，提示词会填入草稿，发送后才运行。普通模板不会自动用于体检。"
      )
      entry("示例 · 检查测试覆盖", "checkmark.square", "对照笔记同步流程，列出断网、重连和多设备冲突时缺少的测试，并标明对应文件。")
    }
  }

  @ViewBuilder private var stageExample: some View {
    let names = ReviewTemplate.presets.map { "「" + $0.name + "」" }.joined(separator: "、")
    Section {
      if !supportsTemplates {
        Text("多阶段模板需要 1.60 或更高版本的主机。").foregroundStyle(Color.warningText)
      }
      entry(
        "应用到项目", "folder",
        "\(names)默认加入项目。在「设置」→「多阶段配置」选项目，点「添加到项目」可加回已移除的预设或添加按需使用的全局模板。点「项目默认」设置新体检的预选项，选「标准流程」可清除默认。"
      )
      entry(
        "新建与选用", "doc.badge.plus",
        "点「管理多阶段模板」可为当前项目开关预设和全局模板。点「新建多阶段模板」创建项目专属模板，填写名称和至少一个阶段。每段最多 4096 字节，留空沿用默认要求。保存后返回体检页，在「多阶段模板」中选用。"
      )
    }
    Section {
      entry("1 · 只读体检", "eye", "优先找出离线编辑后可能丢失笔记的路径，给出复现步骤和代码位置。")
      entry("2 · 设计与讨论", "bubble.left.and.bubble.right", "比较自动合并和用户手动选择两个方案，说明如何保留冲突版本，并列出验收条件。")
      entry("3 · Goal 执行", "flag", "按通过的设计实现，补充断网重连和双设备同时编辑的回归测试，记录实测结果。")
    } header: {
      Text("模板名称示例 · 笔记同步可靠性")
    } footer: {
      Text("每段只在对应阶段生效。体检后需手动采纳提案、生成并通过设计，确认执行后才会修改项目。定期体检也遵循这些步骤。")
    }
    Section {
      entry(
        "修改后如何生效", "doc.on.doc",
        scheduling
          ? "定期体检保留保存时的副本。修改模板后请重新选择，再点「更新定期体检」。已生成的计划保持原样。"
          : "修改模板后请重新选择。已创建的计划和已开启的定期体检保留原有副本。")
    }
  }

  private func entry(_ title: String, _ symbol: String, _ detail: String) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Label {
        Text(title)
      } icon: {
        Image(systemName: symbol).foregroundStyle(Color.iris)
      }.font(.headline)
      Text(detail).font(.subheadline).lineSpacing(2).textSelection(.enabled)
    }.padding(.vertical, 4)
  }
}
