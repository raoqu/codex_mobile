import Foundation

extension ReviewTemplate: LibraryTemplate {
  static let key = "plan.reviewTemplates.v1"
  static let usesProjectCopies = true
  static let defaults = [ReviewTemplate]()

  // Presets stay available even when the saved global library is empty.
  private static let delivery = """
    每个已批准的提案是一个独立交付步骤。只实现本项，按验收条件和项目约定验证，单独 Git 提交本项变更，基于该提交构建、按需签名并部署。核实实际版本与健康状态，报告提交、检查、产物与部署结果。任一步受阻或未核实就停止，保留可用版本，不合并交付或自行执行下一项。
    """
  static let presets = [
    ReviewTemplate(
      id: "preset.feature-discovery", name: "新功能发掘与建议",
      review: """
        从项目定位、现有功能和真实使用路径寻找尚未满足的需求。只提新功能，每项描述目标用户、当前阻碍、代码依据、预期收益、成本和可验证的成功标准。按用户价值和可行性排序，拆成可独立选择与发布的提案，供用户逐项采纳、暂缓或拒绝。证据不足时留空。
        """,
      design: """
        围绕这项建议和用户反馈，说明最小可用范围、交互路径、异常处理与明确排除项。比较方案取舍，标出依赖、可测试的验收条件和回滚方式，交由用户确认。不要捆绑其他建议。
        """,
      goal: "按已通过的设计实现新功能，覆盖核心路径、异常场景和现有功能回归。\n" + delivery),
    ReviewTemplate(
      id: "preset.architecture-review", name: "项目架构评审与修正",
      review: """
        结合项目规模、业务目标和变更频率评审架构合理性。追踪模块职责、依赖方向、数据流、状态归属和故障边界。仅就有代码证据的架构问题提出技术债或缺陷修正，列出影响、风险、保持现状的代价和最小改动。按风险与收益排序，拆成供用户逐项选择的独立修正，避免为重构而重构。
        """,
      design: """
        对照当前架构和用户反馈，比较保持现状、局部修正与替代方案。明确模块边界、依赖变化、接口及数据兼容性、迁移和回滚步骤。给出可验证的改进指标与行为回归用例，交由用户确认。
        """,
      goal: "仅修正已通过的架构问题，保持约定的接口和数据兼容，验证依赖边界、迁移路径与行为回归。\n" + delivery),
    ReviewTemplate(
      id: "preset.interaction-optimization", name: "交互优化建议",
      review: """
        沿现有界面的关键任务路径，找出多余操作、难找的入口、误触、反馈缺失、出错后无法恢复和无障碍问题。每项写清用户目标、复现步骤、界面与代码依据、影响及最小改进建议。按阻碍程度、受影响范围和成本排序，拆成可逐项采纳、暂缓或拒绝的提案。不要虚构使用数据或只提视觉偏好。
        """,
      design: """
        根据用户选择和反馈，对照优化前后的操作步骤，说明取舍、状态反馈、取消与失败恢复。用 2 至 5 个连续画面预览关键操作、按钮文案和结果，供用户逐步体验并确认。给出可复测的验收条件，例如完成任务的步骤数、重试时保留输入、辅助功能可操作。
        """,
      goal: "仅实现已确认的交互优化，沿用项目交互规范。按原复现路径验证改进前后差异，补充交互回归测试，检查异常恢复、无障碍和相邻流程。\n" + delivery),
  ]

  var summary: String {
    [review.isEmpty ? nil : "提案", design.isEmpty ? nil : "设计", goal.isEmpty ? nil : "执行"]
      .compactMap { $0 }.joined(separator: " · ")
  }

  var editableCopy: Self {
    var base = name
    while (base + " · 副本").utf8.count > 160 { base.removeLast() }
    return .init(name: base + " · 副本", review: review, design: design, goal: goal)
  }
}

extension TemplateLibrary where Item == ReviewTemplate {
  func removeReview(_ item: ReviewTemplate) {
    let inherited = (ReviewTemplate.presets + global).contains { $0.id == item.id }
    update { selection in
      selection.local.removeAll { $0.id == item.id }
      selection.overrides[item.id] = inherited ? false : nil
      selection.order?.removeAll { $0 == item.id }
      if selection.preferredID == item.id { selection.preferredID = nil }
    }
  }

  var preferredReview: ReviewTemplate? {
    guard let id = project.preferredID else { return nil }
    return available.first { $0.id == id }
  }
}
