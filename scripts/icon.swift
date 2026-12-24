// Render both the full-bleed App Store icon and the smaller in-app mark.
import AppKit

func rgb(_ hex: Int, alpha: CGFloat = 1) -> NSColor {
  NSColor(
    srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255,
    blue: CGFloat(hex & 255) / 255, alpha: alpha)
}
func saved(_ draw: () -> Void) {
  NSGraphicsContext.saveGraphicsState()
  draw()
  NSGraphicsContext.restoreGraphicsState()
}
func glow(_ color: Int, _ center: CGPoint, _ radius: CGFloat, _ strength: CGFloat) {
  NSGradient(starting: rgb(color, alpha: strength), ending: rgb(color, alpha: 0))!.draw(
    fromCenter: center, radius: 0, toCenter: center, radius: radius, options: [])
}
func shadow(_ color: Int, _ strength: CGFloat, _ offset: CGFloat, _ blur: CGFloat) {
  let shadow = NSShadow()
  shadow.shadowColor = rgb(color, alpha: strength)
  let scale = NSGraphicsContext.current!.cgContext.ctm.a
  shadow.shadowOffset = NSSize(width: 0, height: offset * scale)
  shadow.shadowBlurRadius = blur * scale
  shadow.set()
}

func drawMark() {
  let field = NSRect(x: 0, y: 0, width: 1024, height: 1024)
  NSGradient(colors: [rgb(0x5145ed), rgb(0x201c84), rgb(0x080e33)])!.draw(in: field, angle: -65)
  glow(0x8471ff, .init(x: 455, y: 1120), 680, 0.94)
  glow(0x1b87ff, .init(x: -108, y: 555), 750, 0.82)
  glow(0x6127ff, .init(x: 1080, y: 500), 710, 0.54)
  glow(0x2e5aff, .init(x: 516, y: 187), 680, 0.36)

  // One continuous silhouette gives the folded chevron a clean outer shadow.
  let mark = NSBezierPath()
  mark.move(to: .init(x: 333, y: 791))
  mark.line(to: .init(x: 577, y: 571))
  mark.curve(
    to: .init(x: 577, y: 453), controlPoint1: .init(x: 613, y: 539),
    controlPoint2: .init(x: 613, y: 485))
  mark.line(to: .init(x: 333, y: 233))
  mark.curve(
    to: .init(x: 223, y: 355), controlPoint1: .init(x: 253, y: 161),
    controlPoint2: .init(x: 144, y: 283))
  mark.line(to: .init(x: 397, y: 512))
  mark.line(to: .init(x: 223, y: 669))
  mark.curve(
    to: .init(x: 333, y: 791), controlPoint1: .init(x: 144, y: 741),
    controlPoint2: .init(x: 253, y: 863))
  mark.close()
  saved {
    shadow(0x080631, 0.52, -25, 42)
    rgb(0xeaf4ff).setFill()
    mark.fill()
  }
  saved {
    mark.addClip()
    NSGradient(colors: [rgb(0xffffff), rgb(0xeaf3ff), rgb(0xb9ceff)])!.draw(in: field, angle: 18)
    let fold = NSBezierPath()
    fold.move(to: .init(x: 0, y: 155))
    fold.line(to: .init(x: 397, y: 512))
    fold.curve(
      to: .init(x: 565, y: 582), controlPoint1: .init(x: 455, y: 564),
      controlPoint2: .init(x: 512, y: 618))
    fold.line(to: .init(x: 650, y: 655))
    fold.line(to: .init(x: 0, y: 1150))
    fold.close()
    saved {
      shadow(0x1a39be, 0.55, -24, 42)
      NSColor.white.setFill()
      fold.fill()
    }
    NSGradient(colors: [rgb(0x9deaff), rgb(0xf5feff), rgb(0xffffff)])!.draw(in: fold, angle: 115)
    rgb(0xffffff, alpha: 0.65).setStroke()
    mark.lineWidth = 6
    mark.stroke()
  }
  let cursor = NSBezierPath(
    roundedRect: .init(x: 515, y: 218, width: 332, height: 139), xRadius: 69.5, yRadius: 69.5)
  saved {
    shadow(0x040c2a, 0.46, -21, 35)
    rgb(0x37e3c2).setFill()
    cursor.fill()
  }
  NSGradient(colors: [rgb(0x31daca), rgb(0x73ffe0), rgb(0xcdfff1)])!.draw(in: cursor, angle: 120)
  saved {
    cursor.addClip()
    rgb(0xffffff, alpha: 0.4).setStroke()
    cursor.lineWidth = 5
    cursor.stroke()
  }
}

func render(_ path: String, side: Int) throws {
  let context = CGContext(
    data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
  NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
  let scale = CGFloat(side) / 1024
  context.scaleBy(x: scale, y: scale)
  drawMark()
  let rep = NSBitmapImageRep(cgImage: context.makeImage()!)
  try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}
let assets = "ios/Sources/Assets.xcassets"
try render(assets + "/AppIcon.appiconset/Icon.png", side: 1024)
try render(assets + "/Terminal.imageset/Terminal.png", side: 256)
