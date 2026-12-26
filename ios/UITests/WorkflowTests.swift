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
