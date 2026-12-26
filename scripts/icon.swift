// The in-app mark uses transparent artwork independent of the opaque iOS app icon.
import Foundation
import ImageIO
import UniformTypeIdentifiers

guard CommandLine.arguments.count == 2 else {
  print("用法：xcrun swift scripts/icon.swift 透明狗头.png")
  exit(1)
}
let icon = URL(fileURLWithPath: CommandLine.arguments[1])
let mark = URL(fileURLWithPath: "ios/Sources/Shared.xcassets/Dog.imageset/Dog.png")
let options: [CFString: Any] = [
  kCGImageSourceCreateThumbnailFromImageAlways: true,
  kCGImageSourceThumbnailMaxPixelSize: 256,
]
guard let source = CGImageSourceCreateWithURL(icon as CFURL, nil),
  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
  image.width == 256, image.height == 256,
  [.first, .last, .premultipliedFirst, .premultipliedLast].contains(image.alphaInfo),
  let data = CFDataCreateMutable(nil, 0),
  let destination = CGImageDestinationCreateWithData(
    data, UTType.png.identifier as CFString, 1, nil)
else {
  print("请提供至少 256 × 256 像素、带透明通道的正方形狗头图。")
  exit(1)
}
CGImageDestinationAddImage(destination, image, nil)
guard CGImageDestinationFinalize(destination) else { fatalError("无法生成应用内图标") }
try (data as Data).write(to: mark, options: .atomic)
