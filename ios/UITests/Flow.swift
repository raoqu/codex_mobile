import XCTest

final class Flow: XCTestCase {
  @MainActor
  private func checkReplyHeader(_ app: XCUIApplication, name: String = "二狗子") {
    XCTAssertTrue(app.staticTexts[name].firstMatch.exists)
    let time = NSPredicate(format: "label MATCHES '[0-9]{2}[.][0-9]{2} [0-9]{2}:[0-9]{2}'")
    XCTAssertTrue(app.staticTexts.matching(time).firstMatch.exists)
  }

  @MainActor
  private func sendFirstMessage(_ app: XCUIApplication, _ prompt: String) {
    let input = app.descendants(matching: .any)["composer"].firstMatch
    XCTAssertTrue(input.waitForExistence(timeout: 6))
    XCTAssertFalse(app.alerts.firstMatch.exists)
    let send = app.buttons["发送到任务队列"]
    XCTAssertFalse(send.isEnabled)
    input.tap()
    input.typeText(prompt)
    send.tap()
    XCTAssertTrue(app.staticTexts[prompt].firstMatch.waitForExistence(timeout: 8))
    XCTAssertTrue(app.staticTexts["Streaming"].waitForExistence(timeout: 8))
    XCTAssertFalse(app.staticTexts["未发送的草稿"].exists)
  }

  @MainActor
  private func capture(_ name: String) {
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = name
    shot.lifetime = .keepAlways
    add(shot)
  }

  @MainActor
  func testAppearance() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    let projects = app.staticTexts["UI 验证"]
    let settings = app.buttons["连接设置"]

