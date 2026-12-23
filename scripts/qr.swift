import AppKit
import CoreImage.CIFilterBuiltins

let input = URL(fileURLWithPath: CommandLine.arguments[1])
let code = CIFilter.qrCodeGenerator()
code.message = try Data(contentsOf: input)
code.correctionLevel = "M"
let base = code.outputImage!
let margin = base.extent.insetBy(dx: -5, dy: -5)
let qr = base.composited(over: CIImage(color: .white).cropped(to: margin)).transformed(
  by: .init(scaleX: 10, y: 10))
let color = CGColorSpaceCreateDeviceRGB()
try CIContext().writePNGRepresentation(
  of: qr, to: input.deletingPathExtension().appendingPathExtension("png"), format: .RGBA8,
  colorSpace: color)
