import XCTest

final class WorkflowTests: XCTestCase {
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
    let pick = app.buttons["选择样例分组"].firstMatch
    XCTAssertTrue(pick.waitForExistence(timeout: 12))
    pick.tap()
    app.buttons["采纳到待办（1）"].tap()
    XCTAssertTrue(pick.waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.buttons["选择样例排序"].exists)
    let design = app.buttons["为待办生成设计（1）"]
    XCTAssertTrue(design.waitForExistence(timeout: 6))
    design.tap()
    let version = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "第 1 版待确认"))
      .firstMatch
    XCTAssertTrue(version.waitForExistence(timeout: 10))
    version.tap()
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
    app.buttons["开始执行 /goal（1）"].tap()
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
  func testTemplateDraft() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    let menu = app.buttons["codex-mobile 项目菜单"]
    XCTAssertTrue(menu.waitForExistence(timeout: 10))
    menu.tap()
    app.buttons["从模板创建任务"].tap()
    let pick = app.buttons["总结最近提交"].firstMatch
    XCTAssertTrue(pick.waitForExistence(timeout: 4))
    pick.tap()
    let input = app.descendants(matching: .any)["composer"].firstMatch
    XCTAssertTrue(input.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertTrue((input.value as? String)?.contains("最近 10 次") == true)
    app.buttons["任务模板"].tap()
    app.buttons["代码审查"].firstMatch.tap()
    XCTAssertTrue(input.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertTrue((input.value as? String)?.contains("只分析") == true)
    XCTAssertTrue((input.value as? String)?.contains("最近 10 次") == true)
    XCTAssertTrue(app.buttons["发送"].isEnabled)
  }
}