    XCTAssertTrue(projects.waitForExistence(timeout: 10))
    XCTAssertFalse(app.buttons["开始第一个会话"].exists)
    XCTAssertFalse(app.buttons["项目调度"].exists)
    XCTAssertFalse(app.buttons["codex-mobile"].isEnabled)
    XCTAssertTrue(app.buttons["新建会话"].firstMatch.isEnabled)
    settings.tap()
    app.buttons["深色"].tap()
    XCTAssertTrue(app.buttons["深色"].wait(for: \.isSelected, toEqual: true, timeout: 4))
    capture("dark-settings")
    app.buttons["关闭"].tap()
    XCTAssertTrue(projects.wait(for: \.isHittable, toEqual: true, timeout: 5))
    capture("dark-projects")
    app.buttons["会话"].tap()
    let completed = app.buttons["completed-mac-desktop-test"]
    XCTAssertTrue(app.staticTexts["当前任务(2)"].wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertFalse(completed.exists)
    XCTAssertFalse(app.buttons["全部已读"].exists)
    XCTAssertFalse(
      app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '排队任务'")).firstMatch.exists)
    XCTAssertFalse(
      app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '最近完成'")).firstMatch.exists)
    XCTAssertFalse(app.staticTexts["暂无排队消息"].exists)
    XCTAssertFalse(app.staticTexts["暂无已完成的会话"].exists)
    capture("dark-sessions")
    let items = app.descendants(matching: .any)
    let columns = ["项目组", "项目", "会话", "执行中", "排队中"].map { items["overview-\($0)"].firstMatch }
    XCTAssertEqual(columns.map { $0.value as? String }, ["2", "2", "3", "2", "0"])
    XCTAssertEqual(columns.map { $0.frame.midX }, columns.map { $0.frame.midX }.sorted())
    let expand = app.buttons["展开项目分布"]
    let localGroup = items["distribution-UI 验证"].firstMatch
    XCTAssertTrue(expand.isHittable)
    XCTAssertFalse(localGroup.exists)
    expand.tap()
    XCTAssertTrue(localGroup.waitForExistence(timeout: 5))
    XCTAssertEqual(localGroup.value as? String, "1 个项目 · 0 个会话")
    XCTAssertEqual(items["distribution-Codex 项目"].firstMatch.value as? String, "1 个项目 · 3 个会话")
    capture("dark-distribution")
    app.buttons["收起项目分布"].tap()
    XCTAssertTrue(localGroup.waitForNonExistence(timeout: 4))
    app.buttons["设置"].tap()
    let project = app.buttons["默认项目"]
    XCTAssertTrue(project.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertEqual(project.value as? String, "自动选择最近项目")
    XCTAssertFalse(app.staticTexts["项目分布"].isHittable)
    XCTAssertFalse(columns[0].isHittable)
    XCTAssertFalse(app.buttons["share-automatic"].exists)
    let quota = app.buttons["weekly-quota"]
    XCTAssertTrue(quota.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertTrue((quota.value as? String)?.hasPrefix("61%，") == true)
    XCTAssertTrue((quota.value as? String)?.hasSuffix("后重置") == true)
    XCTAssertEqual(quota.frame.midX, app.frame.midX, accuracy: 2)
    XCTAssertLessThan(quota.frame.maxY, app.buttons["主机"].frame.minY)
    for title in app.staticTexts.matching(identifier: "设置").allElementsBoundByIndex {
      XCTAssertGreaterThan(title.frame.minY, quota.frame.maxY)
    }
    capture("dark-settings-tab")
    app.buttons["项目"].tap()
    let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Desktop conversation"))
      .firstMatch
    XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 5))
    row.tap()
    let answer = app.staticTexts["Earlier answer"]
    XCTAssertTrue(answer.waitForExistence(timeout: 8))
    capture("dark-chat")
    app.buttons["会话菜单"].tap()
    app.buttons["外观"].firstMatch.tap()
    app.buttons["浅色"].firstMatch.tap()
    XCTAssertTrue(answer.wait(for: \.isHittable, toEqual: true, timeout: 5))
    capture("light-chat")
    app.terminate()
    app.launch()
    XCTAssertTrue(projects.waitForExistence(timeout: 10))
    capture("light-projects")
    app.buttons["会话"].tap()
    XCTAssertTrue(app.staticTexts["当前任务(2)"].wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertTrue(completed.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertEqual(completed.value as? String, "已读")
    XCTAssertTrue(app.staticTexts["最近完成"].isHittable)
    XCTAssertFalse(app.staticTexts["最近完成(0)"].exists)
    capture("light-sessions")
    XCTAssertGreaterThan(expand.frame.midY, completed.frame.maxY)
    app.buttons["设置"].tap()
    XCTAssertTrue(project.wait(for: \.isHittable, toEqual: true, timeout: 5))
    capture("light-settings-tab")
    quota.tap()
    let reset = app.staticTexts["重置时间"]
    XCTAssertTrue(reset.waitForExistence(timeout: 4))
    XCTAssertTrue(app.staticTexts["上次更新"].exists)
    capture("weekly-quota-detail")
    quota.tap()
    XCTAssertTrue(reset.waitForNonExistence(timeout: 4))
    app.buttons["项目"].tap()
    XCTAssertTrue(settings.wait(for: \.isHittable, toEqual: true, timeout: 5))
    settings.tap()
    XCTAssertTrue(app.buttons["浅色"].wait(for: \.isSelected, toEqual: true, timeout: 5))
    app.buttons["跟随系统"].tap()
    XCTAssertTrue(app.buttons["跟随系统"].wait(for: \.isSelected, toEqual: true, timeout: 5))
    capture("system-settings")
    app.buttons["关闭"].tap()
  }

  @MainActor
  func testAssistantDisplayName() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.staticTexts["UI 验证"].waitForExistence(timeout: 10))
    let row = app.buttons["助手显示名称"]
    let dialog = app.alerts["助手显示名称"]
    let field = dialog.textFields.firstMatch
    func edit(_ current: String) {
      XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 5))
      XCTAssertEqual(row.value as? String, current)
      row.tap()
      XCTAssertTrue(field.waitForExistence(timeout: 5))
      field.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
    }
    func checkHistory(_ name: String) {
      let chat = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Desktop conversation'"))
        .firstMatch
      XCTAssertTrue(chat.wait(for: \.isHittable, toEqual: true, timeout: 8))
      chat.tap()
      XCTAssertTrue(app.staticTexts["Earlier answer"].waitForExistence(timeout: 8))
      checkReplyHeader(app, name: name)
      capture("reply-header-" + name)
      XCTAssertTrue(app.buttons["回放缓存"].firstMatch.isHittable)
      app.navigationBars.buttons.firstMatch.tap()
      XCTAssertTrue(chat.wait(for: \.isHittable, toEqual: true, timeout: 5))
    }

    let name = "Luna the Coding Assistant"
    app.buttons["设置"].tap()
    edit("二狗子")
    field.typeText("  " + name + "  ")
    dialog.buttons["保存"].tap()
    edit(name)
    XCTAssertEqual(field.value as? String, name)
    field.typeText("X")
    dialog.buttons["取消"].tap()
    XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertEqual(row.value as? String, name)
    app.terminate()
    app.launch()
    XCTAssertTrue(app.staticTexts["UI 验证"].waitForExistence(timeout: 10))
    checkHistory(name)

    app.buttons["设置"].tap()
    edit(name)
    field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: name.count) + " ")
    dialog.buttons["保存"].tap()
    XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertEqual(row.value as? String, "二狗子")
    app.buttons["项目"].tap()
    checkHistory("二狗子")
  }

  @MainActor
  func testAttachmentMenu() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.staticTexts["UI 验证"].waitForExistence(timeout: 10))
    app.buttons["new-chat-mac-p"].tap()
    let add = app.buttons["添加附件"]
    XCTAssertTrue(add.wait(for: \.isHittable, toEqual: true, timeout: 6))
    XCTAssertFalse(app.buttons["发送到任务队列"].isEnabled)
    add.tap()
    XCTAssertTrue(app.buttons["添加照片"].firstMatch.waitForExistence(timeout: 4))
    XCTAssertTrue(app.buttons["添加文件"].firstMatch.exists)
    capture("attachment-menu")
  }

  @MainActor
  func testMarkdownFile() throws {
    #if !targetEnvironment(simulator)
      throw XCTSkip("仅在隔离模拟器中分享测试文件")
    #endif
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.staticTexts["UI 验证"].waitForExistence(timeout: 10))
    let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Desktop conversation'"))
      .firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 8))
    row.tap()
    let plan = app.buttons["查看计划"].firstMatch
    XCTAssertTrue(plan.wait(for: \.isHittable, toEqual: true, timeout: 8))
    plan.tap()
    // The system keeps the originating document in the accessibility tree
    // behind both the share extension and the draft's preview sheet.
    func checkPreview(_ name: String) {
      let page = app.scrollViews[name].firstMatch
      let title = page.staticTexts["产品迭代计划"].firstMatch
      XCTAssertTrue(title.waitForExistence(timeout: 8))
      XCTAssertTrue(page.frame.intersects(title.frame))
      XCTAssertTrue(page.staticTexts["版本 1.1 · 进行中"].firstMatch.exists)
      let first = page.staticTexts["阶段"].firstMatch
      XCTAssertGreaterThan(title.frame.height, first.frame.height)
      XCTAssertGreaterThan(page.staticTexts["建议周次"].firstMatch.frame.minX, first.frame.maxX)
      XCTAssertFalse(page.staticTexts["# 产品迭代计划"].exists)
      capture(name)
    }
    checkPreview("markdown-file")
    XCTAssertTrue(app.buttons["存储到文件"].firstMatch.isHittable)
    let last = app.staticTexts["待验收"].firstMatch
    if !last.isHittable {
      app.staticTexts["建议周次"].firstMatch.swipeLeft()
      XCTAssertTrue(last.wait(for: \.isHittable, toEqual: true, timeout: 5))
      capture("markdown-file-wide")
      last.swipeRight()
    }
    let link = app.links["发布"].firstMatch
    XCTAssertTrue(link.wait(for: \.isHittable, toEqual: true, timeout: 5))
    link.tap()
    let target = app.staticTexts["阶段二 发布验收"].firstMatch
    XCTAssertTrue(target.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertFalse(app.staticTexts["产品迭代计划"].firstMatch.isHittable)
    app.buttons["分享或用其他应用打开"].firstMatch.tap()
    let create = openShareEntry(app)
    checkPreview("markdown-share")
    let page = app.scrollViews["markdown-share"].firstMatch
    XCTAssertLessThan(abs(create.frame.minY - page.frame.maxY), 8)
    create.swipeLeft()
    let preview = app.buttons["预览 迭代计划.md"].firstMatch
    XCTAssertTrue(preview.wait(for: \.isHittable, toEqual: true, timeout: 8))
    preview.tap()
    checkPreview("markdown-draft")
    app.buttons["draft-preview-done"].firstMatch.tap()
    XCTAssertTrue(preview.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertTrue(app.buttons["share-send"].firstMatch.isEnabled)
    app.navigationBars.buttons.firstMatch.tap()
  }

  @MainActor
  func testBackgroundCache() async throws {
    #if !targetEnvironment(simulator)
      throw XCTSkip("只在隔离模拟器验证后台接收")
    #endif
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.staticTexts["UI 验证"].waitForExistence(timeout: 12))
    app.buttons["新建会话"].firstMatch.tap()
    sendFirstMessage(app, "Silent example")
    app.navigationBars.buttons.firstMatch.tap()
    let sessions = app.buttons["会话"]
    XCTAssertTrue(sessions.wait(for: \.isHittable, toEqual: true, timeout: 5))
    sessions.tap()
    XCTAssertTrue(sessions.wait(for: \.isSelected, toEqual: true, timeout: 5))
    XCTAssertFalse(app.buttons["全部已读"].exists)
    XCUIDevice.shared.press(.home)
    // The fixture publishes its result twelve seconds after submission.
    try await Task.sleep(for: .seconds(18))
    app.activate()
    XCTAssertTrue(sessions.wait(for: \.isSelected, toEqual: true, timeout: 5))
    let result = app.buttons.matching(
      NSPredicate(format: "identifier BEGINSWITH 'completed-' AND value == '未读'")
    ).firstMatch
    XCTAssertTrue(result.wait(for: \.isHittable, toEqual: true, timeout: 8))
    result.tap()
    XCTAssertTrue(app.staticTexts["Silent result"].waitForExistence(timeout: 6))
    for title in ["静默报告", "查看 silent.png"] {
      let link = app.buttons[title].firstMatch
      XCTAssertTrue(link.wait(for: \.isHittable, toEqual: true, timeout: 6), title)
      link.tap()
      let image = title == "查看 silent.png"
      if image { photoMenu(app) }
      XCTAssertTrue(app.buttons["从 Mac 重新下载"].firstMatch.waitForExistence(timeout: 6), title)
      app.buttons[image ? "关闭预览" : "完成"].tap()
    }
    archiveExample(app, returningTo: "会话")
  }

  @MainActor
  func testSilentCacheAndVideo() throws {
    #if !targetEnvironment(simulator)
      throw XCTSkip("仅使用隔离的模拟器相册")
    #endif
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments += ["--verify-background"]
    app.launch()
    XCTAssertTrue(app.staticTexts["UI 验证"].waitForExistence(timeout: 12))
    app.buttons["设置"].tap()
    let settings = app.buttons["后台接收与缓存"]
    XCTAssertTrue(settings.wait(for: \.isHittable, toEqual: true, timeout: 6))
    settings.tap()
    let toggle = app.switches["静默接收并缓存"].firstMatch
    XCTAssertTrue(toggle.waitForExistence(timeout: 5))
    XCTAssertEqual(toggle.value as? String, "1")
    XCTAssertTrue(app.staticTexts["系统后台刷新"].firstMatch.exists)
    capture("background-settings")
    app.buttons["完成"].tap()
    app.buttons["项目"].tap()
    let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Desktop conversation"))
      .firstMatch
    XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 8))
    row.tap()
    let refresh = app.buttons["从 Mac 重新下载"].firstMatch
    for title in ["报告", "下载高清成品", "查看 参考图.PNG"] {
      let link = app.buttons[title].firstMatch
      if title == "查看 参考图.PNG" {
        app.scrollViews.firstMatch.swipeDown()
      }
      XCTAssertTrue(link.wait(for: \.isHittable, toEqual: true, timeout: 6), title)
      link.tap()
      if title != "报告" { photoMenu(app) }
      XCTAssertTrue(refresh.waitForExistence(timeout: 6), title)
      app.buttons[title == "报告" ? "完成" : "关闭预览"].tap()
    }
    let video = app.buttons["视频"].firstMatch
    XCTAssertTrue(video.wait(for: \.isHittable, toEqual: true, timeout: 6))
    video.tap()
    let save = app.buttons["保存到相册"].firstMatch
    XCTAssertTrue(save.wait(for: \.isHittable, toEqual: true, timeout: 8))
    XCTAssertTrue(app.buttons["存储到文件"].firstMatch.exists)
    capture("received-video")
    save.tap()
    let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let allow = system.alerts.firstMatch.buttons.matching(
      NSPredicate(format: "label BEGINSWITH 'Allow' OR label BEGINSWITH '允许'")
    ).firstMatch
    if allow.waitForExistence(timeout: 4) { allow.tap() }
    XCTAssertTrue(app.buttons["已保存"].firstMatch.waitForExistence(timeout: 12))
    capture("saved-video")
    app.buttons["完成"].tap()
  }

  @MainActor
  private func photoMenu(_ app: XCUIApplication) {
    let menu = app.buttons["图片操作"].firstMatch
    XCTAssertTrue(menu.wait(for: \.isHittable, toEqual: true, timeout: 8))
    menu.tap()
    XCTAssertTrue(app.buttons["保存到相册"].firstMatch.waitForExistence(timeout: 5))
  }

  @MainActor
  func testPhotoPreview() throws {
    #if !targetEnvironment(simulator)
      throw XCTSkip("仅使用隔离模拟器中的图片")
    #endif
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Desktop conversation'"))
      .firstMatch
    XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 10))
    row.tap()
    let photo = app.images["preview-image"].firstMatch
    let screen = app.frame
    let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    func openPhoto(_ label: String) {
      let link = app.buttons[label].firstMatch
      if label == "查看 参考图.PNG" { app.scrollViews.firstMatch.swipeDown() }
      XCTAssertTrue(link.wait(for: \.isHittable, toEqual: true, timeout: 5), label)
      link.tap()
      XCTAssertTrue(photo.waitForExistence(timeout: 8))
      XCTAssertTrue(app.navigationBars.allElementsBoundByIndex.allSatisfy { !$0.isHittable })
    }

    openPhoto("横图")
    capture("photo-width")
    XCTAssertEqual(photo.frame.width, screen.width, accuracy: 1)
    XCTAssertEqual(photo.frame.height, screen.width / 2, accuracy: 1)
    XCTAssertEqual(photo.frame.midY, screen.midY, accuracy: 1)
    center.doubleTap()
    capture("photo-height")
    XCTAssertEqual(photo.frame.height, screen.height, accuracy: 1)
    XCTAssertEqual(photo.frame.midX, screen.midX, accuracy: 2)
    center.press(
      forDuration: 0.08, thenDragTo: center.withOffset(CGVector(dx: -145, dy: 0)),
      withVelocity: .default, thenHoldForDuration: 0.25)
    capture("photo-pan")
    XCTAssertLessThan(photo.frame.midX, screen.midX - 10)
    center.doubleTap()
    XCTAssertEqual(photo.frame.width, screen.width, accuracy: 1)
    photo.pinch(withScale: 2, velocity: 2)
    XCTAssertGreaterThan(photo.frame.width, screen.width * 1.2)
    center.doubleTap()
    XCTAssertEqual(photo.frame.width, screen.width, accuracy: 1)
    center.press(forDuration: 0.7)
    XCTAssertTrue(app.buttons["保存到相册"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["分享"].firstMatch.isHittable)
    XCTAssertTrue(app.buttons["存储到文件"].firstMatch.isHittable)
    capture("photo-actions")
    app.buttons["关闭预览"].firstMatch.tap()
    XCTAssertTrue(photo.waitForNonExistence(timeout: 5))

    openPhoto("下载高清成品")
    capture("photo-native")
    let scale = XCUIScreen.main.screenshot().image.scale
    XCTAssertEqual(photo.frame.width, 256 / scale, accuracy: 1)
    XCTAssertEqual(photo.frame.midX, screen.midX, accuracy: 1)
    XCTAssertEqual(photo.frame.midY, screen.midY, accuracy: 1)
    center.doubleTap()
    XCTAssertEqual(photo.frame.height, screen.height, accuracy: 1)
    center.doubleTap()
    XCTAssertEqual(photo.frame.width, 256 / scale, accuracy: 1)
    center.tap()
    XCTAssertTrue(photo.waitForNonExistence(timeout: 5))

    openPhoto("查看 参考图.PNG")
    capture("photo-long")
    XCTAssertEqual(photo.frame.minY, 0, accuracy: 1)
    XCTAssertEqual(photo.frame.width, screen.width, accuracy: 1)
    center.doubleTap()
    XCTAssertEqual(photo.frame.height, screen.height, accuracy: 1)
    XCTAssertEqual(photo.frame.width, screen.height / 4, accuracy: 1)
    center.doubleTap()
    XCTAssertEqual(photo.frame.width, screen.width, accuracy: 1)
    app.swipeUp()
    XCTAssertLessThan(photo.frame.minY, -10)
    pullSlowlyToTop(app, photo: photo)
    center.press(
      forDuration: 0.08, thenDragTo: center.withOffset(CGVector(dx: 0, dy: 55)),
      withVelocity: .slow, thenHoldForDuration: 0.3)
    XCTAssertEqual(photo.frame.minY, 0, accuracy: 1)
    app.swipeDown(velocity: .fast)
    XCTAssertTrue(photo.waitForNonExistence(timeout: 5))
  }

  @MainActor
  private func pullSlowlyToTop(_ app: XCUIApplication, photo: XCUIElement) {
    let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
    let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
    for _ in 0..<5 {
      if photo.frame.minY >= -1 { break }
      start.press(
        forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.25)
      XCTAssertTrue(photo.exists)
    }
    XCTAssertEqual(photo.frame.minY, 0, accuracy: 1)
  }

  @MainActor
  func testZoomedPhotoPull() throws {
    #if !targetEnvironment(simulator)
      throw XCTSkip("仅使用隔离模拟器中的图片")
    #endif
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Desktop conversation'"))
      .firstMatch
    XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 10))
    row.tap()
    let wide = app.buttons["横图"].firstMatch
    let photo = app.images["preview-image"].firstMatch
    let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    func openWidePhoto() {
      XCTAssertTrue(wide.wait(for: \.isHittable, toEqual: true, timeout: 8))
      wide.tap()
      XCTAssertTrue(photo.waitForExistence(timeout: 8))
      center.doubleTap()
      XCTAssertEqual(photo.frame.height, app.frame.height, accuracy: 1)
    }

    openWidePhoto()
    app.pinch(withScale: 2, velocity: 2)
    let zoomed = photo.frame.size
    XCTAssertGreaterThan(zoomed.height, app.frame.height * 1.5)
    app.swipeUp(velocity: .fast)
    XCTAssertLessThan(photo.frame.minY, -app.frame.height * 0.45)
    // Lifting before reaching the edge must not close the image as it coasts.
    app.swipeDown(velocity: .fast)
    XCTAssertTrue(photo.exists)
    pullSlowlyToTop(app, photo: photo)
    center.press(
      forDuration: 0.05, thenDragTo: center.withOffset(CGVector(dx: 0, dy: 260)),
      withVelocity: .slow, thenHoldForDuration: 0.25)
    XCTAssertEqual(photo.frame.minY, 0, accuracy: 1)
    XCTAssertEqual(photo.frame.height, zoomed.height, accuracy: 1)
    // Start inside the image, then cross the top edge in a single fast pull.
    center.press(
      forDuration: 0.05, thenDragTo: center.withOffset(CGVector(dx: 0, dy: -90)),
      withVelocity: .slow, thenHoldForDuration: 0.25)
    XCTAssertLessThan(photo.frame.minY, -30)
    app.swipeDown(velocity: .fast)
    XCTAssertTrue(photo.waitForNonExistence(timeout: 5))

    openWidePhoto()
    app.swipeDown(velocity: .fast)
    XCTAssertTrue(photo.waitForNonExistence(timeout: 5))
  }

  @MainActor
  func testPhotoExportAndShare() throws {
    #if !targetEnvironment(simulator)
      throw XCTSkip("仅在隔离模拟器中打开导出和分享面板")
    #endif
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Desktop conversation'"))
      .firstMatch
    XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 10))
    row.tap()
    let wide = app.buttons["横图"].firstMatch
    XCTAssertTrue(wide.wait(for: \.isHittable, toEqual: true, timeout: 8))
    wide.tap()
    photoMenu(app)
    app.buttons["存储到文件"].firstMatch.tap()
    let save = app.buttons.matching(
      NSPredicate(format: "label == 'Save' OR label == '存储' OR label == '保存'")
    ).firstMatch
    XCTAssertTrue(save.waitForExistence(timeout: 10))
    capture("photo-files")
    let local = app.otherElements.matching(
      NSPredicate(format: "identifier CONTAINS 'com.apple.FileProvider.LocalStorage'")
    ).firstMatch
    if local.exists {
      save.tap()
    } else {
      app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.03)).press(
        forDuration: 0.1,
        thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)))
    }
    XCTAssertTrue(save.waitForNonExistence(timeout: 8))
    if app.buttons["图片操作"].firstMatch.isHittable { photoMenu(app) }
    let share = app.buttons["分享"].firstMatch
    XCTAssertTrue(share.wait(for: \.isHittable, toEqual: true, timeout: 8))
    share.tap()
    let target = app.cells.matching(NSPredicate(format: "label == '二狗子'")).firstMatch
    XCTAssertTrue(target.wait(for: \.isHittable, toEqual: true, timeout: 20))
    capture("photo-share")
  }

  @MainActor
  func testReceivedFiles() throws {
    #if !targetEnvironment(simulator)
      throw XCTSkip("仅使用隔离的模拟器相册和文件目录")
    #endif
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.staticTexts["UI 验证"].waitForExistence(timeout: 10))
    let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Desktop conversation"))
      .firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 8))
    row.tap()
    let photos = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '查看 成品'"))
    XCTAssertTrue(photos.element(boundBy: 1).waitForExistence(timeout: 8))
    let loaded = photos.matching(NSPredicate(format: "value == '缩略图已加载'"))
    XCTAssertTrue(loaded.element(boundBy: 1).waitForExistence(timeout: 8))
    capture("received-images")
    let package = app.buttons["真机安装包"].firstMatch
    XCTAssertTrue(package.wait(for: \.isHittable, toEqual: true, timeout: 5))
    package.tap()
    XCTAssertTrue(app.navigationBars["Example.ipa"].waitForExistence(timeout: 8))
    XCTAssertTrue(app.buttons["存储到文件"].firstMatch.exists)
    capture("received-ipa")
    app.buttons["完成"].firstMatch.tap()
    photos.element(boundBy: 1).tap()
    photoMenu(app)
    let save = app.buttons["保存到相册"].firstMatch
    XCTAssertTrue(save.waitForExistence(timeout: 8))
    save.tap()
    let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let alert = system.alerts.firstMatch
    if alert.waitForExistence(timeout: 3) {
      let allow = alert.buttons.matching(
        NSPredicate(format: "label BEGINSWITH 'Allow' OR label BEGINSWITH '允许'")
      ).firstMatch
      XCTAssertTrue(allow.exists)
      allow.tap()
    }
    XCTAssertTrue(app.buttons["已保存"].firstMatch.waitForExistence(timeout: 8))
    capture("received-photo")
    app.buttons["关闭预览"].firstMatch.tap()
    let textLink = app.buttons["查看编辑提示词"].firstMatch
    XCTAssertTrue(textLink.wait(for: \.isHittable, toEqual: true, timeout: 5))
    textLink.tap()
    XCTAssertTrue(app.staticTexts["Offline file contents"].waitForExistence(timeout: 8))
    XCTAssertTrue(app.buttons["分享或用其他应用打开"].firstMatch.exists)
    XCTAssertTrue(app.buttons["存储到文件"].firstMatch.exists)
    capture("received-file")
    app.buttons["存储到文件"].firstMatch.tap()
    let picker = app.buttons.matching(
      NSPredicate(format: "label == 'Save' OR label == '存储' OR label == '保存'")
    ).firstMatch
    XCTAssertTrue(picker.waitForExistence(timeout: 8))
    capture("received-export")
    let localFolder = app.otherElements.matching(
      NSPredicate(format: "identifier CONTAINS 'com.apple.FileProvider.LocalStorage'")
    ).firstMatch
    if localFolder.exists {
      picker.tap()
    } else {
      picker.swipeDown()
    }
    XCTAssertTrue(app.buttons["完成"].firstMatch.wait(for: \.isHittable, toEqual: true, timeout: 6))
    app.buttons["完成"].firstMatch.tap()
    let imageLink = app.buttons["下载高清成品"].firstMatch
    XCTAssertTrue(imageLink.wait(for: \.isHittable, toEqual: true, timeout: 5))
    imageLink.tap()
    photoMenu(app)
    XCTAssertTrue(save.waitForExistence(timeout: 8))

    // Reopening a document or image after a cold launch uses the original,
    // including its server-provided name. Only a cached copy offers refresh.
    app.terminate()
    app.launch()
    XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 10))
    row.tap()
    let refresh = app.buttons["从 Mac 重新下载"].firstMatch
    for link in [imageLink, package, textLink] {
      XCTAssertTrue(link.wait(for: \.isHittable, toEqual: true, timeout: 6))
      link.tap()
      if link == imageLink { photoMenu(app) }
      XCTAssertTrue(refresh.waitForExistence(timeout: 6))
      if link == imageLink {
        XCTAssertTrue(save.exists)
      } else if link == package {
        XCTAssertTrue(app.navigationBars["Example.ipa"].exists)
      } else {
        XCTAssertTrue(app.staticTexts["Offline file contents"].exists)
        refresh.tap()
        XCTAssertTrue(refresh.waitForNonExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["Offline file contents"].waitForExistence(timeout: 8))
      }
      app.buttons[link == imageLink ? "关闭预览" : "完成"].firstMatch.tap()
    }
  }

  @MainActor
  func testInlineCitations() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.staticTexts["UI 验证"].waitForExistence(timeout: 12))
    let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Second task'")).firstMatch
    XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 8))
    row.tap()
    let file = app.buttons["示例-中文译本.txt"].firstMatch
    XCTAssertTrue(file.wait(for: \.isHittable, toEqual: true, timeout: 8))
    capture("inline-citation")
    XCTAssertTrue(app.staticTexts["示例.pdf"].firstMatch.exists)
    XCTAssertTrue(app.staticTexts["请将这份 PDF 翻译成中文。"].firstMatch.exists)
    XCTAssertTrue(app.staticTexts["公式 Wᵢ=1 已核对。"].firstMatch.exists)
    XCTAssertFalse(
      app.staticTexts.matching(
        NSPredicate(
          format: "label CONTAINS 'codex-file-citation' OR label CONTAINS 'Files mentioned'")
      ).firstMatch.exists)
    let pdf = app.buttons["课程-中文译本.pdf"].firstMatch
    XCTAssertTrue(pdf.wait(for: \.isHittable, toEqual: true, timeout: 5))
    pdf.tap()
    XCTAssertTrue(app.buttons["存储到文件"].firstMatch.waitForExistence(timeout: 8))
    XCTAssertTrue(app.navigationBars["课程-中文译本.pdf"].exists)
    XCTAssertTrue(app.buttons["分享或用其他应用打开"].firstMatch.exists)
    XCTAssertFalse(app.staticTexts["已接收文件"].firstMatch.exists)
    // Wait for the actual Quick Look page, not just the download controls.
    let page = app.buttons.matching(
      NSPredicate(format: "value CONTAINS '1/1' OR value CONTAINS '1 of 1'")
    ).firstMatch
    XCTAssertTrue(page.waitForExistence(timeout: 8))
    capture("citation-pdf")
    app.buttons["完成"].firstMatch.tap()
    file.tap()
    XCTAssertTrue(app.staticTexts["这是译本的正文。"].waitForExistence(timeout: 8))
    XCTAssertTrue(app.buttons["存储到文件"].firstMatch.exists)
    app.buttons["完成"].firstMatch.tap()
    let inline = app.links.matching(NSPredicate(format: "label == '校对 记录#1.txt'")).firstMatch
    XCTAssertTrue(inline.wait(for: \.isHittable, toEqual: true, timeout: 5))
    inline.tap()
    XCTAssertTrue(app.staticTexts["已检查公式。"].waitForExistence(timeout: 8))
    app.buttons["完成"].firstMatch.tap()
    app.buttons["回放缓存"].firstMatch.tap()
    XCTAssertTrue(app.navigationBars["回放缓存"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["重播"].waitForExistence(timeout: 12))
    capture("inline-playback")
    let playbackFiles = app.buttons.matching(identifier: "示例-中文译本.txt")
    XCTAssertTrue(playbackFiles.allElementsBoundByIndex.contains { $0.isHittable })
    XCTAssertTrue(app.staticTexts["请将这份 PDF 翻译成中文。"].firstMatch.exists)
  }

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
    func checkImagePrompt() {
      XCTAssertTrue(app.staticTexts["Earlier question"].firstMatch.waitForExistence(timeout: 8))
      for name in ["成品 图.png", "参考图.PNG"] {
        XCTAssertTrue(app.buttons["查看 " + name].firstMatch.exists)
        XCTAssertFalse(app.staticTexts[name].firstMatch.exists)
      }
      let first = app.buttons["查看 成品 图.png"].firstMatch.frame
      let second = app.buttons["查看 参考图.PNG"].firstMatch.frame
      XCTAssertEqual(first.midY, second.midY, accuracy: 1)
      XCTAssertLessThan(first.maxX, second.minX)
      XCTAssertLessThan(second.maxY, app.staticTexts["Earlier question"].firstMatch.frame.minY)
      XCTAssertFalse(
        app.staticTexts.matching(
          NSPredicate(
            format: "label CONTAINS 'Image attachment:' OR label CONTAINS 'Files mentioned'")
        ).firstMatch.exists)
    }
    checkImagePrompt()
    capture("desktop-image-prompt")
    XCTAssertTrue(app.staticTexts["Earlier answer"].waitForExistence(timeout: 8))
    checkReplyHeader(app)
    XCTAssertFalse(app.staticTexts["Codex"].firstMatch.exists)
    XCTAssertFalse(app.staticTexts["Earlier progress"].exists)
    app.buttons["回放缓存"].firstMatch.tap()
    let playback = app.navigationBars["回放缓存"]
    XCTAssertTrue(playback.waitForExistence(timeout: 5))
    app.buttons["暂停"].firstMatch.tap()
    XCTAssertTrue(app.buttons["继续播放"].waitForExistence(timeout: 4))
    checkImagePrompt()
    app.buttons["继续播放"].tap()
    XCTAssertTrue(app.staticTexts["Earlier progress"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["重播"].waitForExistence(timeout: 12))
    XCTAssertTrue(app.buttons["执行了 2 条命令"].exists)
    capture("history-playback")
    playback.buttons["完成"].tap()
    XCTAssertTrue(playback.waitForNonExistence(timeout: 5))
    XCTAssertFalse(app.staticTexts["Earlier progress"].exists)
    app.buttons["全过程"].firstMatch.tap()
    XCTAssertTrue(app.staticTexts["Earlier progress"].waitForExistence(timeout: 4))
    let commands = app.buttons["执行了 2 条命令"]
    XCTAssertTrue(commands.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertEqual(commands.value as? String, "已折叠")
    capture("desktop-collapsed")
    commands.tap()
    XCTAssertEqual(commands.value as? String, "已展开")
    let command = app.descendants(matching: .any).matching(
      NSPredicate(format: "label CONTAINS 'echo example'")
    ).firstMatch
    XCTAssertTrue(command.wait(for: \.isHittable, toEqual: true, timeout: 5))
    command.tap()
    XCTAssertTrue(
      app.staticTexts.matching(NSPredicate(format: "label CONTAINS '退出码 0'")).firstMatch
        .waitForExistence(timeout: 4))
    capture("desktop-expanded")
  }

  @MainActor
  func testAutoArchive() throws {
    let app = openExample("Letter example")
    XCTAssertTrue(app.buttons["submit-reply"].waitForExistence(timeout: 8))
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(app.buttons["新建会话"].firstMatch.wait(for: \.isHittable, toEqual: true, timeout: 6))
    app.buttons["新建会话"].firstMatch.tap()
    let input = app.descendants(matching: .any)["composer"].firstMatch
    XCTAssertTrue(input.waitForExistence(timeout: 6))
    input.tap()
    input.typeText("B")
    app.buttons["发送到任务队列"].tap()
    XCTAssertTrue(app.staticTexts["下一轮收到 B"].waitForExistence(timeout: 8))
    app.navigationBars.buttons.firstMatch.tap()
    app.buttons["设置"].tap()
    let settings = app.buttons["自动归档"]
    XCTAssertTrue(settings.wait(for: \.isHittable, toEqual: true, timeout: 6))
    XCTAssertEqual(settings.value as? String, "未开启")
    settings.tap()
    let field = app.textFields["archive-keep"]
    let toggle = app.switches["自动归档旧会话"].firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["archive-mac-p"].exists)
    XCTAssertEqual(field.value as? String, "20")
    XCTAssertFalse(field.isEnabled)
    toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.5)).tap()
    XCTAssertTrue(field.wait(for: \.isEnabled, toEqual: true, timeout: 5))
    field.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5)).tap()
    let delete = XCUIKeyboardKey.delete.rawValue
    field.typeText(delete + delete + "0")
    let save = app.buttons["保存"]
    XCTAssertFalse(save.isEnabled)
    field.typeText(delete + "1")
    XCTAssertTrue(app.staticTexts["预计归档 1 个项目中的 1 个会话。"].exists)
    capture("archive-preview")
    save.tap()
    app.alerts.firstMatch.buttons["取消"].tap()
    save.tap()
    app.alerts.firstMatch.buttons["保存并归档"].tap()
    XCTAssertTrue(settings.wait(for: \.isHittable, toEqual: true, timeout: 6))
    XCTAssertEqual(settings.value as? String, "每个项目保留 1 个")
    settings.tap()
    XCTAssertTrue(app.staticTexts["当前没有超出保留数量的会话。"].waitForExistence(timeout: 8))
    XCTAssertEqual(field.value as? String, "1")
    toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.5)).tap()
    save.tap()
    XCTAssertTrue(settings.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertEqual(settings.value as? String, "未开启")
    app.buttons["项目"].tap()
    let newest = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'B'")).firstMatch
    XCTAssertTrue(newest.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertFalse(
      app.buttons.matching(NSPredicate(format: "label CONTAINS 'Letter example'")).firstMatch.exists
    )
    XCTAssertTrue(
      app.buttons.matching(NSPredicate(format: "label CONTAINS 'Desktop conversation'")).firstMatch
        .exists)
    newest.tap()
    archiveExample(app)
  }

  @MainActor
  func testDefaultProject() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.staticTexts["UI 验证"].waitForExistence(timeout: 10))
    app.buttons["设置"].tap()
    let project = app.buttons["默认项目"]
    let automatic = app.buttons["share-automatic"]
    let disabled = app.buttons["关闭分享"]
    XCTAssertTrue(project.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertEqual(project.value as? String, "自动选择最近项目")
    XCTAssertFalse(automatic.exists)
    project.tap()
    XCTAssertTrue(automatic.wait(for: \.isSelected, toEqual: true, timeout: 5))
    XCTAssertFalse(app.searchFields.firstMatch.exists)
    capture("project-options")
    app.buttons["取消"].firstMatch.tap()
    XCTAssertTrue(automatic.waitForNonExistence(timeout: 5))
    XCTAssertEqual(project.value as? String, "自动选择最近项目")
    project.tap()
    disabled.tap()
    XCTAssertTrue(automatic.waitForNonExistence(timeout: 5))
    XCTAssertEqual(project.value as? String, "已关闭")
    project.tap()
    XCTAssertTrue(disabled.wait(for: \.isSelected, toEqual: true, timeout: 5))
    automatic.tap()
    XCTAssertTrue(automatic.waitForNonExistence(timeout: 5))
    XCTAssertEqual(project.value as? String, "自动选择最近项目")
  }

  @MainActor
  func testPinnedProjectGroups() throws {
    let app = openExample("Pin desktop project")
    XCTAssertTrue(app.staticTexts["已在桌面置顶"].waitForExistence(timeout: 8))
    archiveExample(app)
    let picker = app.buttons["项目组筛选"]
    let desktop = app.buttons["Desktop example 项目菜单"].firstMatch
    let pinned = app.staticTexts["置顶项目"]
    func checkGroup(_ name: String) {
      let match = NSPredicate(format: "label == 'Desktop example 项目菜单' AND value == %@", name)
      XCTAssertTrue(app.buttons.matching(match).firstMatch.waitForExistence(timeout: 5))
    }
    func select(_ name: String) {
      picker.tap()
      app.buttons[name].firstMatch.tap()
      XCTAssertEqual(picker.value as? String, name)
    }
    XCTAssertTrue(pinned.waitForExistence(timeout: 8))
    select("置顶项目")
    desktop.tap()
    app.buttons["添加到项目分组"].firstMatch.tap()
    XCTAssertFalse(app.buttons["置顶项目"].exists)
    app.buttons["UI 验证"].firstMatch.tap()
    checkGroup("UI 验证")
    XCTAssertTrue(pinned.exists)
    XCTAssertFalse(app.buttons["codex-mobile 项目菜单"].exists)
    desktop.tap()
    app.buttons["新建项目分组"].firstMatch.tap()
    let dialog = app.alerts.firstMatch
    dialog.textFields.firstMatch.tap()
    dialog.textFields.firstMatch.typeText("Work")
    dialog.buttons["新建并加入"].tap()
    checkGroup("Work")
    app.terminate()
    app.launch()
    XCTAssertTrue(pinned.waitForExistence(timeout: 10))
    XCTAssertEqual(desktop.value as? String, "Work")
    select("Work")
    XCTAssertTrue(desktop.exists)
    select("全部")
    XCTAssertEqual(app.buttons.matching(identifier: "Desktop example 项目菜单").count, 2)
    desktop.tap()
    app.buttons["收藏"].firstMatch.tap()
    let starred = app.buttons.matching(
      NSPredicate(format: "label == 'Desktop example' AND value BEGINSWITH '已收藏'"))
    XCTAssertEqual(starred.count, 2)
    capture("pinned-and-assigned")
    desktop.tap()
    app.buttons["取消收藏"].firstMatch.tap()
    XCTAssertEqual(starred.count, 0)

    app.buttons["会话"].tap()
    let items = app.descendants(matching: .any)
    let total = items["overview-项目"].firstMatch
    XCTAssertTrue(total.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertEqual(total.value as? String, "2")
    let expand = app.buttons["展开项目分布"]
    if !expand.isHittable { app.swipeUp() }
    expand.tap()
    let pins = items["distribution-置顶项目"].firstMatch
    XCTAssertTrue(pins.waitForExistence(timeout: 5))
    XCTAssertEqual(pins.value as? String, items["distribution-Work"].firstMatch.value as? String)
    app.buttons["项目"].tap()
    XCTAssertTrue(picker.wait(for: \.isHittable, toEqual: true, timeout: 5))
    select("UI 验证")
    app.buttons["新建会话"].firstMatch.tap()
    let input = items["composer"].firstMatch
    XCTAssertTrue(input.waitForExistence(timeout: 6))
    input.tap()
    input.typeText("Unpin desktop project")
    app.buttons["发送到任务队列"].tap()
    XCTAssertTrue(app.staticTexts["已在桌面取消置顶"].waitForExistence(timeout: 8))
    archiveExample(app)
    select("全部")
    XCTAssertTrue(pinned.waitForNonExistence(timeout: 8))
    XCTAssertEqual(desktop.value as? String, "Work")
    desktop.tap()
    app.buttons["恢复默认分组"].firstMatch.tap()
    XCTAssertTrue(app.staticTexts["Codex 项目"].waitForExistence(timeout: 5))
  }

  @MainActor
  func testProjectFavorites() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    let picker = app.buttons["项目组筛选"]
    let local = app.buttons["codex-mobile 项目菜单"]
    let desktop = app.buttons["Desktop example 项目菜单"]
    let localName = app.buttons["codex-mobile"]
    let desktopName = app.buttons["Desktop example"]
    XCTAssertTrue(local.wait(for: \.isHittable, toEqual: true, timeout: 10))
    let add = app.buttons["新建会话"].firstMatch
    XCTAssertEqual(add.frame.maxX, local.frame.minX, accuracy: 1)
    XCTAssertEqual(localName.value as? String, "并行")
    local.tap()
    let favorite = app.buttons["收藏"].firstMatch
    XCTAssertTrue(favorite.waitForExistence(timeout: 4))
    XCTAssertFalse(app.buttons["取消收藏"].exists)
    capture("project-favorite-menu")
    favorite.tap()
    XCTAssertEqual(localName.value as? String, "已收藏，并行")
    XCTAssertEqual(desktopName.value as? String, "并行")
    capture("project-star")
    desktop.tap()
    favorite.tap()
    XCTAssertEqual(desktopName.value as? String, "已收藏，并行")
    XCTAssertEqual(add.frame.maxX, local.frame.minX, accuracy: 1)

    picker.tap()
    let favorites = app.buttons["收藏"].firstMatch
    XCTAssertTrue(favorites.waitForExistence(timeout: 4))
    XCTAssertLessThan(favorites.frame.midY, app.buttons["全部"].firstMatch.frame.midY)
    capture("favorites-menu")
    favorites.tap()
    XCTAssertEqual(picker.value as? String, "收藏")
    XCTAssertFalse(app.staticTexts["UI 验证"].exists)
    XCTAssertFalse(app.staticTexts["Codex 项目"].exists)
    XCTAssertEqual(local.value as? String, "UI 验证")
    XCTAssertEqual(desktop.value as? String, "Codex 项目")
    capture("favorites-list")

    app.terminate()
    app.launch()
    XCTAssertTrue(desktop.waitForExistence(timeout: 10))
    XCTAssertEqual(desktopName.value as? String, "已收藏，并行")
    XCTAssertEqual(localName.value as? String, "已收藏，并行")
    XCTAssertEqual(picker.value as? String, "收藏")

    desktop.tap()
    let remove = app.buttons["取消收藏"].firstMatch
    XCTAssertTrue(remove.waitForExistence(timeout: 4))
    capture("project-unfavorite-menu")
    remove.tap()
    XCTAssertTrue(desktop.waitForNonExistence(timeout: 4))
    XCTAssertTrue(local.exists)
    app.buttons["展开搜索"].tap()
    let field = app.textFields["搜索项目或会话"]
    XCTAssertTrue(field.waitForExistence(timeout: 4))
    field.typeText("conversation")
    XCTAssertTrue(local.waitForNonExistence(timeout: 4))
    XCTAssertFalse(desktop.exists)
    app.buttons["收起搜索"].tap()
    XCTAssertTrue(local.wait(for: \.isHittable, toEqual: true, timeout: 4))
    local.tap()
    remove.tap()
    XCTAssertTrue(app.staticTexts["暂无收藏项目"].waitForExistence(timeout: 4))
    XCTAssertEqual(picker.value as? String, "收藏")
    capture("favorites-empty")
    picker.tap()
    app.buttons["全部"].firstMatch.tap()
    XCTAssertTrue(local.waitForExistence(timeout: 4))
    XCTAssertEqual(localName.value as? String, "并行")
    XCTAssertEqual(desktopName.value as? String, "并行")
  }

  @MainActor
  func testGroupOrder() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    let local = app.staticTexts["UI 验证"]
    let desktop = app.staticTexts["Codex 项目"]
    let picker = app.buttons["项目组筛选"]
    XCTAssertTrue(local.waitForExistence(timeout: 10))
    XCTAssertLessThan(local.frame.midY, desktop.frame.midY)
    picker.tap()
    app.buttons["UI 验证"].firstMatch.tap()
    XCTAssertTrue(desktop.waitForNonExistence(timeout: 5))

    let rows = app.descendants(matching: .any)
    let localRow = rows["distribution-UI 验证"].firstMatch
    let desktopRow = rows["distribution-Codex 项目"].firstMatch
    func moveAbove(_ source: XCUIElement, _ target: XCUIElement, at x: CGFloat) {
      app.buttons["会话"].tap()
      let expand = app.buttons["展开项目分布"]
      XCTAssertTrue(expand.wait(for: \.isHittable, toEqual: true, timeout: 5))
      XCTAssertFalse(source.exists)
      expand.tap()
      XCTAssertTrue(source.wait(for: \.isHittable, toEqual: true, timeout: 5))
      XCTAssertGreaterThan(source.frame.midY, target.frame.midY)
      // At default text size two 30 pt rows share an 18 pt gap and 18 pt outer insets.
      XCTAssertEqual(source.frame.maxY - target.frame.minY, 114, accuracy: 2)
      capture("compact-distribution")
      let row = source.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.5))
      let end = row.withOffset(CGVector(dx: 0, dy: target.frame.midY - source.frame.midY - 6))
      row.press(forDuration: 0.8, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
      XCTAssertLessThan(source.frame.midY, target.frame.midY)
      app.buttons["项目"].tap()
      XCTAssertTrue(picker.wait(for: \.isHittable, toEqual: true, timeout: 5))
    }

    moveAbove(desktopRow, localRow, at: 0.5)
    XCTAssertEqual(picker.value as? String, "UI 验证")
    XCTAssertFalse(desktop.exists)
    picker.tap()
    let all = app.buttons["全部"].firstMatch
    let first = app.buttons["Codex 项目"].firstMatch
    XCTAssertTrue(first.waitForExistence(timeout: 4))
    XCTAssertLessThan(app.buttons["收藏"].firstMatch.frame.midY, all.frame.midY)
    XCTAssertLessThan(all.frame.midY, first.frame.midY)
    XCTAssertLessThan(first.frame.midY, app.buttons["UI 验证"].firstMatch.frame.midY)
    capture("group-order")
    all.tap()
    XCTAssertTrue(desktop.waitForExistence(timeout: 5))
    XCTAssertLessThan(desktop.frame.midY, local.frame.midY)
    app.terminate()
    app.launch()
    XCTAssertTrue(local.waitForExistence(timeout: 10))
    XCTAssertLessThan(desktop.frame.midY, local.frame.midY)
    // Restore the fixture order for tests that use the first project.
    moveAbove(localRow, desktopRow, at: 0.15)
    XCTAssertLessThan(local.frame.midY, desktop.frame.midY)
  }

  @MainActor
  func testGroupSearch() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    let group = app.buttons["项目组筛选"]
    let expand = app.buttons["展开搜索"]
    let collapse = app.buttons["收起搜索"]
    let field = app.textFields["搜索项目或会话"]
    let local = app.buttons["codex-mobile"]
    let desktop = app.buttons["Desktop example"]
    XCTAssertTrue(app.staticTexts["UI 验证"].waitForExistence(timeout: 10))
    XCTAssertEqual(group.value as? String, "全部")
    XCTAssertLessThan(group.frame.midX, expand.frame.midX)
    XCTAssertFalse(field.exists)
    XCTAssertTrue(local.exists && desktop.exists)
    group.tap()
    app.buttons["Codex 项目"].firstMatch.tap()
    XCTAssertTrue(local.waitForNonExistence(timeout: 4))
    XCTAssertEqual(group.value as? String, "Codex 项目")
    XCTAssertTrue(desktop.exists)
    capture("filter-active")
    app.buttons["会话"].tap()
    XCTAssertTrue(app.staticTexts["当前任务(2)"].wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertEqual(app.descendants(matching: .any)["overview-项目"].firstMatch.value as? String, "2")
    app.buttons["项目"].tap()
    XCTAssertTrue(expand.wait(for: \.isHittable, toEqual: true, timeout: 5))
    expand.tap()
    XCTAssertTrue(field.waitForExistence(timeout: 4))
    XCTAssertFalse(group.exists)
    XCTAssertGreaterThan(collapse.frame.midX, field.frame.midX)
    field.typeText("codex-mobile")
    XCTAssertTrue(desktop.waitForNonExistence(timeout: 4))
    XCTAssertFalse(local.exists)
    app.buttons["清空搜索"].tap()
    XCTAssertTrue(desktop.waitForExistence(timeout: 4))
    field.typeText("conversation")
    XCTAssertTrue(desktop.exists)
    capture("group-search")
    collapse.tap()
    XCTAssertTrue(field.waitForNonExistence(timeout: 4))
    XCTAssertEqual(group.value as? String, "Codex 项目")
    XCTAssertTrue(desktop.exists)
    XCTAssertFalse(local.exists)
    group.tap()
    app.buttons["全部"].firstMatch.tap()
    XCTAssertTrue(local.waitForExistence(timeout: 4))
    XCTAssertTrue(desktop.exists)
    expand.tap()
    XCTAssertTrue(field.waitForExistence(timeout: 4))
    XCTAssertFalse(app.buttons["清空搜索"].exists)
    field.typeText("CODEX")
    XCTAssertTrue(desktop.waitForNonExistence(timeout: 4))
    XCTAssertTrue(local.exists)
    collapse.tap()
    XCTAssertTrue(desktop.waitForExistence(timeout: 4))
  }

  @MainActor
  func testHostShareTemplates() throws {
    #if !targetEnvironment(simulator)
      throw XCTSkip("仅在模拟器使用分享样例")
    #endif
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["--share-fixtures"]
    app.launch()
    let share = app.buttons["混合样例"].firstMatch
    let templates = app.buttons["快捷功能"].firstMatch
    let name = app.descendants(matching: .any)["template-name"].firstMatch
    let prompt = app.descendants(matching: .any)["template-prompt"].firstMatch
    let save = app.buttons["保存"].firstMatch
    let local = app.buttons["Review"].firstMatch
    let remote = app.buttons["Moments"].firstMatch

    func openTemplates() {
      XCTAssertTrue(share.wait(for: \.isHittable, toEqual: true, timeout: 12))
      app.buttons["设置"].tap()
      XCTAssertTrue(templates.wait(for: \.isHittable, toEqual: true, timeout: 6))
      templates.tap()
      XCTAssertTrue(app.navigationBars["快捷功能"].waitForExistence(timeout: 5))
    }
    func add(_ title: String, _ text: String, notebook: Bool) {
      let add = app.buttons["添加快捷功能"].firstMatch
      XCTAssertTrue(add.wait(for: \.isHittable, toEqual: true, timeout: 5))
      add.tap()
      XCTAssertTrue(name.waitForExistence(timeout: 5))
      XCTAssertFalse(save.isEnabled)
      if notebook {
        app.buttons["template-host"].firstMatch.tap()
        app.buttons["Notebook"].firstMatch.tap()
      }
      let project = app.buttons["template-project"].firstMatch
      XCTAssertTrue(project.wait(for: \.isEnabled, toEqual: true, timeout: 10))
      project.tap()
      let target = app.buttons[notebook ? "Extra1" : "Desktop example"].firstMatch
      XCTAssertTrue(target.wait(for: \.isHittable, toEqual: true, timeout: 8))
      target.tap()
      XCTAssertTrue(name.wait(for: \.isHittable, toEqual: true, timeout: 5))
      name.tap()
      name.typeText(title)
      XCTAssertFalse(save.isEnabled)
      prompt.tap()
      prompt.typeText(text)
      capture("template-editor")
      save.tap()
      XCTAssertTrue(app.buttons[title].firstMatch.waitForExistence(timeout: 5))
    }
    openTemplates()
    add("Review", "Review this", notebook: false)
    add("Moments", "draft", notebook: true)
    remote.tap()
    XCTAssertTrue(prompt.waitForExistence(timeout: 6))
    XCTAssertEqual(prompt.value as? String, "draft")
    prompt.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.12)).doubleTap()
    prompt.typeText("Notebook template")
    XCTAssertEqual(prompt.value as? String, "Notebook template")
    save.tap()
    XCTAssertTrue(remote.wait(for: \.isHittable, toEqual: true, timeout: 6))
    XCTAssertGreaterThan(remote.frame.midY, local.frame.midY)
    let start = remote.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
    let end = start.withOffset(CGVector(dx: 0, dy: local.frame.midY - remote.frame.midY - 6))
    start.press(forDuration: 0.8, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
    XCTAssertLessThan(remote.frame.midY, local.frame.midY)
    capture("templates-reordered")
    app.terminate()
    app.launch()
    XCTAssertTrue(share.wait(for: \.isHittable, toEqual: true, timeout: 12))
    share.tap()
    _ = openShareEntry(app)
    XCTAssertTrue(remote.wait(for: \.isHittable, toEqual: true, timeout: 8))
    XCTAssertLessThan(remote.frame.midY, local.frame.midY)
    XCTAssertTrue((remote.value as? String ?? "").isEmpty)
    XCTAssertTrue((local.value as? String ?? "").isEmpty)
    let defaults = app.buttons.matching(NSPredicate(format: "label == '创建会话'"))
    XCTAssertEqual(defaults.count, 2)
    let notebook = defaults.element(boundBy: 1)
    XCTAssertEqual(notebook.value as? String, "Notebook")
    XCTAssertLessThan(notebook.frame.midY, remote.frame.midY)
    XCTAssertLessThanOrEqual(notebook.frame.height, 46)
    XCTAssertLessThanOrEqual(remote.frame.height, 46)
    capture("template-menu")

    let settings = app.buttons["连接设置"]
    func returnToStudio() {
      XCTAssertTrue(settings.wait(for: \.isHittable, toEqual: true, timeout: 8))
      settings.tap()
      app.buttons["连接 Studio"].tap()
      XCTAssertTrue(share.wait(for: \.isHittable, toEqual: true, timeout: 8))
    }

    // A swipe exits the extension and leaves a draft in the selected app workspace.
    remote.swipeLeft()
    let editor = app.descendants(matching: .any)["share-composer"].firstMatch
    XCTAssertTrue(editor.waitForExistence(timeout: 8))
    XCTAssertEqual(editor.value as? String, "Notebook template")
    XCTAssertEqual(app.buttons.matching(identifier: "remove-attachment").count, 2)
    XCTAssertTrue(app.staticTexts["Extra1"].firstMatch.exists)
    capture("template-draft")
    app.navigationBars.buttons.firstMatch.tap()
    returnToStudio()
    XCTAssertFalse(editor.exists)
    share.tap()
    _ = openShareEntry(app)
    XCTAssertEqual(defaults.count, 2)
    remote.tap()
    XCTAssertTrue(
      app.staticTexts["Notebook received both files"].firstMatch.waitForExistence(timeout: 15))
    XCTAssertFalse(editor.exists)
    XCTAssertTrue(app.navigationBars.staticTexts["Extra1"].firstMatch.exists)
    capture("template-sent")
    archiveExample(app)

    returnToStudio()
    let link = app.buttons["链接样例"].firstMatch
    link.tap()
    let create = openShareEntry(app)
    let url = "https://example.invalid/a%20b?q=1&v=2#top"
    XCTAssertTrue(app.descendants(matching: .any)[url].firstMatch.exists)
    XCTAssertFalse(editor.exists)
    XCTAssertLessThan(create.frame.midY, remote.frame.midY)
    XCTAssertLessThan(remote.frame.midY, local.frame.midY)
    XCTAssertTrue((remote.value as? String ?? "").isEmpty)
    capture("link-template-menu")
    remote.swipeRight()
    XCTAssertTrue(editor.waitForExistence(timeout: 8))
    let initial = url + " Notebook template"
    XCTAssertEqual(editor.value as? String, initial)
    XCTAssertFalse(app.buttons["remove-attachment"].exists)
    XCTAssertTrue(app.staticTexts["Extra1"].firstMatch.exists)
    editor.typeText(" edited")
    XCTAssertEqual(editor.value as? String, initial + " edited")
    capture("link-template-draft")
    app.buttons["share-send"].firstMatch.tap()
    XCTAssertTrue(editor.waitForNonExistence(timeout: 12))
    XCTAssertTrue(app.staticTexts[initial + " edited"].firstMatch.waitForExistence(timeout: 8))
    XCTAssertTrue(app.staticTexts["Fixture complete"].firstMatch.waitForExistence(timeout: 12))
    archiveExample(app)
    // Reading the new conversation made Extra1 the most recent project.
    // Restore the first project for other tests using this fixture host.
    app.buttons["新建会话"].firstMatch.tap()
    XCTAssertTrue(app.staticTexts["sample"].firstMatch.waitForExistence(timeout: 6))
    app.navigationBars.buttons.firstMatch.tap()
    returnToStudio()
    link.tap()
    _ = openShareEntry(app)
    local.tap()
    XCTAssertTrue(app.staticTexts[url + " Review this"].firstMatch.waitForExistence(timeout: 12))
    XCTAssertTrue(app.staticTexts["Fixture complete"].firstMatch.waitForExistence(timeout: 12))
    XCTAssertFalse(editor.exists)
    archiveExample(app)
    openTemplates()
    for row in [remote, local] {
      XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 6))
      row.swipeLeft(velocity: .fast)
      if row.exists,
        let delete = app.buttons.allElementsBoundByIndex.first(where: {
          ["删除", "Delete"].contains($0.label)
        })
      {
        delete.tap()
      }
      XCTAssertTrue(row.waitForNonExistence(timeout: 5))
    }
    app.buttons["完成"].firstMatch.tap()
    XCTAssertTrue(templates.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertEqual(templates.value as? String, "0 个")
  }

  @MainActor
  func testHostSharing() throws {
    #if !targetEnvironment(simulator)
      throw XCTSkip("仅在模拟器使用分享样例")
    #endif
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["--share-fixtures"]
    app.launch()
    let share = app.buttons["混合样例"].firstMatch
    XCTAssertTrue(share.waitForExistence(timeout: 12))
    app.buttons["new-chat-mac-p"].tap()
    XCTAssertTrue(app.staticTexts["Desktop example"].firstMatch.waitForExistence(timeout: 6))
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(share.wait(for: \.isHittable, toEqual: true, timeout: 8))
    // Notebook was paired in bulk and has never been selected in the app.
    share.tap()
    let first = openShareEntry(app)
    let choices = app.buttons.matching(NSPredicate(format: "label == '创建会话'"))
    XCTAssertEqual(choices.count, 2)
    XCTAssertEqual(first.value as? String, "Studio")
    let notebook = choices.element(boundBy: 1)
    XCTAssertEqual(notebook.value as? String, "Notebook")
    capture("share-hosts")
    notebook.swipeLeft()
    let editor = app.descendants(matching: .any)["share-composer"].firstMatch
    XCTAssertTrue(editor.waitForExistence(timeout: 8))
    XCTAssertTrue(app.staticTexts["sample"].firstMatch.exists)
    XCTAssertTrue(app.navigationBars.staticTexts["Notebook"].firstMatch.exists)
    XCTAssertEqual(app.buttons.matching(identifier: "remove-attachment").count, 2)
    editor.typeText("Notebook share")
    app.buttons["share-send"].firstMatch.tap()
    XCTAssertTrue(editor.waitForNonExistence(timeout: 12))
    let settings = app.buttons["连接设置"]
    XCTAssertTrue(
      app.staticTexts["Notebook received both files"].firstMatch.waitForExistence(timeout: 12))
    archiveExample(app)
    settings.tap()
    app.buttons["连接 Studio"].tap()
    XCTAssertTrue(share.wait(for: \.isHittable, toEqual: true, timeout: 8))
    app.buttons["链接样例"].firstMatch.tap()
    _ = openShareEntry(app)
    XCTAssertEqual(choices.count, 2)
    notebook.swipeRight()
    XCTAssertTrue(editor.waitForExistence(timeout: 8))
    XCTAssertEqual(editor.value as? String, "https://example.invalid/a%20b?q=1&v=2#top ")
    XCTAssertTrue(app.staticTexts["sample"].firstMatch.exists)
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(editor.waitForNonExistence(timeout: 8))

    XCTAssertTrue(settings.wait(for: \.isHittable, toEqual: true, timeout: 8))
    settings.tap()
    app.buttons["连接 Studio"].tap()
    XCTAssertTrue(share.wait(for: \.isHittable, toEqual: true, timeout: 8))
    // Disabling the active host must leave the other destination usable.
    app.terminate()
    app.launch()
    XCTAssertTrue(share.waitForExistence(timeout: 10))
    app.buttons["设置"].tap()
    let project = app.buttons["默认项目"]
    XCTAssertTrue(project.wait(for: \.isHittable, toEqual: true, timeout: 5))
    project.tap()
    app.buttons["关闭分享"].tap()
    XCTAssertTrue(project.wait(for: \.isHittable, toEqual: true, timeout: 5))
    app.buttons["项目"].tap()
    XCTAssertTrue(share.wait(for: \.isHittable, toEqual: true, timeout: 5))
    // Even with just one default, a link must still stop at the menu.
    app.buttons["文字链接"].firstMatch.tap()
    let remaining = openShareEntry(app)
    XCTAssertEqual(choices.count, 1)
    XCTAssertEqual(remaining.value as? String, "Notebook")
    XCTAssertFalse(editor.exists)
    app.buttons["关闭"].firstMatch.tap()
    app.terminate()
    app.launch()
    XCTAssertTrue(share.waitForExistence(timeout: 10))
    app.buttons["设置"].tap()
    XCTAssertTrue(project.wait(for: \.isHittable, toEqual: true, timeout: 5))
    project.tap()
    app.buttons["share-automatic"].tap()
    XCTAssertTrue(project.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertEqual(project.value as? String, "自动选择最近项目")
  }

  @MainActor
  func testSlowControlDraft() throws {
    #if !targetEnvironment(simulator)
      throw XCTSkip("仅在隔离模拟器上验证控制中心")
    #endif
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    let settings = app.buttons["连接设置"]
    XCTAssertTrue(app.staticTexts["UI 验证"].waitForExistence(timeout: 10))
    settings.tap()
    app.buttons["连接 Notebook"].tap()
    XCTAssertTrue(app.buttons["sample 项目菜单"].waitForExistence(timeout: 10))
    app.buttons["设置"].tap()
    let project = app.buttons["默认项目"]
    XCTAssertTrue(project.wait(for: \.isHittable, toEqual: true, timeout: 5))
    project.tap()
    app.buttons["Extra1"].firstMatch.tap()
    XCTAssertTrue(project.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertEqual(project.value as? String, "Extra1")
    app.buttons["项目"].tap()
    XCTAssertTrue(settings.wait(for: \.isHittable, toEqual: true, timeout: 5))
    settings.tap()
    app.buttons["连接 Studio"].tap()
    XCTAssertTrue(app.staticTexts["UI 验证"].waitForExistence(timeout: 8))
    app.terminate()
    app.launchArguments = ["--slow-control"]
    app.launch()
    let open = app.buttons["模拟控制中心切换"]
    XCTAssertTrue(open.wait(for: \.isHittable, toEqual: true, timeout: 10))
    let input = app.descendants(matching: .any)["composer"].firstMatch
    let send = app.buttons["发送到任务队列"]
    let start = Date()
    open.tap()
    XCTAssertTrue(input.wait(for: \.isHittable, toEqual: true, timeout: 10))
    print("Control tap to editable composer: \(Date().timeIntervalSince(start)) s")
    XCTAssertTrue(app.staticTexts["正在核对项目，可先输入"].exists)
    XCTAssertTrue(app.staticTexts["Extra1"].exists)
    XCTAssertTrue(app.staticTexts["Notebook"].exists)
    input.typeText("switch draft")
    XCTAssertFalse(send.isEnabled)
    XCTAssertTrue(send.wait(for: \.isEnabled, toEqual: true, timeout: 10))
    XCTAssertEqual(input.value as? String, "switch draft")
    XCTAssertTrue(app.staticTexts["Notebook · 独立主机"].exists)
    XCTAssertTrue(app.staticTexts["Extra1"].exists)
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(app.buttons["sample 项目菜单"].waitForExistence(timeout: 5))
    app.buttons["设置"].tap()
    XCTAssertTrue(project.wait(for: \.isHittable, toEqual: true, timeout: 5))
    project.tap()
    app.buttons["share-automatic"].tap()
    XCTAssertTrue(project.wait(for: \.isHittable, toEqual: true, timeout: 5))
    app.buttons["项目"].tap()
    XCTAssertTrue(settings.wait(for: \.isHittable, toEqual: true, timeout: 5))
    settings.tap()
    app.buttons["连接 Studio"].tap()
    XCTAssertTrue(app.staticTexts["UI 验证"].waitForExistence(timeout: 8))
  }

  @MainActor
  func testSessionControls() throws {
    #if !targetEnvironment(simulator)
      throw XCTSkip("仅在隔离模拟器上验证控制中心")
    #endif
    guard #available(iOS 18, *) else { throw XCTSkip("控制中心需要 iOS 18") }
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.staticTexts["UI 验证"].waitForExistence(timeout: 10))
    let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let studio = system.buttons["NewSessionControl"]
    let notebook = system.buttons["NewSessionControl.2"]
    let input = app.descendants(matching: .any)["composer"].firstMatch
    let confirm = app.alerts.buttons["清空并切换"]

    func showControls() {
      let origin = app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.001))
      origin.press(
        forDuration: 0.1,
        thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.7)))
    }
    func tap(_ button: XCUIElement) {
      XCTAssertTrue(button.wait(for: \.isHittable, toEqual: true, timeout: 8))
      button.tap()
    }
    func checkDraft(_ host: String) {
      let match = NSPredicate(format: "label BEGINSWITH %@", host + " · ")
      XCTAssertTrue(app.staticTexts.matching(match).firstMatch.waitForExistence(timeout: 10))
      XCTAssertTrue(input.wait(for: \.isHittable, toEqual: true, timeout: 5))
      XCTAssertFalse(app.alerts.firstMatch.exists)
      XCTAssertFalse(app.buttons["发送到任务队列"].isEnabled)
    }

    showControls()
    guard studio.waitForExistence(timeout: 5), notebook.waitForExistence(timeout: 5) else {
      throw XCTSkip("请先将两个新会话按钮添加到模拟器控制中心首页")
    }
    capture("session-controls")
    tap(notebook)
    checkDraft("Notebook")
    showControls()
    tap(studio)
    checkDraft("Studio")
    input.tap()
    input.typeText("keep my draft")
    showControls()
    tap(studio)
    checkDraft("Studio")
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(input.wait(for: \.isHittable, toEqual: true, timeout: 6))
    XCTAssertEqual(input.value as? String, "keep my draft")
    showControls()
    tap(notebook)
    XCTAssertTrue(confirm.waitForExistence(timeout: 6))
    capture("session-control-confirmation")
    app.alerts.buttons["取消"].tap()
    XCTAssertTrue(input.wait(for: \.isHittable, toEqual: true, timeout: 6))
    XCTAssertEqual(input.value as? String, "keep my draft")
    showControls()
    tap(notebook)
    tap(confirm)
    checkDraft("Notebook")
    showControls()
    tap(studio)
    checkDraft("Studio")
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(app.staticTexts["UI 验证"].waitForExistence(timeout: 8))
  }

  @MainActor
  func testHostSwitch() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    // The filter and section header can both display the selected group name.
    let first = app.buttons["codex-mobile 项目菜单"]
    let second = app.buttons["sample 项目菜单"]
    let group = app.buttons["项目组筛选"]
    XCTAssertTrue(first.waitForExistence(timeout: 10))
    group.tap()
    app.buttons["UI 验证"].firstMatch.tap()
    XCTAssertEqual(group.value as? String, "UI 验证")
    first.tap()
    app.buttons["收藏"].firstMatch.tap()
    XCTAssertEqual(app.buttons["codex-mobile"].value as? String, "已收藏，并行")
    let settings = app.buttons["连接设置"]
    settings.tap()
    XCTAssertTrue(app.buttons["连接 Studio"].waitForExistence(timeout: 5))
    XCTAssertEqual(app.buttons["连接 Studio"].value as? String, "支持中继")
    XCTAssertTrue(app.staticTexts["当前通过局域网直连"].exists)
    app.buttons["连接 Notebook"].tap()
    XCTAssertTrue(second.waitForExistence(timeout: 8))
    XCTAssertFalse(first.exists)
    XCTAssertEqual(app.buttons["sample"].value as? String, "并行")
    XCTAssertEqual(group.value as? String, "全部")
    XCTAssertEqual(settings.value as? String, "Notebook 中继已连接")
    group.tap()
    app.buttons["独立主机"].firstMatch.tap()
    XCTAssertEqual(group.value as? String, "独立主机")
    app.buttons["会话"].tap()
    let total = app.descendants(matching: .any)["overview-会话"].firstMatch
    XCTAssertTrue(total.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertEqual(total.value as? String, "0")
    XCTAssertTrue(app.buttons["session-list-mode"].isHittable)
    for title in ["当前任务", "排队任务", "最近完成"] {
      XCTAssertFalse(
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
          .exists)
    }
    XCTAssertFalse(app.staticTexts["暂无执行中的任务"].exists)
    capture("empty-sessions")
    app.buttons["设置"].tap()
    let quota = app.buttons["weekly-quota"]
    XCTAssertTrue(quota.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertTrue((quota.value as? String)?.hasPrefix("0%，") == true)
    capture("weekly-quota-empty")
    let project = app.buttons["默认项目"]
    XCTAssertTrue(project.wait(for: \.isHittable, toEqual: true, timeout: 5))
    project.tap()
    let search = app.searchFields.firstMatch
    XCTAssertTrue(search.wait(for: \.isHittable, toEqual: true, timeout: 5))
    search.tap()
    search.typeText("extra10")
    let match = app.buttons["Extra10"]
    XCTAssertTrue(match.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertFalse(app.buttons["Extra1"].exists)
    XCTAssertTrue(search.exists)
    capture("project-search")
    match.tap()
    XCTAssertTrue(search.waitForNonExistence(timeout: 5))
    XCTAssertEqual(project.value as? String, "Extra10")
    app.buttons["项目"].tap()
    XCTAssertTrue(second.wait(for: \.isHittable, toEqual: true, timeout: 5))
    // Exercise a write through the same authenticated fallback as the stream.
    app.buttons["新建会话"].firstMatch.tap()
    sendFirstMessage(app, "Relay task")
    XCTAssertTrue(
      app.descendants(matching: .any)["composer"].firstMatch.waitForExistence(timeout: 8))
    app.terminate()
    app.launch()
    XCTAssertTrue(second.waitForExistence(timeout: 8))
    XCTAssertEqual(settings.value as? String, "Notebook 中继已连接")
    XCTAssertEqual(group.value as? String, "独立主机")
    XCTAssertTrue(
      app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Relay task")).firstMatch
        .waitForExistence(timeout: 5))
    settings.tap()
    app.buttons["连接 Studio"].tap()
    XCTAssertTrue(first.waitForExistence(timeout: 8))
    XCTAssertFalse(second.exists)
    XCTAssertEqual(app.buttons["codex-mobile"].value as? String, "已收藏，并行")
    first.tap()
    app.buttons["取消收藏"].firstMatch.tap()
    XCTAssertEqual(group.value as? String, "UI 验证")
    XCTAssertFalse(app.buttons["Desktop example"].exists)
    group.tap()
    app.buttons["全部"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Desktop example"].waitForExistence(timeout: 5))
    app.terminate()
    app.launch()
    XCTAssertTrue(app.buttons["Desktop example"].waitForExistence(timeout: 8))
    XCTAssertEqual(group.value as? String, "全部")
    settings.tap()
    app.buttons["移除 Notebook"].tap()
    app.alerts.firstMatch.buttons["移除"].tap()
    XCTAssertTrue(first.wait(for: \.isHittable, toEqual: true, timeout: 5))
    settings.tap()
    XCTAssertTrue(app.buttons["连接 Studio"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["连接 Notebook"].exists)
    #if targetEnvironment(simulator)
      app.terminate()
      app.launchArguments = ["--share-fixtures"]
      app.launch()
      let share = app.buttons["多图样例"].firstMatch
      XCTAssertTrue(share.wait(for: \.isHittable, toEqual: true, timeout: 10))
      share.tap()
      let only = openShareEntry(app)
      XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == '创建会话'")).count, 1)
      XCTAssertEqual(only.value as? String, "Studio")
      app.buttons["关闭"].firstMatch.tap()
    #endif
  }

  @MainActor
  func testMobileDesktopFirstMessage() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.staticTexts["UI 验证"].waitForExistence(timeout: 10))
    app.buttons["new-chat-mac-p"].tap()
    let input = app.descendants(matching: .any)["composer"].firstMatch
    XCTAssertTrue(input.waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["会话菜单"].exists)
    XCTAssertFalse(app.alerts.firstMatch.exists)
    input.tap()
    input.typeText("Unsent")
    capture("empty-conversation")
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(app.buttons["new-chat-mac-p"].waitForExistence(timeout: 6))
    app.buttons["会话"].tap()
    let count = app.descendants(matching: .any)["overview-会话"].firstMatch
    XCTAssertTrue(count.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertEqual(count.value as? String, "3")
    app.buttons["项目"].tap()
    XCTAssertTrue(app.buttons["new-chat-mac-p"].wait(for: \.isHittable, toEqual: true, timeout: 5))
    app.buttons["new-chat-mac-p"].tap()
    sendFirstMessage(app, "Phone task")
    checkReplyHeader(app)
    XCTAssertTrue(app.navigationBars.staticTexts["Phone task"].exists)
    capture("first-message-stream")
    XCTAssertTrue(app.staticTexts["Fixture complete"].waitForExistence(timeout: 12))
    XCTAssertTrue(app.navigationBars.staticTexts["Phone title"].waitForExistence(timeout: 8))
    XCTAssertEqual(app.staticTexts.matching(identifier: "Phone task").count, 1)
    app.buttons["会话菜单"].tap()
    let archive = app.buttons["归档会话"].firstMatch
    XCTAssertTrue(archive.wait(for: \.isEnabled, toEqual: true, timeout: 6))
    XCTAssertTrue(archive.isHittable)
    capture("archive-menu")
    archive.tap()
    app.alerts.firstMatch.buttons["取消"].tap()
    XCTAssertTrue(app.navigationBars.staticTexts["Phone title"].exists)
    app.buttons["会话菜单"].tap()
    archive.tap()
    app.alerts.firstMatch.buttons["归档"].tap()
    XCTAssertTrue(app.buttons["项目组筛选"].wait(for: \.isHittable, toEqual: true, timeout: 8))
    XCTAssertFalse(
      app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Phone title")).firstMatch
        .exists)
    XCTAssertTrue(
      app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Desktop conversation"))
        .firstMatch.exists)
  }

  @MainActor
  private func dismissQueue(_ app: XCUIApplication) {
    let bar = app.navigationBars["任务队列"]
    XCTAssertTrue(bar.exists)
    XCTAssertFalse(bar.buttons["完成"].exists)
    let start = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    start.press(
      forDuration: 0.05,
      thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
    XCTAssertTrue(bar.waitForNonExistence(timeout: 5))
  }

  @MainActor
  private func swipeQueueRow(_ app: XCUIApplication, _ prompt: String) {
    let cell = app.cells.containing(.staticText, identifier: prompt).firstMatch
    XCTAssertTrue(cell.wait(for: \.isHittable, toEqual: true, timeout: 5))
    cell.swipeLeft(velocity: .fast)
    XCTAssertTrue(app.buttons["删除"].wait(for: \.isHittable, toEqual: true, timeout: 5))
  }

  @MainActor
  private func deleteQueueRow(_ app: XCUIApplication, _ prompt: String) {
    swipeQueueRow(app, prompt)
    app.buttons["删除"].tap()
    XCTAssertTrue(app.cells.staticTexts[prompt].waitForNonExistence(timeout: 5))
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
    sendFirstMessage(app, "Hello")
    app.navigationBars.buttons.firstMatch.tap()
    let reopened = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Hello"))
      .firstMatch
    XCTAssertTrue(reopened.wait(for: \.isHittable, toEqual: true, timeout: 5))
    reopened.tap()
    XCTAssertTrue(app.staticTexts["Streaming 续传"].waitForExistence(timeout: 10))
    // The navigation title also uses the initial prompt.
    XCTAssertEqual(app.scrollViews.staticTexts.matching(identifier: "Hello").count, 1)
    XCTAssertEqual(app.staticTexts.matching(identifier: "Streaming 续传").count, 1)
    XCTAssertFalse(app.staticTexts["Streaming"].exists)
    let input = app.descendants(matching: .any)["composer"].firstMatch
    XCTAssertTrue(input.waitForExistence(timeout: 8))
    XCTAssertTrue(app.buttons["引导"].waitForExistence(timeout: 8))
    input.tap()
    input.typeText("Focus")
    app.buttons["引导"].tap()
    XCTAssertTrue(app.staticTexts["引导 · Focus"].waitForExistence(timeout: 5))
    input.tap()
    input.typeText("Next")
    app.buttons["发送到任务队列"].tap()
    input.tap()
    input.typeText("Priority")
    app.buttons["发送到任务队列"].tap()
    let queue = app.buttons["waiting"]
    XCTAssertTrue(queue.waitForExistence(timeout: 5))
    queue.tap()
    swipeQueueRow(app, "Priority")
    let modify = app.collectionViews.buttons["修改"]
    XCTAssertTrue(modify.isHittable)
    capture("conversation-queue-actions")
    modify.tap()
    let editor = app.textViews["任务内容"]
    XCTAssertTrue(editor.waitForExistence(timeout: 5))
    XCTAssertEqual(editor.value as? String, "Priority")
    XCTAssertFalse(app.buttons["保存"].isEnabled)
    editor.typeText(" later")
    app.buttons["取消"].tap()
    XCTAssertTrue(editor.waitForNonExistence(timeout: 5))

    swipeQueueRow(app, "Priority")
    modify.tap()
    XCTAssertTrue(editor.waitForExistence(timeout: 5))
    XCTAssertEqual(editor.value as? String, "Priority")
    editor.typeText(" now")
    app.buttons["保存"].tap()
    let updated = app.cells.staticTexts["Priority now"]
    XCTAssertTrue(updated.waitForExistence(timeout: 5))
    XCTAssertFalse(app.cells.staticTexts["Priority"].exists)
    XCTAssertLessThan(app.cells.staticTexts["Next"].frame.midY, updated.frame.midY)
    swipeQueueRow(app, "Priority now")
    let steer = app.collectionViews.buttons["引导"]
    XCTAssertTrue(steer.isHittable)
    XCTAssertTrue(app.buttons["排序"].isHittable)
    capture("queued-steering")
    steer.tap()
    XCTAssertTrue(updated.waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["Next"].exists)
    deleteQueueRow(app, "Next")
    XCTAssertTrue(app.staticTexts["队列已清空"].waitForExistence(timeout: 5))
    dismissQueue(app)
    XCTAssertTrue(app.staticTexts["引导 · Priority now"].waitForExistence(timeout: 5))
    input.tap()
    input.typeText("Finish queue test")
    app.buttons["引导"].tap()
    XCTAssertTrue(app.staticTexts["本轮收到 Finish queue test"].waitForExistence(timeout: 8))
    XCTAssertTrue(app.buttons["全过程"].waitForExistence(timeout: 5))
    app.buttons["全过程"].firstMatch.tap()
    XCTAssertTrue(app.buttons["仅总结"].waitForExistence(timeout: 4))
    XCTAssertEqual(app.staticTexts.matching(identifier: "引导 · Priority now").count, 1)
    XCTAssertFalse(app.staticTexts["Priority now"].exists)
    XCTAssertFalse(app.staticTexts["引导 · Priority"].exists)
  }

  @MainActor
  func testTabsAndGroups() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    let original = app.staticTexts["UI 验证"]
    XCTAssertTrue(original.waitForExistence(timeout: 10))
    XCTAssertFalse(app.staticTexts["二狗子"].exists)
    XCTAssertFalse(app.staticTexts["研发工作台"].exists)
    let settings = app.buttons["默认项目"]
    XCTAssertTrue(original.isHittable)
    let sessions = app.descendants(matching: .any)["overview-会话"].firstMatch
    app.swipeLeft()
    XCTAssertTrue(sessions.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertTrue(app.buttons["会话"].isSelected)
    app.swipeLeft()
    XCTAssertTrue(settings.wait(for: \.isHittable, toEqual: true, timeout: 5))
    app.swipeRight()
    XCTAssertTrue(sessions.wait(for: \.isHittable, toEqual: true, timeout: 5))
    app.swipeRight()
    XCTAssertTrue(original.wait(for: \.isHittable, toEqual: true, timeout: 5))
    app.buttons["设置"].tap()
    XCTAssertTrue(settings.wait(for: \.isHittable, toEqual: true, timeout: 5))
    app.buttons["项目"].tap()
    XCTAssertTrue(original.wait(for: \.isHittable, toEqual: true, timeout: 5))
    let menu = app.buttons["codex-mobile 项目菜单"].firstMatch
    let project = app.buttons["codex-mobile"]
    XCTAssertEqual(project.value as? String, "并行")
    menu.tap()
    app.buttons["切换为串行"].tap()
    XCTAssertEqual(project.value as? String, "串行")
    capture("serial-project")
    menu.tap()
    app.buttons["切换为并行"].tap()
    XCTAssertEqual(project.value as? String, "并行")
    menu.tap()
    app.buttons["新建项目分组"].firstMatch.tap()
    let dialog = app.alerts.firstMatch
    dialog.textFields.firstMatch.tap()
    dialog.textFields.firstMatch.typeText("Mobile")
    dialog.buttons["新建并加入"].tap()
    let custom = app.staticTexts["Mobile"]
    XCTAssertTrue(custom.waitForExistence(timeout: 5))
    XCTAssertEqual(menu.value as? String, "Mobile")
    menu.tap()
    app.buttons["恢复默认分组"].firstMatch.tap()
    XCTAssertTrue(original.waitForExistence(timeout: 5))
    menu.tap()
    app.buttons["添加到项目分组"].firstMatch.tap()
    app.buttons["Mobile"].firstMatch.tap()
    XCTAssertTrue(custom.waitForExistence(timeout: 5))
    XCTAssertEqual(menu.value as? String, "Mobile")
    let group = app.buttons["项目组筛选"]
    group.tap()
    app.buttons["Mobile"].firstMatch.tap()
    XCTAssertEqual(group.value as? String, "Mobile")
    XCTAssertFalse(app.buttons["Desktop example"].exists)
    menu.tap()
    app.buttons["添加到项目分组"].firstMatch.tap()
    app.buttons["Codex 项目"].firstMatch.tap()
    XCTAssertTrue(app.staticTexts["该项目组暂无项目"].waitForExistence(timeout: 5))
    XCTAssertFalse(project.exists)
    app.terminate()
    app.launch()
    XCTAssertTrue(app.staticTexts["该项目组暂无项目"].waitForExistence(timeout: 8))
    XCTAssertEqual(group.value as? String, "Mobile")
    group.tap()
    app.buttons["全部"].firstMatch.tap()
    XCTAssertTrue(project.waitForExistence(timeout: 5))
    XCTAssertFalse(custom.exists)
    app.buttons["会话"].tap()
    XCTAssertTrue(sessions.wait(for: \.isHittable, toEqual: true, timeout: 5))
    let items = app.descendants(matching: .any)
    XCTAssertEqual(items["overview-项目组"].firstMatch.value as? String, "1")
    XCTAssertEqual(items["overview-项目"].firstMatch.value as? String, "2")
    let chatTotal = try XCTUnwrap(items["overview-会话"].firstMatch.value as? String)
    let expand = app.buttons["展开项目分布"]
    if !expand.isHittable { app.swipeUp() }
    expand.tap()
    XCTAssertTrue(items["distribution-Codex 项目"].firstMatch.waitForExistence(timeout: 5))
    XCTAssertEqual(
      items["distribution-Codex 项目"].firstMatch.value as? String, "2 个项目 · \(chatTotal) 个会话")
    XCTAssertFalse(items["distribution-Mobile"].firstMatch.exists)
    app.buttons["项目"].tap()
    XCTAssertTrue(menu.wait(for: \.isHittable, toEqual: true, timeout: 5))
    menu.tap()
    app.buttons["恢复默认分组"].firstMatch.tap()
    XCTAssertTrue(original.waitForExistence(timeout: 5))
  }

  @MainActor
  func testRunningCommands() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.staticTexts["UI 验证"].waitForExistence(timeout: 10))
    app.buttons["新建会话"].firstMatch.tap()
    sendFirstMessage(app, "Command batch")
    let running = app.buttons["正在执行 2 条命令"]
    let command = app.descendants(matching: .any).matching(
      NSPredicate(format: "label CONTAINS 'printf first'")
    ).firstMatch
    XCTAssertTrue(running.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertFalse(command.exists)
    capture("commands-running")
    running.tap()
    XCTAssertTrue(command.wait(for: \.isHittable, toEqual: true, timeout: 4))
    command.tap()
    let output = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'first output'"))
      .firstMatch
    XCTAssertTrue(output.waitForExistence(timeout: 4))
    let done = app.buttons["执行了 2 条命令"]
    XCTAssertTrue(done.waitForExistence(timeout: 16))
    XCTAssertTrue(output.exists)
    XCTAssertEqual(done.value as? String, "已展开")
    capture("commands-complete")
    done.tap()
    XCTAssertFalse(command.exists)
  }

  @MainActor
  func testSessionListMode() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    let mode = app.buttons["session-list-mode"]
    let row = app.buttons["active-mac-busy-a"]
    func showSessions() {
      app.launch()
      XCTAssertTrue(app.staticTexts["UI 验证"].waitForExistence(timeout: 10))
      app.buttons["会话"].tap()
      XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 5))
    }
    showSessions()
    if mode.label == "隐藏项目名称" { mode.tap() }
    let overview = app.descendants(matching: .any)["overview-项目组"].firstMatch
    for title in app.staticTexts.matching(identifier: "会话").allElementsBoundByIndex {
      XCTAssertGreaterThanOrEqual(title.frame.minY, overview.frame.minY)
    }
    let compact = row.frame
    XCTAssertFalse(row.label.contains("Desktop example"))
    mode.tap()
    XCTAssertTrue(row.label.contains("Desktop example"))
    XCTAssertEqual(row.frame, compact)
    capture("active-project-names")
    app.terminate()
    showSessions()
    XCTAssertEqual(mode.label, "隐藏项目名称")
    XCTAssertTrue(row.label.contains("Desktop example"))
    mode.tap()
    XCTAssertFalse(row.label.contains("Desktop example"))
  }

  @MainActor
  private func notificationSettings(merge: Bool) -> (XCUIApplication, XCUIApplication) {
    continueAfterFailure = false
    let app = XCUIApplication()
    let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    app.launch()
    XCTAssertTrue(app.staticTexts["UI 验证"].waitForExistence(timeout: 10))
    app.buttons["设置"].tap()
    let row = app.buttons["任务完成通知"]
    XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 5))
    row.tap()
    let enable = app.buttons["开启任务完成通知"]
    if enable.waitForExistence(timeout: 2) {
      enable.tap()
      let allow = system.alerts.firstMatch.buttons.matching(
        NSPredicate(format: "label == 'Allow' OR label == '允许'")
      ).firstMatch
      XCTAssertTrue(allow.waitForExistence(timeout: 5))
      allow.tap()
    }
    let test = app.buttons["发送测试通知"]
    XCTAssertTrue(test.wait(for: \.isHittable, toEqual: true, timeout: 5))
    let toggle = app.switches["merge-queue-notifications"].firstMatch
    XCTAssertTrue(toggle.waitForExistence(timeout: 5))
    let value = merge ? "1" : "0"
    if toggle.value as? String != value {
      toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
    }
    XCTAssertEqual(toggle.value as? String, value)
    return (app, system)
  }

  @MainActor
  func testTaskCompletionNotification() throws {
    let (app, system) = notificationSettings(merge: false)
    app.buttons["发送测试通知"].tap()
    func banner(_ label: String) -> XCUIElement {
      system.descendants(matching: .any).matching(
        NSPredicate(format: "label CONTAINS %@", label)
      ).firstMatch
    }
    let preview = banner("测试通知")
    XCTAssertTrue(preview.waitForExistence(timeout: 6))
    capture("notification-preview")
    preview.swipeUp()
    app.buttons["完成"].tap()
    app.buttons["项目"].tap()
    let create = app.buttons["新建会话"].firstMatch
    XCTAssertTrue(create.wait(for: \.isHittable, toEqual: true, timeout: 5))
    create.tap()
    sendFirstMessage(app, "Notification example")
    // The standalone fixture finishes after 34 s. Leave part of that
    // interval for the simulator's limited UIKit background execution.
    XCTAssertFalse(app.staticTexts["Fixture complete"].waitForExistence(timeout: 10))
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(app.buttons["项目"].waitForExistence(timeout: 5))
    XCUIDevice.shared.press(.home)
    let result = banner("Notification example")
    XCTAssertTrue(result.waitForExistence(timeout: 40))
    XCTAssertTrue(banner("任务已完成").exists)
    capture("notification-task")
    result.tap()
    XCTAssertTrue(app.staticTexts["Fixture complete"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.staticTexts["Notification example"].firstMatch.exists)
    archiveExample(app)
  }

  @MainActor
  func testMergedCompletionNotification() async throws {
    let (app, system) = notificationSettings(merge: true)
    app.buttons["完成"].tap()
    app.buttons["项目"].tap()
    let hosts = app.buttons["连接设置"]
    XCTAssertTrue(hosts.wait(for: \.isHittable, toEqual: true, timeout: 5))
    hosts.tap()
    app.buttons["连接 Notebook"].tap()
    XCTAssertTrue(app.buttons["sample 项目菜单"].waitForExistence(timeout: 8))
    // Studio deliberately has two permanently active desktop conversations.
    // Notebook must drain independently and survive a process replacement.
    let first = "Queue reminder one"
    let second = "Queue reminder two"
    for prompt in [first, second] {
      let create = app.buttons["新建会话"].firstMatch
      XCTAssertTrue(create.wait(for: \.isHittable, toEqual: true, timeout: 5))
      create.tap()
      sendFirstMessage(app, prompt)
      app.navigationBars.buttons.firstMatch.tap()
    }
    let single = system.descendants(matching: .any).matching(
      NSPredicate(format: "label CONTAINS %@", first)
    ).firstMatch
    XCTAssertFalse(single.waitForExistence(timeout: 12))
    app.terminate()
    try await Task.sleep(for: .seconds(13))
    app.launch()
    let summary = system.descendants(matching: .any).matching(
      NSPredicate(format: "label CONTAINS %@", "已完成 2 个任务")
    ).firstMatch
    XCTAssertTrue(summary.waitForExistence(timeout: 12))
    capture("notification-summary")
    summary.tap()
    XCTAssertTrue(app.navigationBars["排队任务"].waitForExistence(timeout: 8))
    let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", first)).firstMatch
    XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 6))
    XCTAssertTrue(
      app.buttons.matching(NSPredicate(format: "label CONTAINS %@", second)).firstMatch.exists)
    capture("notification-queue")
    row.tap()
    XCTAssertTrue(app.staticTexts["Fixture complete"].waitForExistence(timeout: 8))
    XCTAssertTrue(app.staticTexts[first].firstMatch.exists)
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(app.navigationBars["排队任务"].waitForExistence(timeout: 5))
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(hosts.wait(for: \.isHittable, toEqual: true, timeout: 5))
    hosts.tap()
    app.buttons["连接 Studio"].tap()
    XCTAssertTrue(app.staticTexts["UI 验证"].waitForExistence(timeout: 10))
  }

  @MainActor
  func testSessionCompletion() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.staticTexts["UI 验证"].waitForExistence(timeout: 10))
    let prior = app.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "Desktop conversation")
    ).firstMatch
    prior.tap()
    XCTAssertTrue(app.staticTexts["Earlier answer"].waitForExistence(timeout: 8))
    app.navigationBars.buttons.firstMatch.tap()
    let sessions = app.buttons["会话"]
    sessions.tap()
    let menu = app.buttons["menu-completed-mac-desktop-test"]
    XCTAssertTrue(menu.wait(for: \.isHittable, toEqual: true, timeout: 5))
    menu.tap()
    let create = app.buttons["新建会话"].firstMatch
    XCTAssertTrue(create.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertFalse(app.staticTexts["Earlier answer"].exists)
    capture("session-menu")
    create.tap()
    XCTAssertTrue(app.staticTexts["Desktop example"].firstMatch.waitForExistence(timeout: 5))
    sendFirstMessage(app, "Session result")
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(sessions.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertTrue(sessions.isSelected)
    let result = app.buttons.matching(
      NSPredicate(format: "identifier BEGINSWITH 'completed-' AND label == 'Phone title'")
    ).firstMatch
    XCTAssertTrue(result.wait(for: \.isHittable, toEqual: true, timeout: 15))
    XCTAssertEqual(result.value as? String, "未读")
    let completed = app.buttons["completed-mac-desktop-test"]
    XCTAssertEqual(completed.value as? String, "已读")
    let unread = app.buttons.matching(
      NSPredicate(format: "identifier BEGINSWITH 'completed-' AND value == '未读'"))
    XCTAssertTrue(app.staticTexts["最近完成(\(unread.count))"].isHittable)
    let mark = app.buttons["全部已读"]
    XCTAssertTrue(mark.isHittable)
    capture("new-completion")
    mark.tap()
    XCTAssertTrue(mark.waitForNonExistence(timeout: 4))
    XCTAssertTrue(app.staticTexts["最近完成"].waitForExistence(timeout: 4))
    XCTAssertFalse(app.staticTexts["最近完成(0)"].exists)
    XCTAssertEqual(completed.value as? String, "已读")
    capture("read-completion")
    XCTAssertEqual(result.value as? String, "已读")
    app.terminate()
    app.launch()
    XCTAssertTrue(app.staticTexts["UI 验证"].waitForExistence(timeout: 10))
    sessions.tap()
    XCTAssertTrue(result.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertFalse(mark.exists)
    XCTAssertEqual(result.value as? String, "已读")
    result.tap()
    XCTAssertTrue(app.staticTexts["Fixture complete"].waitForExistence(timeout: 6))
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(result.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertEqual(result.value as? String, "已读")
    XCTAssertTrue(sessions.isSelected)
    result.tap()
    XCTAssertTrue(app.staticTexts["Fixture complete"].waitForExistence(timeout: 6))
    app.buttons["会话菜单"].tap()
    let archive = app.buttons["归档会话"].firstMatch
    XCTAssertTrue(archive.wait(for: \.isEnabled, toEqual: true, timeout: 6))
    archive.tap()
    app.alerts.firstMatch.buttons["归档"].tap()
    XCTAssertTrue(sessions.wait(for: \.isHittable, toEqual: true, timeout: 8))
    XCTAssertFalse(result.exists)
  }

  @MainActor
  private func openExample(_ prompt: String) -> XCUIApplication {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.staticTexts["UI 验证"].waitForExistence(timeout: 12))
    app.buttons["新建会话"].firstMatch.tap()
    let input = app.descendants(matching: .any)["composer"].firstMatch
    XCTAssertTrue(input.waitForExistence(timeout: 6))
    input.tap()
    input.typeText(prompt)
    app.buttons["发送到任务队列"].tap()
    return app
  }

  @MainActor
  private func openQuestion(_ prompt: String) -> XCUIApplication {
    let app = openExample(prompt)
    XCTAssertTrue(app.buttons["submit-reply"].waitForExistence(timeout: 8))
    return app
  }

  // The suite shares a fixture catalog. Leave the project's three visible
  // slots free for subsequent navigation and queue tests.
  @MainActor
  private func archiveExample(_ app: XCUIApplication, returningTo button: String = "项目组筛选") {
    app.buttons["会话菜单"].tap()
    let archive = app.buttons["归档会话"].firstMatch
    XCTAssertTrue(archive.wait(for: \.isEnabled, toEqual: true, timeout: 6))
    archive.tap()
    app.alerts.firstMatch.buttons["归档"].tap()
    XCTAssertTrue(app.buttons[button].wait(for: \.isHittable, toEqual: true, timeout: 8))
  }

  @MainActor
  func testRetryInBranch() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.staticTexts["UI 验证"].waitForExistence(timeout: 10))
    app.buttons["new-chat-mac-p"].tap()
    let input = app.descendants(matching: .any)["composer"].firstMatch
    XCTAssertTrue(input.waitForExistence(timeout: 6))
    input.tap()
    input.typeText("Branch setup")
    let send = app.buttons["发送到任务队列"]
    send.tap()
    XCTAssertTrue(app.staticTexts["等待下一条消息"].waitForExistence(timeout: 8))
    input.tap()
    input.typeText("Keep context")
    send.tap()
    let branch = app.buttons["在分支中继续"]
    XCTAssertTrue(branch.wait(for: \.isHittable, toEqual: true, timeout: 10))
    app.buttons["重试"].tap()
    XCTAssertTrue(branch.wait(for: \.isHittable, toEqual: true, timeout: 6))
    XCTAssertFalse(app.buttons["waiting"].exists)
    XCTAssertEqual(app.scrollViews.staticTexts.matching(identifier: "Keep context").count, 1)
    capture("retry-branch")
    branch.tap()
    app.buttons["取消"].firstMatch.tap()
    input.tap()
    input.typeText("Draft")
    branch.tap()
    app.buttons["创建分支并发送"].tap()
    XCTAssertTrue(app.staticTexts["分支收到原消息"].waitForExistence(timeout: 10))
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(app.buttons["查看分支"].waitForExistence(timeout: 6))
    XCTAssertEqual(input.value as? String, "Draft")
    XCTAssertFalse(app.buttons["重试"].exists)
    app.buttons["查看分支"].tap()
    XCTAssertTrue(app.staticTexts["分支收到原消息"].waitForExistence(timeout: 6))
    app.buttons["会话菜单"].tap()
    app.buttons["归档会话"].firstMatch.tap()
    app.alerts.firstMatch.buttons["归档"].tap()
    XCTAssertTrue(app.staticTexts["等待下一条消息"].waitForExistence(timeout: 6))
    archiveExample(app)
  }

  @MainActor
  func testRetryUnsent() throws {
    let app = openExample("Retry setup")
    XCTAssertTrue(app.staticTexts["等待下一条消息"].waitForExistence(timeout: 8))
    let input = app.descendants(matching: .any)["composer"].firstMatch
    input.tap()
    input.typeText("Retry original")
    app.buttons["发送到任务队列"].tap()
    let retry = app.buttons["重试"]
    XCTAssertTrue(app.buttons["waiting"].waitForExistence(timeout: 5))
    XCTAssertFalse(retry.exists)
    XCTAssertTrue(retry.wait(for: \.isHittable, toEqual: true, timeout: 8))
    capture("retry-unsent")
    app.navigationBars.buttons.firstMatch.tap()
    let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Retry setup'")).firstMatch
    XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 5))
    row.tap()
    XCTAssertTrue(retry.wait(for: \.isEnabled, toEqual: true, timeout: 5))
    input.tap()
    input.typeText("Keep this draft")
    retry.tap()
    XCTAssertTrue(app.staticTexts["已收到原消息"].waitForExistence(timeout: 8))
    XCTAssertEqual(input.value as? String, "Keep this draft")
    XCTAssertFalse(retry.exists)
    XCTAssertEqual(app.scrollViews.staticTexts.matching(identifier: "Retry original").count, 1)
    capture("retry-sent")
    archiveExample(app)
  }

  @MainActor
  func testVisualization() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    let create = app.buttons["new-chat-mac-p"].firstMatch
    XCTAssertTrue(create.wait(for: \.isHittable, toEqual: true, timeout: 12))
    create.tap()
    let composer = app.descendants(matching: .any)["composer"].firstMatch
    XCTAssertTrue(composer.waitForExistence(timeout: 6))
    composer.tap()
    composer.typeText("Diagram example")
    app.buttons["发送到任务队列"].tap()
    XCTAssertTrue(app.staticTexts["统计口径"].firstMatch.waitForExistence(timeout: 10))
    XCTAssertTrue(app.staticTexts["设备总数 12"].firstMatch.waitForExistence(timeout: 10))
    XCTAssertFalse(
      app.staticTexts.matching(
        NSPredicate(format: "label CONTAINS 'visualize' OR label CONTAINS '.html'")
      ).firstMatch.exists)
    capture("visualization-inline")
    let detail = app.descendants(matching: .any)["查看明细"].firstMatch
    XCTAssertTrue(detail.wait(for: \.isHittable, toEqual: true, timeout: 5))
    detail.tap()
    let update = app.buttons["更新图表"].firstMatch
    XCTAssertTrue(update.wait(for: \.isHittable, toEqual: true, timeout: 5))
    app.buttons["放大查看"].firstMatch.tap()
    XCTAssertTrue(app.navigationBars["交互图表"].waitForExistence(timeout: 6))
    app.buttons["宽屏查看"].firstMatch.tap()
    XCTAssertTrue(app.staticTexts["宽屏明细"].firstMatch.waitForExistence(timeout: 5))
    app.buttons["适应屏幕"].firstMatch.tap()
    XCTAssertTrue(app.staticTexts["宽屏明细"].firstMatch.waitForNonExistence(timeout: 5))
    XCTAssertTrue(update.wait(for: \.isHittable, toEqual: true, timeout: 5))
    update.tap()
    XCTAssertTrue(app.buttons["已更新"].firstMatch.waitForExistence(timeout: 5))
    capture("visualization-expanded")
    app.navigationBars["交互图表"].buttons["完成"].tap()
    XCTAssertTrue(app.buttons["已更新"].firstMatch.wait(for: \.isHittable, toEqual: true, timeout: 5))
    app.buttons["回放缓存"].firstMatch.tap()
    XCTAssertTrue(app.buttons["重播"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.staticTexts["设备总数 12"].firstMatch.waitForExistence(timeout: 8))
    capture("visualization-replay")
    app.navigationBars["回放缓存"].buttons["完成"].tap()
    archiveExample(app)
  }

  @MainActor
  func testBrowserActivity() throws {
    let app = openExample("Browser example")
    let title = app.staticTexts["浏览器 · Detected workspace startup failure"].firstMatch
    let raw = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '::browser-complete'"))
    XCTAssertTrue(app.staticTexts["浏览器"].waitForExistence(timeout: 5))
    XCTAssertFalse(raw.firstMatch.exists)
    XCTAssertTrue(title.waitForExistence(timeout: 6))
    XCTAssertTrue(app.staticTexts["Fixture complete"].waitForExistence(timeout: 8))
    XCTAssertFalse(title.exists)
    app.buttons["全过程"].tap()
    XCTAssertTrue(title.wait(for: \.isHittable, toEqual: true, timeout: 4))
    XCTAssertFalse(raw.firstMatch.exists)
    XCTAssertLessThanOrEqual(title.frame.maxX, app.frame.maxX)
    capture("browser-activity")
    app.buttons["仅总结"].tap()
    app.buttons["回放缓存"].firstMatch.tap()
    XCTAssertTrue(app.buttons["重播"].waitForExistence(timeout: 10))
    XCTAssertTrue(title.isHittable)
    XCTAssertFalse(raw.firstMatch.exists)
    app.navigationBars["回放缓存"].buttons["完成"].tap()
    archiveExample(app)
  }

  @MainActor
  func testFileChanges() throws {
    let app = openExample("File batch")
    let groups = app.buttons.matching(identifier: "文件变更")
    let group = groups.firstMatch
    let source = app.staticTexts["src/Chat.swift"]
    let note = app.staticTexts["docs/使用 说明.md"]
    func checkList() {
      XCTAssertEqual(groups.count, 1)
      XCTAssertEqual(group.value as? String, "已展开")
      for path in ["src/Chat.swift", "tests/Chat.swift", "docs/使用 说明.md"] {
        XCTAssertEqual(app.staticTexts.matching(identifier: path).count, 1)
      }
    }
    XCTAssertTrue(group.wait(for: \.isHittable, toEqual: true, timeout: 6))
    XCTAssertEqual(groups.count, 1)
    XCTAssertFalse(source.exists)
    capture("file-changes-collapsed")
    group.tap()
    XCTAssertTrue(source.waitForExistence(timeout: 4))
    XCTAssertTrue(note.waitForExistence(timeout: 8))
    checkList()
    capture("file-changes-expanded")
    group.tap()
    XCTAssertFalse(source.exists)
    XCTAssertTrue(app.buttons["全过程"].waitForExistence(timeout: 12))
    app.buttons["全过程"].tap()
    XCTAssertTrue(group.wait(for: \.isHittable, toEqual: true, timeout: 5))
    group.tap()
    checkList()
    app.buttons["仅总结"].tap()
    app.buttons["回放缓存"].firstMatch.tap()
    XCTAssertTrue(app.buttons["重播"].waitForExistence(timeout: 14))
    XCTAssertTrue(app.staticTexts["4 / 4"].exists)
    group.tap()
    checkList()
    capture("file-changes-replay")
    app.navigationBars["回放缓存"].buttons["完成"].tap()
    archiveExample(app)
  }

  @MainActor
  func testToolGroups() throws {
    let app = openExample("Tool batch")
    XCTAssertTrue(app.staticTexts["Fixture complete"].waitForExistence(timeout: 8))
    app.buttons["全过程"].tap()
    let groups = app.buttons.matching(NSPredicate(format: "label == '调用了 2 次工具'"))
    let first = groups.element(boundBy: 0)
    XCTAssertTrue(first.waitForExistence(timeout: 4))
    XCTAssertEqual(groups.count, 2)
    XCTAssertTrue(app.buttons["执行了 1 条命令"].exists)
    let calls = app.buttons.matching(NSPredicate(format: "label CONTAINS 'search_service.web_run'"))
    XCTAssertEqual(calls.count, 0)
    first.tap()
    XCTAssertEqual(calls.count, 2)
    XCTAssertEqual(groups.element(boundBy: 1).value as? String, "已折叠")
    calls.firstMatch.tap()
    XCTAssertTrue(app.staticTexts["codex_apps search_service.web_run"].waitForExistence(timeout: 4))
    capture("tools-expanded")
    first.tap()
    XCTAssertEqual(calls.count, 0)
    // The accessibility tree also includes the conversation behind the replay sheet.
    app.buttons["仅总结"].tap()
    XCTAssertEqual(groups.count, 0)
    app.buttons["回放缓存"].firstMatch.tap()
    XCTAssertTrue(app.buttons["重播"].waitForExistence(timeout: 18))
    XCTAssertEqual(groups.count, 2)
    groups.element(boundBy: 1).tap()
    XCTAssertTrue(app.buttons["搜索 offline example"].exists)
    capture("tools-replay")
    app.navigationBars["回放缓存"].buttons["完成"].tap()
    archiveExample(app)
  }

  @MainActor
  func testReplyWhileStreaming() throws {
    let app = openQuestion("Streaming question")
    let note = app.descendants(matching: .any)["reply-text-note"].firstMatch
    let submit = app.buttons["submit-reply"]
    note.tap()
    note.typeText("Still")
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4))
    XCTAssertTrue(note.wait(for: \.isHittable, toEqual: true, timeout: 4))
    let y = note.frame.midY
    let updates = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '已检查第'"))
    let before = updates.count
    for _ in 0..<5 {
      Thread.sleep(forTimeInterval: 0.5)
      XCTAssertEqual(note.frame.midY, y, accuracy: 1)
      XCTAssertLessThanOrEqual(note.frame.maxY, submit.frame.minY)
      XCTAssertTrue(submit.isHittable)
    }
    XCTAssertGreaterThan(updates.count, before)
    capture("streaming-question")
    note.typeText(" here")
    submit.tap()
    XCTAssertTrue(app.staticTexts["已收到完整回复"].waitForExistence(timeout: 8))
    XCTAssertFalse(submit.exists)
    archiveExample(app)
  }

  @MainActor
  func testInteractiveReply() throws {
    let app = openQuestion("Interactive example")
    XCTAssertTrue(app.buttons["待回复"].exists)
    app.navigationBars.buttons.firstMatch.tap()
    let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Interactive example'"))
      .firstMatch
    XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 5))
    row.tap()
    let reply = app.buttons["submit-reply"]
    XCTAssertTrue(reply.waitForExistence(timeout: 6))
    XCTAssertFalse(reply.isEnabled)
    app.buttons["reply-option-letter-A"].tap()
    let b = app.buttons["reply-option-letter-B"]
    b.tap()
    XCTAssertTrue(b.isSelected)
    XCTAssertFalse(reply.isEnabled)
    capture("interactive-choice")
    let note = app.descendants(matching: .any)["reply-text-note"].firstMatch
    note.tap()
    note.typeText("Hi")
    XCTAssertTrue(reply.wait(for: \.isEnabled, toEqual: true, timeout: 5))
    capture("interactive-text")
    reply.tap()
    XCTAssertTrue(app.staticTexts["B 的下一个字母是 C。Hi"].waitForExistence(timeout: 8))
    XCTAssertFalse(reply.exists)
    app.buttons["全过程"].tap()
    XCTAssertTrue(app.staticTexts["回复 · B\nHi"].waitForExistence(timeout: 5))
    XCTAssertFalse(reply.exists)
    archiveExample(app)
  }

  @MainActor
  func testAsyncReply() throws {
    let app = openQuestion("Async example")
    app.buttons["reply-option-0-Blue"].tap()
    app.buttons["submit-reply"].tap()
    XCTAssertTrue(app.staticTexts["本轮收到 Blue"].waitForExistence(timeout: 8))
    XCTAssertFalse(app.buttons["submit-reply"].exists)
    archiveExample(app)
  }

  @MainActor
  func testLetterReply() throws {
    let app = openQuestion("Letter example")
    app.buttons["reply-option-choice-B"].tap()
    capture("letter-choice")
    app.buttons["submit-reply"].tap()
    XCTAssertTrue(app.staticTexts["下一轮收到 B"].waitForExistence(timeout: 8))
    XCTAssertFalse(app.buttons["submit-reply"].exists)
    archiveExample(app)
  }

  @MainActor
  func testPromptLinks() throws {
    let url = "https://example.invalid/models/Example-3.3-flash"
    let app = openExample("Review [\(url)](\(url))\nSee [details](https://example.invalid/docs)")
    XCTAssertTrue(app.staticTexts["收到原始 Markdown"].waitForExistence(timeout: 8))
    let body = app.staticTexts.matching(
      NSPredicate(format: "label == %@", "Review \(url)\nSee details"))
    func checkLinks() {
      // The conversation is still in the hierarchy behind the replay sheet.
      XCTAssertTrue(body.allElementsBoundByIndex.contains { $0.isHittable })
      // Older SwiftUI versions expose the entire paragraph as one static text.
      guard #available(iOS 26, *) else { return }
      for label in [url, "details"] {
        let links = app.links.matching(NSPredicate(format: "label == %@", label))
        XCTAssertTrue(links.allElementsBoundByIndex.contains { $0.isHittable }, label)
      }
    }
    checkLinks()
    capture("prompt-links")
    app.buttons["回放缓存"].firstMatch.tap()
    let playback = app.navigationBars["回放缓存"]
    XCTAssertTrue(playback.waitForExistence(timeout: 5))
    checkLinks()
    playback.buttons["完成"].tap()
    XCTAssertTrue(playback.waitForNonExistence(timeout: 5))
    archiveExample(app)
  }

  @MainActor
  func testMarkdown() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.staticTexts["UI 验证"].waitForExistence(timeout: 10))
    app.buttons["新建会话"].firstMatch.tap()
    let composer = app.descendants(matching: .any)["composer"].firstMatch
    XCTAssertTrue(composer.waitForExistence(timeout: 6))
    composer.tap()
    composer.typeText("Markdown example")
    app.buttons["发送到任务队列"].tap()
    let title = app.staticTexts["四、当前版本需要哪些改造"]
    let item = app.staticTexts["产品更名"]
    XCTAssertTrue(item.waitForExistence(timeout: 8))
    capture("markdown-stream")
    XCTAssertTrue(app.staticTexts["## 保留代码标记"].waitForExistence(timeout: 12))
    XCTAssertTrue(title.exists)
    XCTAssertTrue(app.staticTexts["P0 — 首次提审前完成"].exists)
    XCTAssertTrue(app.staticTexts["先检查必要功能"].exists)
    XCTAssertGreaterThan(title.frame.height, item.frame.height)
    let suggestion = app.staticTexts["使用独立品牌"]
    XCTAssertEqual(item.frame.minX, app.staticTexts["改造"].frame.minX, accuracy: 2)
    XCTAssertGreaterThan(suggestion.frame.minX, item.frame.maxX)
    XCTAssertEqual(suggestion.frame.minY, item.frame.minY, accuracy: 2)
    let wrapped = app.staticTexts["增加英文支持，同时保留简体中文界面"]
    XCTAssertLessThanOrEqual(wrapped.frame.maxX, app.frame.maxX)
    if app.frame.width <= 440 { XCTAssertGreaterThan(wrapped.frame.height, item.frame.height) }
    capture("markdown-summary")
    let last = app.staticTexts["最后一格"]
    if app.frame.width <= 440 { XCTAssertFalse(last.isHittable) }
    if !last.isHittable { app.staticTexts["第二列"].swipeLeft() }
    XCTAssertTrue(last.wait(for: \.isHittable, toEqual: true, timeout: 5))
    capture("markdown-wide")
  }

  @MainActor
  func testTranscriptEntry() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.staticTexts["UI 验证"].waitForExistence(timeout: 12))
    let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'First task'")).firstMatch
    let latest = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '进度 8，'"))
      .firstMatch
    let jump = app.buttons["回到最新"]
    for attempt in 0...1 {
      XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 8))
      row.tap()
      XCTAssertTrue(latest.wait(for: \.isHittable, toEqual: true, timeout: 8))
      XCTAssertFalse(jump.exists)
      // A row can still be hittable when an earlier turn draws behind its text.
      // Compare the actual pixels with the same row after scrolling back.
      let entry = latest.screenshot().pngRepresentation
      capture(attempt == 0 ? "long-history" : "cached-history")
      app.swipeDown()
      XCTAssertTrue(jump.waitForExistence(timeout: 5))
      XCTAssertFalse(latest.isHittable)
      jump.tap()
      XCTAssertTrue(latest.wait(for: \.isHittable, toEqual: true, timeout: 6))
      XCTAssertTrue(jump.waitForNonExistence(timeout: 4))
      XCTAssertEqual(latest.screenshot().pngRepresentation, entry)
      app.navigationBars.buttons.firstMatch.tap()
    }
  }

  @MainActor
  func testTranscriptCompletion() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.staticTexts["UI 验证"].waitForExistence(timeout: 12))
    app.buttons["新建会话"].firstMatch.tap()
    let composer = app.descendants(matching: .any)["composer"].firstMatch
    XCTAssertTrue(composer.waitForExistence(timeout: 6))
    composer.tap()
    composer.typeText("Long transcript")
    app.buttons["发送到任务队列"].tap()
    let lastLine = app.staticTexts["本轮回复结束"].firstMatch
    XCTAssertTrue(lastLine.wait(for: \.isHittable, toEqual: true, timeout: 20))
    XCTAssertFalse(app.buttons["回到最新"].exists)
    capture("long-completed")
    app.navigationBars.buttons.firstMatch.tap()
    let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Long transcript'"))
      .firstMatch
    XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 6))
    row.tap()
    XCTAssertTrue(lastLine.wait(for: \.isHittable, toEqual: true, timeout: 8))
    composer.tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 6))
    XCTAssertTrue(lastLine.wait(for: \.isHittable, toEqual: true, timeout: 6))
    XCTAssertLessThanOrEqual(lastLine.frame.maxY, composer.frame.minY)
    capture("long-keyboard")
  }

  @MainActor
  func testQueueManager() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.staticTexts["UI 验证"].waitForExistence(timeout: 10))
    app.buttons["会话"].tap()
    let manage = app.buttons["manage-queue"]
    let first = "Review changes"
    let second = "Check tests"
    let third = "Update docs"
    let updated = third + " today"
    func back() { app.navigationBars.buttons.firstMatch.tap() }
    func queue(_ prompts: [String], in chat: String) {
      let row = app.buttons["active-mac-busy-" + chat]
      XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 6))
      row.tap()
      if chat == "a" {
        let menu = app.buttons["会话菜单"]
        XCTAssertTrue(menu.wait(for: \.isHittable, toEqual: true, timeout: 5))
        menu.tap()
        app.buttons[prompts.isEmpty ? "跟随项目（并行）" : "独占执行"].tap()
      }
      let input = app.descendants(matching: .any)["composer"].firstMatch
      for prompt in prompts {
        XCTAssertTrue(input.wait(for: \.isHittable, toEqual: true, timeout: 6))
        input.tap()
        input.typeText(prompt)
        app.buttons["发送到任务队列"].tap()
        XCTAssertTrue(app.buttons["waiting"].waitForExistence(timeout: 5))
      }
      back()
    }
    queue([first, second], in: "b")
    queue([third], in: "a")
    let heading = app.staticTexts["排队任务(2)"]
    XCTAssertTrue(heading.wait(for: \.isHittable, toEqual: true, timeout: 6))
    XCTAssertEqual(manage.frame.midY, heading.frame.midY, accuracy: 2)
    XCTAssertEqual(manage.frame.midX, app.buttons["session-list-mode"].frame.midX, accuracy: 2)
    capture("manage-queue-button")
    manage.tap()
    let cells = app.cells.staticTexts
    XCTAssertTrue(cells[third].wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertEqual(cells.matching(identifier: "项目并行").count, 2)
    XCTAssertTrue(cells["独占项目"].exists)
    XCTAssertTrue(cells["First task"].firstMatch.exists && cells["Second task"].firstMatch.exists)
    XCTAssertLessThan(cells[first].frame.midY, cells[second].frame.midY)
    XCTAssertLessThan(cells[second].frame.midY, cells[third].frame.midY)
    capture("all-queued")
    let start = cells[third].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    let end = start.withOffset(
      CGVector(dx: 0, dy: cells[first].frame.midY - cells[third].frame.midY - 12))
    start.press(forDuration: 0.8, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
    XCTAssertLessThan(cells[third].frame.midY, cells[first].frame.midY)
    swipeQueueRow(app, third)
    capture("queue-actions")
    app.buttons["修改"].tap()
    let editor = app.textViews["任务内容"]
    XCTAssertTrue(editor.waitForExistence(timeout: 5))
    XCTAssertEqual(editor.value as? String, third)
    XCTAssertFalse(app.buttons["保存"].isEnabled)
    editor.typeText(" today")
    app.buttons["保存"].tap()
    XCTAssertTrue(cells[updated].waitForExistence(timeout: 5))
    back()
    XCTAssertTrue(manage.wait(for: \.isHittable, toEqual: true, timeout: 5))
    manage.tap()
    XCTAssertTrue(cells[updated].waitForExistence(timeout: 5))
    XCTAssertLessThan(cells[updated].frame.midY, cells[first].frame.midY)
    for prompt in [first, second, updated] { deleteQueueRow(app, prompt) }
    XCTAssertTrue(app.staticTexts["队列已清空"].waitForExistence(timeout: 5))
    back()
    XCTAssertTrue(app.buttons["会话"].wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertTrue(app.buttons["会话"].isSelected)
    XCTAssertFalse(manage.exists)
    queue([], in: "a")  // Restore the fixture’s inherited scheduling mode.
  }

  @MainActor
  func testTaskNavigation() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.staticTexts["UI 验证"].waitForExistence(timeout: 10))
    let projects = app.buttons["项目组筛选"]
    let sessions = app.buttons["会话"]
    let tasks = ["Second task", "First task"]
    let prior = app.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "Desktop conversation")
    ).firstMatch
    prior.tap()
    XCTAssertTrue(app.staticTexts["Earlier answer"].waitForExistence(timeout: 8))
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(sessions.wait(for: \.isHittable, toEqual: true, timeout: 6))
    sessions.tap()
    let heading = app.staticTexts["当前任务(2)"]
    XCTAssertTrue(heading.wait(for: \.isHittable, toEqual: true, timeout: 6))
    let mode = app.buttons["session-list-mode"]
    if mode.label == "隐藏项目名称" { mode.tap() }
    func row(_ title: String) -> XCUIElement {
      app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
    }
    for title in tasks { XCTAssertTrue(row(title).isHittable) }
    let completed = app.buttons["completed-mac-desktop-test"]
    XCTAssertEqual(completed.value as? String, "已读")
    completed.tap()
    XCTAssertTrue(app.staticTexts["Earlier answer"].waitForExistence(timeout: 5))
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(heading.wait(for: \.isHittable, toEqual: true, timeout: 5))
    capture("current-tasks")
    for (index, title) in tasks.enumerated() {
      row(title).tap()
      XCTAssertTrue(app.navigationBars.staticTexts[title].waitForExistence(timeout: 5))
      XCTAssertTrue(app.staticTexts["Running " + title].waitForExistence(timeout: 5))
      if index == 0 {
        let input = app.descendants(matching: .any)["composer"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        input.typeText("After desktop")
        app.buttons["发送到任务队列"].tap()
        let queue = app.buttons["waiting"]
        XCTAssertTrue(queue.waitForExistence(timeout: 5))
        input.tap()
        input.typeText("Another message")
        app.buttons["发送到任务队列"].tap()
        app.navigationBars.buttons.firstMatch.tap()
        let queued = app.buttons["queued-mac-busy-b"]
        XCTAssertTrue(queued.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(app.staticTexts["排队任务(1)"].isHittable)
        XCTAssertEqual(queued.value as? String, "2 条排队消息")
        XCTAssertEqual(
          app.descendants(matching: .any)["overview-排队中"].firstMatch.value as? String, "2")
        XCTAssertEqual(app.buttons.matching(identifier: "queued-mac-busy-b").count, 1)
        XCTAssertEqual(queued.label, title)
        let active = app.buttons["active-mac-busy-b"]
        XCTAssertTrue(active.isHittable)
        capture("session-queue")
        XCTAssertEqual(mode.label, "显示项目名称")
        XCTAssertGreaterThan(mode.frame.midX, app.frame.midX)
        XCTAssertEqual(mode.frame.midY, heading.frame.midY, accuracy: 2)
        let rows = [active, queued, completed]
        let frames = rows.map(\.frame)
        mode.tap()
        XCTAssertEqual(mode.label, "隐藏项目名称")
        for (item, frame) in zip(rows, frames) {
          XCTAssertTrue(item.label.contains("Desktop example"))
          XCTAssertEqual(item.frame, frame)
          let menu = app.buttons["menu-" + item.identifier]
          XCTAssertTrue(menu.isHittable)
          XCTAssertGreaterThanOrEqual(menu.frame.minX, frame.maxX)
          XCTAssertGreaterThanOrEqual(menu.frame.width, 44)
        }
        capture("session-projects")
        let total = app.descendants(matching: .any)["overview-会话"].firstMatch
        let before = total.value as? String
        app.buttons["menu-queued-mac-busy-b"].tap()
        app.buttons["新建会话"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Desktop example"].firstMatch.waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(queued.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(total.value as? String, before)
        XCTAssertTrue(queued.label.contains("Desktop example"))
        mode.tap()
        XCTAssertEqual(queued.label, title)
        queued.tap()
        XCTAssertTrue(app.navigationBars.staticTexts[title].waitForExistence(timeout: 5))
        XCTAssertTrue(queue.wait(for: \.isHittable, toEqual: true, timeout: 5))
        input.tap()
        input.typeText("Last task")
        app.buttons["发送到任务队列"].tap()
        queue.tap()
        let queueTitle = app.navigationBars.staticTexts["任务队列"]
        let first = app.cells.staticTexts["After desktop"]
        let second = app.cells.staticTexts["Another message"]
        let last = app.cells.staticTexts["Last task"]
        XCTAssertTrue(queueTitle.waitForExistence(timeout: 5))
        XCTAssertTrue(last.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertLessThanOrEqual(first.frame.minY - queueTitle.frame.maxY, 40)
        XCTAssertLessThanOrEqual(second.frame.midY - first.frame.midY, 50)
        for label in ["1", "2", "3"] { XCTAssertFalse(app.cells.staticTexts[label].exists) }
        for label in ["排序", "删除", "上移", "引导", "修改"] {
          XCTAssertFalse(app.cells.buttons[label].exists)
        }
        capture("compact-queue")
        let start = last.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = start.withOffset(CGVector(dx: 0, dy: first.frame.midY - last.frame.midY - 6))
        start.press(
          forDuration: 0.8, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertLessThan(last.frame.midY, first.frame.midY)
        dismissQueue(app)
        XCTAssertTrue(queue.label.contains("Last task"))
        queue.tap()
        XCTAssertTrue(last.waitForExistence(timeout: 5))
        XCTAssertLessThan(last.frame.midY, first.frame.midY)
        XCTAssertLessThan(first.frame.midY, second.frame.midY)
        swipeQueueRow(app, "Last task")
        XCTAssertFalse(app.collectionViews.buttons["引导"].exists)
        app.buttons["排序"].tap()
        app.buttons["移至队尾"].tap()
        XCTAssertLessThan(second.frame.midY, last.frame.midY)
        dismissQueue(app)
        XCTAssertTrue(queue.label.contains("After desktop"))
        queue.tap()
        XCTAssertTrue(last.waitForExistence(timeout: 5))
        XCTAssertLessThan(second.frame.midY, last.frame.midY)
        for prompt in ["Another message", "After desktop", "Last task"] {
          deleteQueueRow(app, prompt)
        }
        XCTAssertTrue(app.staticTexts["队列已清空"].waitForExistence(timeout: 5))
        dismissQueue(app)
        XCTAssertTrue(queue.waitForNonExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
      } else {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.5))
        start.press(
          forDuration: 0.05,
          thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
      }
      XCTAssertTrue(heading.wait(for: \.isHittable, toEqual: true, timeout: 5))
      XCTAssertTrue(sessions.isSelected)
      XCTAssertFalse(app.buttons["queued-mac-busy-b"].exists)
      XCTAssertFalse(app.staticTexts["排队任务(1)"].exists)
      XCTAssertFalse(app.staticTexts["暂无排队消息"].exists)
      XCTAssertFalse(app.buttons["会话菜单"].exists)
    }
    app.buttons["项目"].tap()
    XCTAssertTrue(projects.wait(for: \.isHittable, toEqual: true, timeout: 6))
    row(tasks[0]).tap()
    XCTAssertTrue(app.navigationBars.staticTexts[tasks[0]].waitForExistence(timeout: 5))
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(projects.wait(for: \.isHittable, toEqual: true, timeout: 6))
    XCTAssertTrue(app.buttons["项目"].isSelected)
  }

  @MainActor
  private func selectShareExtension(_ app: XCUIApplication) {
    let action = app.cells.matching(NSPredicate(format: "label == '二狗子'")).firstMatch
    XCTAssertTrue(action.wait(for: \.isHittable, toEqual: true, timeout: 30))
    // The sheet reports hittable cells while its remote preview is still resizing.
    Thread.sleep(forTimeInterval: 1)
    action.tap()
  }

  @MainActor
  private func checkShareTitle(_ app: XCUIApplication) {
    let bar = app.navigationBars.containing(.image, identifier: "二狗子").firstMatch
    XCTAssertTrue(bar.waitForExistence(timeout: 5))
    XCTAssertFalse(bar.staticTexts.firstMatch.exists)
  }

  @MainActor
  private func openShareEntry(_ app: XCUIApplication) -> XCUIElement {
    selectShareExtension(app)
    // The simulator may spend tens of seconds launching the separate extension process.
    let create = app.buttons["创建会话"].firstMatch
    XCTAssertTrue(create.wait(for: \.isHittable, toEqual: true, timeout: 60))
    XCTAssertFalse(app.descendants(matching: .any)["share-composer"].firstMatch.exists)
    XCTAssertFalse(app.buttons["share-send"].exists)
    XCTAssertFalse(app.buttons["分享选项"].exists)
    checkShareTitle(app)
    return create
  }

  @MainActor
  func testShareLink() throws {
    #if !targetEnvironment(simulator)
      throw XCTSkip("仅在模拟器使用分享样例")
    #endif
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["--share-fixtures"]
    app.launch()
    let share = app.buttons["链接样例"].firstMatch
    XCTAssertTrue(share.waitForExistence(timeout: 12))
    // Select the synthetic desktop project as the most recent destination.
    app.buttons["new-chat-mac-p"].tap()
    XCTAssertTrue(app.staticTexts["Desktop example"].firstMatch.waitForExistence(timeout: 6))
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(share.wait(for: \.isHittable, toEqual: true, timeout: 12))
    let editor = app.descendants(matching: .any)["share-composer"].firstMatch
    func openLink(_ button: XCUIElement) {
      button.tap()
      let create = openShareEntry(app)
      XCTAssertFalse(editor.exists)
      XCTAssertEqual(create.value as? String, "Studio")
      create.swipeLeft()
      XCTAssertTrue(editor.waitForExistence(timeout: 8))
      XCTAssertTrue(app.navigationBars.staticTexts["新会话"].firstMatch.exists)
      XCTAssertFalse(app.buttons["关闭"].firstMatch.exists)
      XCTAssertTrue(app.staticTexts["Desktop example"].firstMatch.exists)
    }
    openLink(share)
    let url = "https://example.invalid/a%20b?q=1&v=2#top"
    XCTAssertFalse(app.buttons["创建会话"].exists)
    XCTAssertFalse(app.buttons["remove-attachment"].exists)
    XCTAssertEqual(editor.value as? String, url + " ")
    let send = app.buttons["share-send"].firstMatch
    XCTAssertTrue(send.isEnabled)
    capture("share-link")
    editor.typeText("Review")
    let prompt = url + " Review"
    XCTAssertEqual(editor.value as? String, prompt)
    capture("share-link-edited")
    send.tap()
    XCTAssertTrue(editor.waitForNonExistence(timeout: 12))
    XCTAssertTrue(app.staticTexts[prompt].firstMatch.waitForExistence(timeout: 8))
    XCTAssertTrue(app.staticTexts["Fixture complete"].firstMatch.waitForExistence(timeout: 12))
    app.buttons["会话菜单"].tap()
    let archive = app.buttons["归档会话"].firstMatch
    XCTAssertTrue(archive.wait(for: \.isEnabled, toEqual: true, timeout: 6))
    archive.tap()
    app.alerts.firstMatch.buttons["归档"].tap()
    XCTAssertTrue(share.wait(for: \.isHittable, toEqual: true, timeout: 8))
    openLink(app.buttons["文字链接"].firstMatch)
    XCTAssertEqual(editor.value as? String, "https://example.invalid/from-text ")
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(editor.waitForNonExistence(timeout: 8))
  }

  @MainActor
  func testMarkdownBatch() throws {
    #if !targetEnvironment(simulator)
      throw XCTSkip("仅在模拟器使用分享样例")
    #endif
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["--share-fixtures"]
    app.launch()
    let share = app.buttons["文档样例"].firstMatch
    XCTAssertTrue(share.wait(for: \.isHittable, toEqual: true, timeout: 12))
    share.tap()
    let create = openShareEntry(app)
    XCTAssertFalse(app.buttons["预览 说明.txt"].exists)
    let preview = app.buttons["预览 排期.markdown"].firstMatch
    XCTAssertTrue(preview.wait(for: \.isHittable, toEqual: true, timeout: 5))
    preview.tap()
    XCTAssertTrue(app.staticTexts["下周排期"].firstMatch.waitForExistence(timeout: 8))
    XCTAssertTrue(app.staticTexts["周一评审"].firstMatch.isHittable)
    app.buttons["draft-preview-done"].firstMatch.tap()
    XCTAssertTrue(create.wait(for: \.isHittable, toEqual: true, timeout: 5))
    create.swipeLeft()
    let remove = app.buttons.matching(identifier: "remove-attachment")
    XCTAssertTrue(remove.firstMatch.waitForExistence(timeout: 8))
    XCTAssertEqual(remove.count, 2)
    XCTAssertTrue(remove.element(boundBy: 0).label.contains("说明.txt"))
    XCTAssertTrue(remove.element(boundBy: 1).label.contains("排期.markdown"))
    app.navigationBars.buttons.firstMatch.tap()
  }

  @MainActor
  func testShareBatches() throws {
    #if !targetEnvironment(simulator)
      throw XCTSkip("仅在模拟器使用分享样例")
    #endif
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["--share-fixtures"]
    for label in ["多图样例", "混合样例"] {
      app.launch()
      let share = app.buttons[label].firstMatch
      XCTAssertTrue(share.wait(for: \.isHittable, toEqual: true, timeout: 12))
      share.tap()
      let create = openShareEntry(app)
      let grid = app.descendants(matching: .any).matching(identifier: "share-grid-item")
      XCTAssertEqual(grid.count, 2)
      let mixed = label == "混合样例"
      capture(mixed ? "share-mixed" : "share-grid")
      let image = app.images["preview-image"].firstMatch
      if !mixed {
        grid.firstMatch.tap()
        XCTAssertTrue(image.waitForExistence(timeout: 8))
        image.tap()
        XCTAssertTrue(image.waitForNonExistence(timeout: 5))
      }
      create.swipeLeft()
      let remove = app.buttons.matching(identifier: "remove-attachment")
      XCTAssertTrue(remove.firstMatch.waitForExistence(timeout: 5))
      XCTAssertEqual(remove.count, 2)
      XCTAssertEqual(
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH '预览 '")).count, mixed ? 1 : 2)
      if mixed { XCTAssertTrue(remove.element(boundBy: 1).label.contains("说明.txt")) }
      capture(mixed ? "share-mixed-draft" : "share-grid-draft")
      if !mixed {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH '预览 '")).firstMatch.tap()
        XCTAssertTrue(image.waitForExistence(timeout: 8))
        photoMenu(app)
        XCTAssertFalse(app.buttons["从 Mac 重新下载"].exists)
        app.buttons["关闭预览"].firstMatch.tap()
        XCTAssertTrue(image.waitForNonExistence(timeout: 5))
        XCTAssertEqual(remove.count, 2)
      }
      app.navigationBars.buttons.firstMatch.tap()
      XCTAssertTrue(create.waitForNonExistence(timeout: 8))
      app.terminate()
    }
  }

  @MainActor
  func testAttachmentFlow() throws {
    #if !targetEnvironment(simulator)
      throw XCTSkip("仅在模拟器使用分享样例")
    #endif
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["--share-fixtures"]
    app.launch()
    let share = app.buttons["换行样例"].firstMatch
    XCTAssertTrue(share.wait(for: \.isHittable, toEqual: true, timeout: 12))
    share.tap()
    openShareEntry(app).tap()
    let photos = app.buttons.matching(NSPredicate(format: "value == '缩略图已加载'"))
    XCTAssertTrue(photos.element(boundBy: 1).waitForExistence(timeout: 18))
    let note = app.buttons.matching(NSPredicate(format: "label CONTAINS '说明.txt'")).firstMatch
    let plan = app.buttons.matching(NSPredicate(format: "label CONTAINS '排期.markdown'")).firstMatch
    XCTAssertTrue(note.isHittable && plan.isHittable)
    let frames = photos.allElementsBoundByIndex.map(\.frame) + [note.frame, plan.frame]
    XCTAssertEqual(frames.count, 4)
    XCTAssertEqual(frames[0].midY, frames[1].midY, accuracy: 1)
    for (current, next) in zip(frames, frames.dropFirst()) {
      if abs(current.midY - next.midY) < 1 {
        XCTAssertLessThan(current.maxX, next.minX)
      } else {
        XCTAssertLessThan(current.maxY, next.minY)
        XCTAssertEqual(next.minX, frames[0].minX, accuracy: 1)
      }
    }
    if frames.reduce(0, { $0 + $1.width }) > app.frame.width {
      XCTAssertLessThan(frames[0].maxY, plan.frame.minY)
    }
    let prompt = app.scrollViews.staticTexts["请查看附件。"].firstMatch
    XCTAssertLessThan(try XCTUnwrap(frames.map(\.maxY).max()), prompt.frame.minY)
    capture("sent-attachment-flow")
    note.tap()
    XCTAssertTrue(app.staticTexts["Local test"].waitForExistence(timeout: 8))
    app.buttons["完成"].firstMatch.tap()
    XCTAssertTrue(app.staticTexts["Fixture complete"].firstMatch.waitForExistence(timeout: 40))
    archiveExample(app)
  }

  @MainActor
  func testShareDefaultTap() throws {
    #if !targetEnvironment(simulator)
      throw XCTSkip("仅在模拟器使用分享样例")
    #endif
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["--share-fixtures"]
    app.launch()
    let mixed = app.buttons["混合样例"].firstMatch
    XCTAssertTrue(mixed.wait(for: \.isHittable, toEqual: true, timeout: 12))
    mixed.tap()
    _ = openShareEntry(app)
    let choices = app.buttons.matching(NSPredicate(format: "label == '创建会话'"))
    let target = try XCTUnwrap(
      choices.allElementsBoundByIndex.first { $0.value as? String == "Notebook" })
    target.tap()
    // No tap on Send. The app owns the upload, even for a files-only share.
    let prompt = app.staticTexts["请查看附件。"].firstMatch
    XCTAssertTrue(prompt.waitForExistence(timeout: 18))
    XCTAssertFalse(app.buttons["关闭"].exists)
    XCTAssertTrue(app.buttons["会话菜单"].waitForExistence(timeout: 16))
    XCTAssertTrue(
      app.staticTexts["Default received both files"].firstMatch.waitForExistence(timeout: 16))
    XCTAssertEqual(app.scrollViews.staticTexts.matching(identifier: "请查看附件。").count, 1)
    archiveExample(app)
    app.buttons["连接设置"].tap()
    app.buttons["连接 Studio"].tap()
    XCTAssertTrue(mixed.wait(for: \.isHittable, toEqual: true, timeout: 8))
  }

  @MainActor
  func testShareExtension() throws {
    #if !targetEnvironment(simulator)
      throw XCTSkip("仅使用隔离的模拟器分享内容")
    #endif
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launch()
    XCTAssertTrue(app.staticTexts["UI 验证"].waitForExistence(timeout: 10))
    app.buttons["会话"].tap()
    let count = app.descendants(matching: .any)["overview-会话"].firstMatch
    XCTAssertTrue(count.wait(for: \.isHittable, toEqual: true, timeout: 6))
    let initial = try XCTUnwrap(Int(count.value as? String ?? ""))
    app.buttons["项目"].tap()

    // Exercise the actual iOS share sheet and embedded extension, using only
    // files served by the isolated host and its synthetic desktop project.
    let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Desktop conversation"))
      .firstMatch
    let editor = app.descendants(matching: .any)["share-composer"].firstMatch
    let send = app.buttons["share-send"].firstMatch
    func openShare(_ label: String) {
      let link = app.buttons[label].firstMatch
      XCTAssertTrue(link.wait(for: \.isHittable, toEqual: true, timeout: 8))
      link.tap()
      let share = app.buttons["分享或用其他应用打开"].firstMatch
      XCTAssertTrue(share.wait(for: \.isHittable, toEqual: true, timeout: 6))
      share.tap()
      let create = openShareEntry(app)
      XCTAssertFalse(editor.exists)
      XCTAssertEqual(create.value as? String, "Studio")
      if label == "下载高清成品" {
        XCTAssertTrue(app.descendants(matching: .any)["share-single"].firstMatch.exists)
        capture("share-single")
      } else {
        XCTAssertTrue(app.descendants(matching: .any)["share-documents"].firstMatch.exists)
        capture(label == "视频" ? "share-video-preview" : "share-file-preview")
      }
      create.swipeLeft()
      XCTAssertTrue(editor.waitForExistence(timeout: 12))
      XCTAssertTrue(app.navigationBars.staticTexts["新会话"].firstMatch.exists)
      XCTAssertFalse(app.buttons["关闭"].firstMatch.exists)
      XCTAssertTrue(app.staticTexts["Desktop example"].firstMatch.exists)
      XCTAssertTrue(app.buttons["remove-attachment"].firstMatch.waitForExistence(timeout: 6))
      XCTAssertTrue(app.buttons["添加附件"].firstMatch.exists)
      XCTAssertTrue(send.isEnabled)
      XCTAssertFalse(app.alerts.firstMatch.exists)
      XCTAssertFalse(app.staticTexts["点「发送」后才会上传附件并创建会话。"].exists)
      XCTAssertLessThan(abs(send.frame.midY - editor.frame.midY), 25)
    }
    func closePreview() {
      XCTAssertTrue(editor.waitForNonExistence(timeout: 12))
      XCTAssertTrue(app.buttons["会话菜单"].wait(for: \.isHittable, toEqual: true, timeout: 8))
    }
    func checkCount(_ expected: Int) {
      app.navigationBars.buttons.firstMatch.tap()
      XCTAssertTrue(app.buttons["项目组筛选"].wait(for: \.isHittable, toEqual: true, timeout: 5))
      app.buttons["会话"].tap()
      XCTAssertTrue(count.wait(for: \.isHittable, toEqual: true, timeout: 6))
      XCTAssertEqual(count.value as? String, String(expected))
      app.buttons["项目"].tap()
      XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 6))
    }
    XCTAssertTrue(row.waitForExistence(timeout: 8))
    row.tap()
    openShare("下载高清成品")
    XCTAssertTrue(
      app.buttons.matching(NSPredicate(format: "label BEGINSWITH '预览 '")).firstMatch.exists)
    capture("share-photo")
    app.buttons["remove-attachment"].firstMatch.tap()
    XCTAssertFalse(send.isEnabled)
    app.buttons["恢复分享的附件"].firstMatch.tap()
    XCTAssertTrue(send.isEnabled)
    app.navigationBars.buttons.firstMatch.tap()
    closePreview()
    openShare("视频")
    XCTAssertTrue(app.descendants(matching: .any)["短片.mp4"].firstMatch.exists)
    capture("share-video")
    app.navigationBars.buttons.firstMatch.tap()
    closePreview()
    checkCount(initial)
    // The first two shares needed no settings. Pin a project and verify
    // that the selection also works after restarting the app.
    app.buttons["设置"].tap()
    let project = app.buttons["默认项目"]
    XCTAssertTrue(project.wait(for: \.isHittable, toEqual: true, timeout: 6))
    XCTAssertEqual(project.value as? String, "自动选择最近项目")
    project.tap()
    let automatic = app.buttons["share-automatic"].firstMatch
    XCTAssertTrue(automatic.wait(for: \.isSelected, toEqual: true, timeout: 6))
    let destination = app.buttons["share-project-mac-p"].firstMatch
    XCTAssertTrue(destination.waitForExistence(timeout: 6))
    destination.tap()
    XCTAssertTrue(destination.waitForNonExistence(timeout: 5))
    XCTAssertEqual(project.value as? String, "Desktop example")
    capture("share-settings")
    app.terminate()
    app.launch()
    XCTAssertTrue(app.staticTexts["UI 验证"].waitForExistence(timeout: 10))

    XCTAssertTrue(row.waitForExistence(timeout: 8))
    row.tap()
    openShare("查看编辑提示词")
    // Type immediately. Tapping the editor here would hide a focus regression.
    editor.typeText("Shared file")
    capture("share-draft")
    send.tap()
    XCTAssertTrue(editor.waitForNonExistence(timeout: 12))
    XCTAssertTrue(app.staticTexts["Shared file"].firstMatch.waitForExistence(timeout: 8))
    XCTAssertTrue(app.staticTexts["Fixture complete"].firstMatch.waitForExistence(timeout: 12))

    // Restore the three-row desktop fixture so subsequent navigation tests
    // see all of their tasks without expanding the project.
    app.buttons["会话菜单"].tap()
    let archive = app.buttons["归档会话"].firstMatch
    XCTAssertTrue(archive.wait(for: \.isEnabled, toEqual: true, timeout: 6))
    archive.tap()
    app.alerts.firstMatch.buttons["归档"].tap()
    XCTAssertTrue(app.buttons["会话菜单"].firstMatch.waitForExistence(timeout: 6))
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(app.buttons["项目组筛选"].wait(for: \.isHittable, toEqual: true, timeout: 8))
    app.buttons["会话"].tap()
    XCTAssertTrue(count.wait(for: \.isHittable, toEqual: true, timeout: 6))
    XCTAssertEqual(count.value as? String, String(initial))
  }
}
