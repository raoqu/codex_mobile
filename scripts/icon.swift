// Regenerate the shared in-app image from the full-size iOS app icon.
import Foundation
import ImageIO
import UniformTypeIdentifiers

let sources = URL(fileURLWithPath: "ios/Sources", isDirectory: true)
let icon = sources.appending(path: "Assets.xcassets/AppIcon.appiconset/Icon.png")
let mark = sources.appending(path: "Shared.xcassets/Dog.imageset/Dog.png")
let options: [CFString: Any] = [
  kCGImageSourceCreateThumbnailFromImageAlways: true,
  kCGImageSourceThumbnailMaxPixelSize: 256,
]
guard let source = CGImageSourceCreateWithURL(icon as CFURL, nil),
  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
  let data = CFDataCreateMutable(nil, 0),
  let destination = CGImageDestinationCreateWithData(
    data, UTType.png.identifier as CFString, 1, nil)
else { fatalError("无法读取应用图标或创建缩略图") }
CGImageDestinationAddImage(destination, image, nil)
guard CGImageDestinationFinalize(destination) else { fatalError("无法生成应用内图标") }
try (data as Data).write(to: mark, options: .atomic)
