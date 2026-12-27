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
      if !row.isHittable { app.swipeUp() }
      XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 5))
      row.swipeLeft()
      let cancel = app.buttons["取消"].firstMatch
      XCTAssertTrue(cancel.wait(for: \.isHittable, toEqual: true, timeout: 3))
      cancel.tap()
      XCTAssertTrue(app.alerts["取消并清除计划？"].waitForExistence(timeout: 3))
    }

    history()
    for fromSession in [true, false] {
      app.buttons["多阶段任务"].tap()
      app.buttons["开始多阶段任务"].tap()
      // The second scan must offer the same proposals again.
      XCTAssertTrue(app.buttons["选择样例分组"].firstMatch.waitForExistence(timeout: 10))
      app.navigationBars.buttons.firstMatch.tap()
      let latest = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'plan-'"))
        .firstMatch
      if !latest.isHittable { app.swipeUp() }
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
  func testReviewMembership() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    let preset = "项目架构评审与修正"
    func open(_ project: String) {
      app.launch()
      let menu = app.buttons[project + " 项目菜单"].firstMatch
      XCTAssertTrue(menu.wait(for: \.isHittable, toEqual: true, timeout: 10))
      menu.tap()
      app.buttons["项目计划"].tap()
      XCTAssertTrue(app.navigationBars["项目计划"].waitForExistence(timeout: 5))
    }

    open("codex-mobile")
    let row = app.buttons[preset].firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 5))
    XCTAssertFalse(app.switches[preset].exists)
    XCTAssertFalse(app.buttons["addReviewTemplate"].exists)
    row.swipeLeft()
    app.buttons["修改"].firstMatch.tap()
    let title = app.textFields["模板名称"]
    XCTAssertTrue(title.waitForExistence(timeout: 5))
    XCTAssertEqual(title.value as? String, preset)
    title.tap()
    title.typeText("Test")
    let renamed = try XCTUnwrap(title.value as? String)
    XCTAssertNotEqual(renamed, preset)
    app.buttons["保存"].tap()
    let edited = app.buttons[renamed].firstMatch
    XCTAssertTrue(edited.waitForExistence(timeout: 5))
    XCTAssertFalse(row.exists)
    edited.swipeLeft()
    app.buttons["复制"].firstMatch.tap()
    XCTAssertTrue(title.waitForExistence(timeout: 5))
    let copy = renamed + " · 副本"
    XCTAssertEqual(title.value as? String, copy)
    app.buttons["保存"].tap()
    XCTAssertTrue(app.buttons[copy].firstMatch.waitForExistence(timeout: 5))
    edited.swipeLeft()
    app.buttons["删除"].firstMatch.tap()
    XCTAssertTrue(edited.waitForNonExistence(timeout: 5))
    open("Desktop example")
    XCTAssertTrue(row.waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons[copy].firstMatch.exists)
    open("codex-mobile")
    XCTAssertFalse(row.exists)
    XCTAssertFalse(edited.exists)
    app.buttons["普通任务"].tap()
    let chip = app.buttons[copy].firstMatch
    XCTAssertTrue(chip.waitForExistence(timeout: 5))
    XCTAssertFalse(row.exists)
    if !chip.isHittable { app.swipeUp() }
    chip.tap()
    XCTAssertTrue(app.buttons["模板 · " + copy].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["chooseReviewTemplate"].exists)
    app.navigationBars["多阶段任务"].buttons["取消"].tap()
    XCTAssertTrue(app.buttons["任务模板"].waitForExistence(timeout: 4))
    app.buttons["任务模板"].tap()
    let list = app.collectionViews.buttons[copy].firstMatch
    if !list.isHittable { app.swipeUp() }
    XCTAssertTrue(list.waitForExistence(timeout: 5))
    XCTAssertFalse(app.collectionViews.buttons[preset].exists)
    list.tap()
    XCTAssertTrue(app.buttons["模板 · " + copy].waitForExistence(timeout: 5))
    open("codex-mobile")
    let duplicate = app.buttons[copy].firstMatch
    if !duplicate.isHittable { app.swipeUp() }
    duplicate.swipeLeft()
    app.buttons["删除"].firstMatch.tap()
    let restore = app.buttons["恢复已删除的预设和全局模板"]
    if !restore.isHittable { app.swipeUp() }
    restore.tap()
    XCTAssertTrue(row.waitForExistence(timeout: 4))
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
    for mode in ["多阶段任务", "定时多阶段任务"] {
      app.buttons[mode].tap()
      let form = app.navigationBars[mode]
      XCTAssertTrue(form.waitForExistence(timeout: 5))
      XCTAssertFalse(app.textFields.firstMatch.exists)
      XCTAssertFalse(app.staticTexts["分析范围"].exists)
      app.buttons["chooseReviewTemplate"].tap()
      app.buttons["reviewOption-preset.interaction-optimization"].tap()
      form.buttons[mode + "说明"].tap()
      let help = app.navigationBars[mode + "说明"]
      XCTAssertTrue(help.waitForExistence(timeout: 5))
      XCTAssertTrue(app.staticTexts["只分析新提交"].exists)
      XCTAssertTrue(app.staticTexts["1 · 生成提案（只读）"].waitForExistence(timeout: 3))
      help.buttons["完成"].tap()
      XCTAssertTrue(form.waitForExistence(timeout: 5))
      XCTAssertTrue(app.buttons["模板 · 交互优化建议"].exists)
      form.buttons["取消"].tap()
    }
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
    app.buttons["多阶段任务"].tap()
    app.buttons["开始多阶段任务"].tap()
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
    let added = app.buttons[saved].firstMatch
    if !added.isHittable { app.swipeUp() }
    added.tap()
    XCTAssertTrue(app.buttons["模板 · " + saved].waitForExistence(timeout: 5))
    let start = app.buttons["开始多阶段任务"]
    if !start.isHittable { app.swipeUp() }
    start.tap()
    reviewAndExecute(app, first: "样例提醒", second: "样例搜索")
  }

  @MainActor
  func testReviewPresets() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    let menu = app.buttons["codex-mobile 项目菜单"]
    XCTAssertTrue(menu.waitForExistence(timeout: 10))
    menu.tap()
    app.buttons["项目计划"].tap()
    for name in ["新功能发掘与建议", "项目架构评审与修正", "交互优化建议"] {
      XCTAssertTrue(app.buttons[name].waitForExistence(timeout: 5))
    }
    app.buttons["项目架构评审与修正"].tap()
    XCTAssertTrue(app.buttons["模板 · 项目架构评审与修正"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["chooseReviewTemplate"].exists)
    app.buttons["开始多阶段任务"].tap()
    reviewAndExecute(app, first: "样例解耦", second: "样例分层")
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
    app.buttons["普通任务"].tap()
    let suggestion = app.buttons["交互优化建议"].firstMatch
    XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
    if !suggestion.isHittable { app.swipeUp() }
    suggestion.tap()
    XCTAssertTrue(app.buttons["模板 · 交互优化建议"].waitForExistence(timeout: 5))
    let start = app.buttons["开始多阶段任务"]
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
    app.buttons["定时普通任务"].tap()
    let ordinary = app.buttons["开启定时普通任务"]
    XCTAssertTrue(ordinary.waitForExistence(timeout: 5))
    XCTAssertFalse(ordinary.isEnabled)
    app.buttons["从普通任务模板填入"].tap()
    app.buttons["总结最近提交"].firstMatch.tap()
    app.segmentedControls.buttons["每天"].tap()
    ordinary.tap()
    app.alerts.buttons["取消"].tap()
    ordinary.tap()
    app.alerts.buttons["确认"].tap()
    XCTAssertTrue(app.buttons["定时多阶段任务"].wait(for: \.isHittable, toEqual: true, timeout: 6))
    app.buttons["定时多阶段任务"].tap()
    app.buttons["chooseReviewTemplate"].tap()
    app.buttons["reviewOption-preset.interaction-optimization"].tap()
    let start = app.buttons["开启定时多阶段任务"]
    if !start.isHittable { app.swipeUp() }
    start.tap()
    XCTAssertTrue(app.buttons["定时普通任务"].wait(for: \.isHittable, toEqual: true, timeout: 6))
    app.buttons["定时普通任务"].tap()
    let stop = app.buttons["关闭定时普通任务"]
    XCTAssertTrue(stop.waitForExistence(timeout: 6))
    XCTAssertTrue((app.textFields.firstMatch.value as? String)?.contains("最近 10 次") == true)
    XCTAssertTrue(app.segmentedControls.buttons["每天"].isSelected)
    stop.tap()
    app.buttons["定时多阶段任务"].tap()
    XCTAssertTrue(app.buttons["模板 · 交互优化建议"].waitForExistence(timeout: 6))
    app.buttons["关闭定时多阶段任务"].tap()
    app.buttons["定时普通任务"].tap()
    XCTAssertTrue(ordinary.waitForExistence(timeout: 5))
    XCTAssertFalse(ordinary.isEnabled)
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
    // A partially visible row can be hittable while its switch is below the screen.
    app.swipeUp()
    XCTAssertTrue(add.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertEqual(add.value as? String, "0")
    add.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.5)).tap()
    XCTAssertEqual(add.value as? String, "1")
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
    XCTAssertFalse(app.collectionViews.buttons["交互优化建议"].exists)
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
    XCTAssertTrue(app.buttons["新功能发掘与建议"].exists)
    XCTAssertTrue(app.buttons["交互优化建议"].exists)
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
