import XCTest

final class WorkflowTests: XCTestCase {
  @MainActor
  func testCancelPlan() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    let menu = app.buttons["codex-mobile 项目菜单"].firstMatch
    func history() {
      XCTAssertTrue(menu.wait(for: \.isHittable, toEqual: true, timeout: 10))
      menu.tap()
      app.buttons["项目计划"].tap()
      XCTAssertTrue(app.navigationBars["项目计划"].waitForExistence(timeout: 5))
    }
    func swipe(_ row: XCUIElement) {
      XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 5))
      row.swipeLeft()
      let cancel = app.buttons["取消"].firstMatch
      XCTAssertTrue(cancel.wait(for: \.isHittable, toEqual: true, timeout: 3))
      cancel.tap()
      XCTAssertTrue(app.alerts["取消并清除计划？"].waitForExistence(timeout: 3))
    }

    history()
    for fromSession in [true, false] {
      app.buttons["项目体检"].tap()
      app.buttons["开始体检"].tap()
      // The second scan must offer the same proposals again.
      XCTAssertTrue(app.buttons["选择样例分组"].firstMatch.waitForExistence(timeout: 10))
      app.navigationBars.buttons.firstMatch.tap()
      let latest = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'plan-'"))
        .firstMatch
      XCTAssertTrue(latest.waitForExistence(timeout: 5))
      let row = app.buttons[latest.identifier]
      if fromSession {
        swipe(row)
        app.alerts.buttons["保留"].tap()
        XCTAssertTrue(row.exists)
        app.navigationBars["项目计划"].buttons.firstMatch.tap()
        app.buttons["会话"].tap()
        XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 5))
        row.swipeRight()
        XCTAssertTrue(menu.wait(for: \.isHittable, toEqual: true, timeout: 5))
        app.buttons["会话"].tap()
      }
      swipe(row)
      app.alerts.buttons["取消并清除"].tap()
      XCTAssertTrue(row.waitForNonExistence(timeout: 5))
      if !fromSession {
        app.navigationBars["项目计划"].buttons.firstMatch.tap()
        app.buttons["会话"].tap()
        XCTAssertFalse(row.exists)
      }
      app.buttons["项目"].tap()
      history()
      XCTAssertFalse(row.exists)
    }
  }

  @MainActor
  func testTemplateRowEditing() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.buttons["设置"].waitForExistence(timeout: 10))
    app.buttons["设置"].tap()
    app.buttons["任务模板"].tap()
    let row = app.buttons["代码审查"].firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 5))
    XCTAssertFalse(app.staticTexts["修改"].exists)
    row.tap()
    let title = app.textFields["模板名称"]
    XCTAssertTrue(title.waitForExistence(timeout: 5))
    XCTAssertEqual(title.value as? String, "代码审查")
    app.buttons["取消"].tap()
    row.swipeLeft()
    app.buttons["修改"].firstMatch.tap()
    XCTAssertTrue(title.waitForExistence(timeout: 5))
    XCTAssertEqual(title.value as? String, "代码审查")
    app.buttons["取消"].tap()
  }

  @MainActor
  func testReviewMembership() {
    continueAfterFailure = false
    let app = XCUIApplication()
    let preset = "项目架构评审与修正"
    let custom = "Global" + String(UUID().uuidString.prefix(6))
    func openSettings() {
      app.launch()
      XCTAssertTrue(app.buttons["设置"].waitForExistence(timeout: 10))
      app.buttons["设置"].tap()
      app.buttons["多阶段配置"].tap()
      app.buttons["reviewProject"].tap()
      app.buttons["codex-mobile"].firstMatch.tap()
      XCTAssertTrue(app.buttons["defaultReviewTemplate"].waitForExistence(timeout: 5))
    }

    openSettings()
    app.buttons["defaultReviewTemplate"].tap()
    app.buttons[preset].firstMatch.tap()
    app.buttons["管理项目模板"].tap()
    let toggle = app.switches[preset].firstMatch
    XCTAssertTrue(toggle.waitForExistence(timeout: 5))
    XCTAssertEqual(toggle.value as? String, "1")
    toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.5)).tap()
    XCTAssertEqual(toggle.value as? String, "0")
    app.navigationBars["多阶段模板"].buttons.firstMatch.tap()

    let create = app.buttons["新建多阶段模板"]
    if !create.isHittable { app.swipeUp() }
    create.tap()
    let automatic = app.switches["默认加入项目"].firstMatch
    automatic.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.5)).tap()
    let title = app.textFields["模板名称"]
    title.tap()
    title.typeText(custom)
    let prompt = app.textFields["例如优先检查离线操作和数据一致性"]
    prompt.tap()
    prompt.typeText("fixture")
    app.buttons["保存"].tap()
    let add = app.buttons["addReviewTemplate"]
    if !add.isHittable { app.swipeDown() }
    add.tap()
    app.buttons[custom].firstMatch.tap()
    app.navigationBars["多阶段配置"].buttons["完成"].tap()

    app.launch()
    let menu = app.buttons["codex-mobile 项目菜单"].firstMatch
    XCTAssertTrue(menu.wait(for: \.isHittable, toEqual: true, timeout: 10))
    menu.tap()
    app.buttons["项目计划"].tap()
    for mode in ["项目体检", "定期体检"] {
      app.buttons[mode].tap()
      XCTAssertFalse(app.buttons["模板 · " + preset].exists)
      app.buttons["chooseReviewTemplate"].tap()
      XCTAssertTrue(app.buttons[custom].waitForExistence(timeout: 5))
      XCTAssertFalse(app.buttons[preset].exists)
      app.buttons[custom].tap()
      XCTAssertTrue(app.buttons["模板 · " + custom].waitForExistence(timeout: 5))
      app.navigationBars[mode].buttons["取消"].tap()
    }

    openSettings()
    add.tap()
    app.buttons[preset].firstMatch.tap()
    app.buttons["defaultReviewTemplate"].tap()
    XCTAssertTrue(app.buttons[preset].waitForExistence(timeout: 5))
    app.buttons["标准流程"].tap()
  }

  @MainActor
  func testPlanHelp() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    let menu = app.buttons["codex-mobile 项目菜单"]
    XCTAssertTrue(menu.waitForExistence(timeout: 10))
    menu.tap()
    app.buttons["项目计划"].tap()
    for mode in ["项目体检", "定期体检"] {
      app.buttons[mode].tap()
      let form = app.navigationBars[mode]
      let focus = app.textFields.firstMatch
      focus.tap()
      focus.typeText("sync")
      form.buttons[mode + "说明"].tap()
      let help = app.navigationBars[mode + "说明"]
      XCTAssertTrue(help.waitForExistence(timeout: 5))
      let specific = app.staticTexts[mode == "定期体检" ? "检查间隔" : "增量体检"]
      if !specific.exists { app.swipeUp() }
      XCTAssertTrue(specific.exists)
      let topics = app.segmentedControls.firstMatch
      topics.buttons["项目模板"].tap()
      XCTAssertTrue(app.staticTexts["笔记应用 · 离线同步"].waitForExistence(timeout: 3))
      topics.buttons["多阶段模板"].tap()
      XCTAssertTrue(app.staticTexts["1 · 只读体检"].waitForExistence(timeout: 3))
      XCTAssertTrue(app.staticTexts["2 · 设计与讨论"].exists)
      let goal = app.staticTexts["3 · Goal 执行"]
      if !goal.exists { app.swipeUp() }
      XCTAssertTrue(goal.exists)
      help.buttons["完成"].tap()
      XCTAssertTrue(form.waitForExistence(timeout: 5))
      XCTAssertEqual(focus.value as? String, "sync")
      form.buttons["取消"].tap()
    }
    XCTAssertFalse(app.staticTexts["下次体检"].exists)
  }

  @MainActor
  func testPlan() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    let menu = app.buttons["codex-mobile 项目菜单"]
    XCTAssertTrue(menu.waitForExistence(timeout: 10))
    menu.tap()
    app.buttons["项目计划"].tap()
    app.buttons["项目体检"].tap()
    app.buttons["开始体检"].tap()
    reviewAndExecute(app, first: "样例分组", second: "样例排序")
  }

  @MainActor
  func testFeaturePresetCopy() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    let copy = "新功能发掘与建议 · 副本"
    app.launch()
    XCTAssertTrue(app.buttons["设置"].waitForExistence(timeout: 10))
    app.buttons["设置"].tap()
    app.buttons["多阶段配置"].tap()
    app.buttons["preset.feature-discovery"].tap()
    let saveAs = app.buttons["另存为模板"].firstMatch
    if !saveAs.isHittable { app.swipeUp() }
    XCTAssertTrue(saveAs.wait(for: \.isHittable, toEqual: true, timeout: 4))
    saveAs.tap()
    let title = app.textFields["模板名称"]
    XCTAssertTrue(title.waitForExistence(timeout: 5))
    XCTAssertEqual(title.value as? String, copy)
    title.tap()
    title.typeText(String(UUID().uuidString.prefix(6)))
    let saved = try XCTUnwrap(title.value as? String)
    XCTAssertNotEqual(saved, copy)
    app.buttons["保存"].tap()
    app.navigationBars["多阶段配置"].buttons["完成"].tap()

    app.launch()
    let menu = app.buttons["codex-mobile 项目菜单"].firstMatch
    XCTAssertTrue(menu.wait(for: \.isHittable, toEqual: true, timeout: 10))
    menu.tap()
    app.buttons["项目计划"].tap()
    app.buttons["项目体检"].tap()
    app.buttons["chooseReviewTemplate"].tap()
    app.buttons[saved].tap()
    let start = app.buttons["开始体检"]
    if !start.isHittable { app.swipeUp() }
    start.tap()
    reviewAndExecute(app, first: "样例提醒", second: "样例搜索")
  }

  @MainActor
  func testReviewPresets() {
    continueAfterFailure = false
    let app = XCUIApplication()
    let feature = "新功能发掘与建议"
    let architecture = "项目架构评审与修正"
    func apply(_ name: String, to project: String) {
      app.buttons["reviewProject"].tap()
      app.buttons[project].firstMatch.tap()
      let picker = app.buttons["defaultReviewTemplate"]
      XCTAssertTrue(picker.wait(for: \.isHittable, toEqual: true, timeout: 5))
      picker.tap()
      app.buttons[name].firstMatch.tap()
      XCTAssertTrue(picker.label.contains(name) || (picker.value as? String) == name)
    }

    app.launch()
    XCTAssertTrue(app.buttons["设置"].waitForExistence(timeout: 10))
    app.buttons["设置"].tap()
    app.buttons["多阶段配置"].tap()
    XCTAssertTrue(app.buttons["preset.feature-discovery"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["preset.architecture-review"].exists)
    XCTAssertTrue(app.buttons["preset.interaction-optimization"].exists)
    apply("交互优化建议", to: "codex-mobile")
    apply(feature, to: "Desktop example")
    apply(architecture, to: "codex-mobile")
    app.navigationBars["多阶段配置"].buttons["完成"].tap()

    for (project, expected) in [("Desktop example", feature), ("codex-mobile", architecture)] {
      app.launch()
      let menu = app.buttons[project + " 项目菜单"].firstMatch
      XCTAssertTrue(menu.wait(for: \.isHittable, toEqual: true, timeout: 10))
      menu.tap()
      app.buttons["项目计划"].tap()
      app.buttons["项目体检"].tap()
      XCTAssertTrue(app.buttons["模板 · " + expected].firstMatch.waitForExistence(timeout: 5))
      if expected == feature {
        app.buttons["chooseReviewTemplate"].tap()
        app.buttons["标准流程"].tap()
        XCTAssertFalse(app.buttons["模板 · " + expected].firstMatch.exists)
        app.navigationBars["项目体检"].buttons["取消"].tap()
        app.buttons["定期体检"].tap()
        XCTAssertTrue(app.buttons["模板 · " + expected].firstMatch.waitForExistence(timeout: 5))
        continue
      }
      let start = app.buttons["开始体检"]
      if !start.isHittable { app.swipeUp() }
      start.tap()
      reviewAndExecute(app, first: "样例解耦", second: "样例分层")
    }
  }

  @MainActor
  func testInteractionPreset() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    let menu = app.buttons["codex-mobile 项目菜单"]
    XCTAssertTrue(menu.wait(for: \.isHittable, toEqual: true, timeout: 10))
    menu.tap()
    app.buttons["项目计划"].tap()
    app.buttons["项目体检"].tap()
    app.buttons["chooseReviewTemplate"].tap()
    app.buttons["交互优化建议"].tap()
    XCTAssertTrue(app.buttons["模板 · 交互优化建议"].waitForExistence(timeout: 5))
    let start = app.buttons["开始体检"]
    if !start.isHittable { app.swipeUp() }
    start.tap()
    reviewAndExecute(app, first: "样例保留输入", second: "样例防误触") {
      let retry = app.buttons["重试保存"]
      if !retry.isHittable { app.swipeUp() }
      XCTAssertTrue(retry.wait(for: \.isHittable, toEqual: true, timeout: 5))
      retry.tap()
      XCTAssertTrue(app.staticTexts["保留的内容已提交"].waitForExistence(timeout: 5))
    }
  }

  @MainActor
  private func reviewAndExecute(
    _ app: XCUIApplication, first: String, second: String, preview: () -> Void = {}
  ) {
    let pick = app.buttons["选择" + first].firstMatch
    XCTAssertTrue(pick.waitForExistence(timeout: 12))
    pick.tap()
    app.buttons["采纳到待办（1）"].tap()
    XCTAssertTrue(pick.waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.buttons["选择" + second].exists)
    XCTAssertFalse(app.buttons["选择并排序已通过的设计（1）"].exists)
    let design = app.buttons["为待办生成设计（1）"]
    XCTAssertTrue(design.waitForExistence(timeout: 6))
    design.tap()
    let version = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "第 1 版待确认"))
      .firstMatch
    XCTAssertTrue(version.waitForExistence(timeout: 10))
    version.tap()
    preview()
    let approve = app.buttons["通过设计"]
    if !approve.isHittable { app.swipeUp() }
    if !approve.isHittable { app.swipeUp() }
    approve.tap()
    let approved = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "设计已通过"))
      .firstMatch
    if !approved.isHittable { app.swipeDown() }
    XCTAssertTrue(approved.waitForExistence(timeout: 6))
    app.swipeDown()
    let order = app.buttons["选择并排序已通过的设计（1）"]
    XCTAssertTrue(order.waitForExistence(timeout: 5))
    order.tap()
    let start = app.buttons["开始执行 /goal（1）"]
    start.tap()
    app.alerts.buttons["取消"].tap()
    XCTAssertTrue(start.wait(for: \.isHittable, toEqual: true, timeout: 5))
    start.tap()
    app.buttons["批准并执行"].tap()
    XCTAssertTrue(app.staticTexts["模拟已完成，等待发布核验"].firstMatch.waitForExistence(timeout: 12))
  }

  @MainActor
  func testScheduledReview() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    let menu = app.buttons["codex-mobile 项目菜单"]
    XCTAssertTrue(menu.waitForExistence(timeout: 10))
    menu.tap()
    app.buttons["项目计划"].tap()
    app.buttons["定期体检"].tap()
    app.buttons["管理多阶段模板"].tap()
    app.buttons["新建多阶段模板"].tap()
    let name = "Review" + String(UUID().uuidString.prefix(6))
    let title = app.textFields["模板名称"]
    title.tap()
    title.typeText(name)
    let prompt = app.textFields["例如优先检查离线操作和数据一致性"]
    prompt.tap()
    prompt.typeText("fixture")
    app.buttons["保存"].tap()
    app.navigationBars["多阶段模板"].buttons.firstMatch.tap()
    app.buttons["chooseReviewTemplate"].tap()
    app.buttons[name].tap()
    let start = app.buttons["开启定期体检"]
    if !start.exists { app.swipeUp() }
    XCTAssertTrue(start.waitForExistence(timeout: 5))
    if !start.isHittable { app.swipeUp() }
    start.tap()
    let next = app.staticTexts["下次体检"].firstMatch
    XCTAssertTrue(next.waitForExistence(timeout: 6))
    app.buttons["定期体检"].tap()
    let template = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
    XCTAssertTrue(template.waitForExistence(timeout: 6))
    let stop = app.buttons["关闭定期体检"]
    if !stop.exists { app.swipeDown() }
    XCTAssertTrue(stop.waitForExistence(timeout: 6))
    if !stop.isHittable { app.swipeUp() }
    stop.tap()
    XCTAssertTrue(app.buttons["定期体检"].waitForExistence(timeout: 5))
    XCTAssertTrue(next.waitForNonExistence(timeout: 6))
  }

  @MainActor
  func testOptionalGlobalTemplate() {
    continueAfterFailure = false
    let app = XCUIApplication()
    let name = "Global" + String(UUID().uuidString.prefix(6))
    app.launch()
    XCTAssertTrue(app.buttons["设置"].waitForExistence(timeout: 10))
    app.buttons["设置"].tap()
    app.buttons["任务模板"].tap()
    app.buttons["新建任务模板"].tap()
    let toggle = app.switches["默认加入项目"].firstMatch
    XCTAssertTrue(toggle.waitForExistence(timeout: 5))
    toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.5)).tap()
    let title = app.textFields["模板名称"]
    title.tap()
    title.typeText(name)
    let prompt = app.textViews.firstMatch
    prompt.tap()
    prompt.typeText("optional prompt")
    app.buttons["保存"].tap()
    app.navigationBars["任务模板"].buttons["完成"].tap()
    app.launch()
    let menu = app.buttons["codex-mobile 项目菜单"].firstMatch
    XCTAssertTrue(menu.wait(for: \.isHittable, toEqual: true, timeout: 10))
    menu.tap()
    app.buttons["从模板创建任务"].tap()
    let manage = app.buttons["管理项目模板"].firstMatch
    XCTAssertTrue(manage.waitForExistence(timeout: 5))
    let pick = app.collectionViews.buttons[name].firstMatch
    XCTAssertFalse(pick.exists)
    manage.tap()
    let add = app.switches[name].firstMatch
    if !add.isHittable { app.swipeUp() }
    XCTAssertTrue(add.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertEqual(add.value as? String, "0")
    add.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.5)).tap()
    app.navigationBars["项目模板"].buttons.firstMatch.tap()
    if !pick.isHittable { app.swipeUp() }
    XCTAssertTrue(pick.wait(for: \.isHittable, toEqual: true, timeout: 5))
    pick.tap()
    let input = app.descendants(matching: .any)["composer"].firstMatch
    XCTAssertTrue(input.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertEqual(input.value as? String, "optional prompt")
  }

  @MainActor
  func testProjectTemplates() {
    continueAfterFailure = false
    let app = XCUIApplication()
    let local = "Local" + String(UUID().uuidString.prefix(6))
    let global = "代码审查"
    func open(_ project: String, _ action: String) {
      let menu = app.buttons[project + " 项目菜单"].firstMatch
      XCTAssertTrue(menu.wait(for: \.isHittable, toEqual: true, timeout: 10))
      menu.tap()
      app.buttons[action].tap()
    }
    func toggleGlobal(_ enabled: Bool) {
      let toggle = app.switches[global].firstMatch
      XCTAssertTrue(toggle.waitForExistence(timeout: 4))
      XCTAssertEqual(toggle.value as? String, enabled ? "0" : "1")
      toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.5)).tap()
      XCTAssertEqual(toggle.value as? String, enabled ? "1" : "0")
    }

    app.launch()
    open("codex-mobile", "管理项目模板")
    toggleGlobal(false)
    app.buttons["新建任务模板"].tap()
    let name = app.textFields["模板名称"]
    name.tap()
    name.typeText(local)
    let prompt = app.textViews.firstMatch
    prompt.tap()
    prompt.typeText("local prompt")
    app.buttons["保存"].tap()
    XCTAssertTrue(app.buttons[local].firstMatch.waitForExistence(timeout: 5))

    app.launch()
    open("Desktop example", "从模板创建任务")
    XCTAssertTrue(app.collectionViews.buttons[global].firstMatch.waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons[local].firstMatch.exists)

    app.launch()
    open("codex-mobile", "从模板创建任务")
    let pick = app.collectionViews.buttons[local].firstMatch
    XCTAssertTrue(pick.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertFalse(app.collectionViews.buttons[global].firstMatch.exists)
    pick.tap()
    let input = app.descendants(matching: .any)["composer"].firstMatch
    XCTAssertTrue(input.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertEqual(input.value as? String, "local prompt")
    app.buttons["任务模板"].tap()
    XCTAssertTrue(pick.waitForExistence(timeout: 4))
    XCTAssertFalse(app.collectionViews.buttons[global].firstMatch.exists)
    XCTAssertFalse(app.buttons["项目体检"].exists)
    app.buttons["管理项目模板"].tap()
    toggleGlobal(true)
    app.navigationBars["项目模板"].buttons.firstMatch.tap()
    app.collectionViews.buttons[global].firstMatch.tap()
    XCTAssertTrue(input.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertTrue((input.value as? String)?.hasPrefix("local prompt\n\n请审查") == true)
  }

  @MainActor
  func testTemplateFlow() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    let create = app.buttons["新建会话"].firstMatch
    XCTAssertTrue(create.wait(for: \.isHittable, toEqual: true, timeout: 10))
    create.tap()
    let input = app.descendants(matching: .any)["composer"].firstMatch
    XCTAssertTrue(input.wait(for: \.isHittable, toEqual: true, timeout: 5))
    let names = ["代码审查", "分析项目架构", "总结最近提交", "检查测试覆盖", "完善项目文档"]
    let buttons = names.map { app.buttons[$0].firstMatch }
    XCTAssertTrue(buttons.allSatisfy { $0.isHittable })
    let frames = buttons.map(\.frame)
    XCTAssertLessThan(frames[0].width, frames[1].width)
    var sharedRow = false
    for (current, next) in zip(frames, frames.dropFirst()) {
      if abs(current.midY - next.midY) < 1 {
        XCTAssertLessThan(current.maxX, next.minX)
        sharedRow = true
      } else {
        XCTAssertLessThan(current.maxY, next.minY)
      }
    }
    XCTAssertTrue(sharedRow)
    if frames.reduce(0, { $0 + $1.width }) > app.frame.width {
      XCTAssertLessThan(frames[0].maxY, frames[4].minY)
    }
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "template-flow"
    shot.lifetime = .keepAlways
    add(shot)
    buttons[4].tap()
    XCTAssertTrue((input.value as? String)?.contains("完善项目文档") == true)
    XCTAssertFalse(buttons[0].exists)
  }

  @MainActor
  func testTemplateDraft() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    let menu = app.buttons["codex-mobile 项目菜单"]
    XCTAssertTrue(menu.waitForExistence(timeout: 10))
    menu.tap()
    app.buttons["从模板创建任务"].tap()
    let pick = app.collectionViews.buttons["总结最近提交"].firstMatch
    XCTAssertTrue(pick.wait(for: \.isHittable, toEqual: true, timeout: 5))
    pick.tap()
    let input = app.descendants(matching: .any)["composer"].firstMatch
    XCTAssertTrue(input.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertTrue((input.value as? String)?.contains("最近 10 次") == true)
    app.buttons["任务模板"].tap()
    app.collectionViews.buttons["代码审查"].firstMatch.tap()
    XCTAssertTrue(input.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertTrue((input.value as? String)?.contains("只分析") == true)
    XCTAssertTrue((input.value as? String)?.contains("最近 10 次") == true)
    XCTAssertTrue(app.buttons["发送"].isEnabled)
  }
}
