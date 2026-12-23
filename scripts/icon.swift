// Rebuild the application's vector terminal mark at App Store resolution.
import AppKit

let side = 1024
let rep = NSBitmapImageRep(
  bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 3,
  hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let bounds = CGRect(x: 0, y: 0, width: side, height: side)
NSGradient(
  starting: NSColor(srgbRed: 0.48, green: 0.48, blue: 1, alpha: 1),
  ending: NSColor(srgbRed: 0.18, green: 0.15, blue: 0.66, alpha: 1))!.draw(in: bounds, angle: -55)
let path = NSBezierPath()
path.move(to: .init(x: 270, y: 716))
path.line(to: .init(x: 482, y: 512))
path.line(to: .init(x: 270, y: 308))
path.lineWidth = 94
path.lineCapStyle = .round
path.lineJoinStyle = .round
NSColor.white.setStroke()
path.stroke()
NSColor(srgbRed: 0.65, green: 1, blue: 0.92, alpha: 1).setFill()
NSBezierPath(roundedRect: .init(x: 521, y: 263, width: 270, height: 90), xRadius: 45, yRadius: 45)
  .fill()
try rep.representation(using: .png, properties: [:])!.write(
  to: URL(fileURLWithPath: CommandLine.arguments[1]))
