import XCTest

final class Flow: XCTestCase {
  @MainActor
  func testDesktopHistory() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.staticTexts["UI 验证"].waitForExistence(timeout: 10))
    let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Desktop conversation"))
      .firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 8))
    row.tap()
    XCTAssertTrue(app.staticTexts["Earlier question"].waitForExistence(timeout: 8))
    XCTAssertTrue(app.staticTexts["Earlier answer"].waitForExistence(timeout: 8))
    XCTAssertFalse(app.staticTexts["Earlier progress"].exists)
    app.buttons["全过程"].firstMatch.tap()
    XCTAssertTrue(app.staticTexts["Earlier progress"].waitForExistence(timeout: 4))
  }
  @MainActor
  func testQueueAndHistory() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    // Only exercise the dedicated test host, never a user's projects.
    guard app.staticTexts["UI 验证"].waitForExistence(timeout: 10) else {
      XCTFail("Run ./dev.sh ui against the local fixture")
      return
    }
    app.buttons["新建会话"].firstMatch.tap()
    let alert = app.alerts.firstMatch
    alert.textFields.firstMatch.tap()
    alert.textFields.firstMatch.typeText("UI test")
    alert.buttons["创建"].tap()
    let input = app.descendants(matching: .any)["composer"].firstMatch
    XCTAssertTrue(input.waitForExistence(timeout: 8))
    input.tap()
    input.typeText("Hello")
    app.buttons["发送到任务队列"].tap()
    XCTAssertTrue(app.buttons["引导"].waitForExistence(timeout: 8))
    input.tap()
    input.typeText("Focus")
    app.buttons["引导"].tap()
    XCTAssertTrue(app.staticTexts["引导 · Focus"].waitForExistence(timeout: 5))
    input.tap()
    input.typeText("Next")
    app.buttons["发送到任务队列"].tap()
    let queue = app.buttons["waiting"]
    XCTAssertTrue(queue.waitForExistence(timeout: 5))
    queue.tap()
    app.buttons["取消排队"].firstMatch.tap()
    XCTAssertTrue(app.staticTexts["队列已清空"].waitForExistence(timeout: 5))
    app.buttons["完成"].tap()
    XCTAssertTrue(app.buttons["全过程"].waitForExistence(timeout: 28))
    app.buttons["全过程"].firstMatch.tap()
    XCTAssertTrue(app.buttons["仅总结"].waitForExistence(timeout: 4))
  }
}
