func checkPhotoLayout() {
  let screen = CGSize(width: 440, height: 956)
  func layout(_ width: Int, _ height: Int) -> PhotoLayout {
    PhotoLayout(pixels: CGSize(width: width, height: height), screen: screen, displayScale: 3)
  }
  let icon = layout(256, 256)
  precondition(icon.initial == 1 / 3 && icon.alternate * 256 == screen.height)
  let wide = layout(1920, 960)
  precondition(wide.initial * 1920 == screen.width)
  let right = wide.zoomRect(at: CGPoint(x: 1900, y: 400), zoom: wide.initial)
  precondition(right.maxX == 1920 && right.height == 960)
  let back = wide.zoomRect(at: .zero, zoom: wide.alternate)
  precondition(back.origin == .zero && back.width == 1920)
  let tall = layout(960, 3840)
  precondition(tall.initial * 960 == screen.width && tall.minimum * 3840 == screen.height)
  let bottom = tall.zoomRect(at: CGPoint(x: 480, y: 3800), zoom: tall.alternate)
  precondition(bottom.maxY == 3840 && bottom.width == 960)
  precondition(layout(1320, 2868).alternate == 2 / 3)
  let narrow = layout(600, 4000)
  precondition(abs(narrow.initial * 600 - screen.width) < 0.001)
  precondition(!wide.shouldDismiss(distance: 50, velocity: 80))
  precondition(wide.shouldDismiss(distance: 50, velocity: 1200))
  precondition(wide.shouldDismiss(distance: 180, velocity: 0))
  precondition(!wide.shouldDismiss(distance: 180, velocity: -500))
  precondition(!wide.overflows(at: wide.initial))
  precondition(wide.overflows(at: wide.alternate))
  precondition(wide.overflows(at: wide.alternate * 1.5))
  precondition(tall.overflows(at: tall.initial) && !tall.overflows(at: tall.alternate))
  let fastDown = CGPoint(x: 70, y: 1300)
  for offset in [CGFloat(200), 0, -2] {
    let pull = PhotoTopPull(offsetY: offset)
    precondition(!pull.shouldDismiss(fingerVelocity: fastDown))
  }
  let short = PhotoTopPull(offsetY: -12)
  let far = PhotoTopPull(offsetY: -600)
  precondition(short.visibleGap > 0 && short.visibleGap < far.visibleGap && far.visibleGap < 24)
  precondition(PhotoTopPull(offsetY: 0).visibleGap == 0)
  precondition(short.shouldDismiss(fingerVelocity: fastDown))
  for velocity in [
    CGPoint.zero, CGPoint(x: 0, y: 400), CGPoint(x: 0, y: -1400),
    CGPoint(x: 1700, y: 1100),
  ] {
    precondition(!far.shouldDismiss(fingerVelocity: velocity))
  }
}
checkPhotoLayout()
print("图片原始像素、适宽、适高、双击边界和下滑判定检查通过")
