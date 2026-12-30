import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct DraftFile: Identifiable {
  static let maximumCount = 8
  static let maximumSize = 20 * 1024 * 1024
  static let maximumTotal = 32 * 1024 * 1024
  let id = UUID()
  let name: String
  let data: Data
  let thumbnail: UIImage?
  var markdown: String?
  var originalName: String?
  var displayName: String { originalName ?? name }
  var info: Attachment { Attachment(name: name, image: isModelImage, size: data.count) }
  // Preview-only formats (including GIF) still travel as ordinary documents.
  var isModelImage: Bool = false
  var suffix: String { (displayName as NSString).pathExtension.uppercased() }
  var icon: String { thumbnail == nil ? ChatFile.symbol(for: displayName) : "photo" }
  var tint: Color {
    if thumbnail != nil { return .pink }
    switch icon {
    case "doc.zipper": return .orange
    case "doc.richtext": return .red
    case "tablecells": return .green
    case "film", "waveform": return .purple
    default: return .iris
    }
  }

  static func thumbnail(_ source: CGImageSource, limit: Int) throws -> UIImage {
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: limit,
      kCGImageSourceShouldCacheImmediately: true,
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    else { throw Failure("无法读取图片，请重新选择") }
    return UIImage(cgImage: image)
  }

  // Downsample camera images before encoding. Do not upload the photo's location metadata.
  static func photo(_ source: CGImageSource, limit: Int = 4096, named: String? = nil) throws
    -> DraftFile
  {
    let image = try thumbnail(source, limit: limit)
    guard let data = image.jpegData(compressionQuality: 0.9), data.count <= maximumSize else {
      throw Failure("图片过大，请选择较小的照片")
    }
    return DraftFile(
      name: "照片-\(UUID().uuidString.prefix(8)).jpg", data: data,
      thumbnail: try thumbnail(source, limit: 384), originalName: named, isModelImage: true)
  }

  static func document(_ url: URL, named: String? = nil, progress: Progress? = nil) throws
    -> DraftFile
  {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    var error: NSError?
    var result: Result<DraftFile, Error>?
    NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { local in
      result = Result {
        let name = named ?? url.lastPathComponent
        let values = try local.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else { throw Failure("请选择普通文件") }
        guard (values.fileSize ?? 0) <= maximumSize else {
          throw Failure("「\(name)」超过单个文件 20 MB 的限制")
        }
        let handle = try FileHandle(forReadingFrom: local)
        defer { try? handle.close() }
        var data = Data()
        if let size = values.fileSize {
          data.reserveCapacity(size)
          progress?.totalUnitCount = Int64(size)
        }
        while let chunk = try handle.read(upToCount: 256 * 1024), !chunk.isEmpty {
          try Task.checkCancellation()
          data.append(chunk)
          guard data.count <= maximumSize else { throw Failure("单个文件最多 20 MB") }
          progress?.completedUnitCount = Int64(data.count)
        }
        if let size = values.fileSize, data.count != size { throw Failure("文件读取不完整，请重新选择") }
        return try document(data, named: name)
      }
    }
    if let error { throw error }
    guard let result else { throw Failure("无法读取所选文件") }
    return try result.get()
  }

  static func document(_ data: Data, named name: String) throws -> DraftFile {
    guard data.count <= maximumSize else { throw Failure("单个文件最多 20 MB") }
    var preview: UIImage?
    var modelImage = false
    if let source = CGImageSourceCreateWithData(data as CFData, nil),
      let identifier = CGImageSourceGetType(source) as String?,
      let type = UTType(identifier), type.conforms(to: .image)
    {
      modelImage = type == .png || type == .jpeg
      preview = try? thumbnail(source, limit: 384)
      if modelImage, preview == nil { throw Failure("无法读取图片，请重新选择") }
    }
    let markdown =
      preview == nil && data.count <= MarkdownDocument.previewLimit
        && MarkdownDocument.supports(name)
      ? String(data: data, encoding: .utf8) : nil
    return DraftFile(
      name: name, data: data, thumbnail: preview, markdown: markdown, isModelImage: modelImage)
  }

  // Materialize each item before its provider releases the URL. Publish only
  // complete batches, in the original order, to a single local draft.
  static func batch<Item>(_ items: [Item], load: (Item) async throws -> DraftFile) async throws
    -> [DraftFile]
  {
    guard !items.isEmpty else { throw Failure("没有收到文件，请重新分享。") }
    guard items.count <= maximumCount else { throw Failure("每次最多分享 8 个附件。") }
    var files = [DraftFile]()
    var total = 0
    for item in items {
      try Task.checkCancellation()
      let file = try await load(item)
      total += file.data.count
      guard total <= maximumTotal else { throw Failure("已选附件合计超过 32 MB，请减少附件。") }
      files.append(file)
    }
    try Task.checkCancellation()
    return files
  }

  static func sharedName(_ input: String, type: UTType, fallback: String = "") -> String {
    let decoded = input.removingPercentEncoding ?? input
    var name = (decoded as NSString).lastPathComponent
    if name.isEmpty || name == "." || name == ".." { name = "附件" }
    if (name as NSString).pathExtension.isEmpty {
      if !fallback.isEmpty {
        name += "." + fallback
      } else if let suffix = type.preferredFilenameExtension {
        name += "." + suffix
      }
    }
    return name
  }

  static func sharedFile(
    _ url: URL, type: UTType, suggested: String? = nil, progress: Progress? = nil
  ) throws -> DraftFile {
    guard url.isFileURL else { throw Failure("请分享本地文件。") }
    let raw = suggested.flatMap { $0.isEmpty ? nil : $0 } ?? url.lastPathComponent
    let name = sharedName(raw, type: type, fallback: url.pathExtension)
    let format =
      type == .data || type == .item
      ? UTType(filenameExtension: (name as NSString).pathExtension) ?? type : type
    if format.conforms(to: .image), format != .gif {
      let scoped = url.startAccessingSecurityScopedResource()
      defer { if scoped { url.stopAccessingSecurityScopedResource() } }
      if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
        return try photo(source, limit: 3072, named: name)
      }
    }
    return try document(url, named: name, progress: progress)
  }

  static func body(_ fields: [String: String], files: [DraftFile], boundary: String) throws -> Data
  {
    var meta: [String: Any] = fields
    meta["files"] = files.map { ["name": $0.name, "image": $0.isModelImage] as [String: Any] }
    var data = Data(capacity: files.reduce(8192) { $0 + $1.data.count })
    func part(_ name: String, _ bytes: Data) {
      data.append(
        Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
      data.append(bytes)
      data.append(Data("\r\n".utf8))
    }
    part("action", try JSONSerialization.data(withJSONObject: meta))
    for file in files { part("file", file.data) }
    data.append(Data("--\(boundary)--\r\n".utf8))
    return data
  }
}

#if !SHARE_EXTENSION
  private struct ChosenPhoto: Transferable {
    let file: DraftFile
    static var transferRepresentation: some TransferRepresentation {
      FileRepresentation(importedContentType: .image) { received in
        guard let source = CGImageSourceCreateWithURL(received.file as CFURL, nil)
        else { throw Failure("无法打开照片，请稍后重试") }
        return ChosenPhoto(
          file: try DraftFile.photo(source, named: received.file.lastPathComponent))
      }
    }
  }

  struct AttachmentPicker: View {
    @EnvironmentObject var client: Client
    @Binding var files: [DraftFile]
    @Binding var reading: FileProgress?
    private var loading: Bool { reading != nil }
    @State private var pickingPhotos = false
    @State private var pickingFiles = false
    @State private var photos: [PhotosPickerItem] = []

    var body: some View {
      Menu {
        Button {
          pickingPhotos = true
        } label: {
          Label("添加照片", systemImage: "photo.on.rectangle")
        }
        Button {
          pickingFiles = true
        } label: {
          Label("添加文件", systemImage: "folder")
        }
      } label: {
        Group {
          if loading {
            ProgressView().controlSize(.small)
          } else {
            Image(systemName: "plus").font(.title3.weight(.medium))
          }
        }.frame(width: 38, height: 38).contentShape(Circle())
      }
      .accessibilityLabel("添加附件")
      .disabled(loading || files.count >= DraftFile.maximumCount)
      .photosPicker(
        isPresented: $pickingPhotos, selection: $photos,
        maxSelectionCount: max(1, DraftFile.maximumCount - files.count),
        selectionBehavior: .ordered,
        matching: .images
      )
      .onChange(of: photos) { _, items in
        guard !items.isEmpty else { return }
        photos = []
        add(items) { item, progress in
          let selected: ChosenPhoto? = try await withCheckedThrowingContinuation { continuation in
            let source = item.loadTransferable(type: ChosenPhoto.self) {
              continuation.resume(with: $0)
            }
            progress.addChild(source, withPendingUnitCount: 1)
          }
          guard let photo = selected else {
            throw Failure("无法导入照片，请检查照片是否已下载")
          }
          return photo.file
        }
      }
      .fileImporter(
        isPresented: $pickingFiles, allowedContentTypes: [.data], allowsMultipleSelection: true
      ) { result in
        switch result {
        case .failure(let error): client.alert = error.localizedDescription
        case .success(let urls):
          add(urls) { url, progress in
            try await Task.detached { try DraftFile.document(url, progress: progress) }.value
          }
        }
      }
    }

    private func add<T>(_ items: [T], load: @escaping (T, Progress) async throws -> DraftFile) {
      guard files.count + items.count <= DraftFile.maximumCount else {
        client.alert = "每条消息最多添加 8 个附件"
        return
      }
      Task {
        defer { reading = nil }
        do {
          for (index, item) in items.enumerated() {
            let step = FileProgress("正在读取附件", .reading(index, items.count), total: 1)
            reading = step
            let file = try await load(item, step.units)
            guard files.reduce(file.data.count, { $0 + $1.data.count }) <= DraftFile.maximumTotal
            else {
              throw Failure("已选附件合计超过 32 MB，请减少附件")
            }
            files.append(file)
          }
        } catch { client.alert = error.localizedDescription }
      }
    }
  }
#endif

// Decode only the size needed on screen, keeping full-resolution bytes local.
struct DraftPhoto: View {
  let file: DraftFile
  @State private var image: UIImage?

  var body: some View {
    Group {
      if let image = image ?? file.thumbnail {
        Image(uiImage: image).resizable().scaledToFit()
      }
    }.task(id: file.id) {
      let data = file.data
      let result = await Task.detached(priority: .userInitiated) { () -> UIImage? in
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return try? DraftFile.thumbnail(source, limit: 1440)
      }.value
      if !Task.isCancelled { image = result }
    }
  }
}

struct DraftTile: View {
  let file: DraftFile
  var body: some View {
    VStack(spacing: 0) {
      GeometryReader { geometry in
        if let image = file.thumbnail {
          Image(uiImage: image).resizable().scaledToFill()
            .frame(width: geometry.size.width, height: geometry.size.height).clipped()
        } else {
          VStack(spacing: 6) {
            Image(systemName: file.icon).font(.system(size: 32, weight: .medium))
            Text(file.suffix.isEmpty ? "文件" : String(file.suffix.prefix(8)))
              .font(.caption2.bold()).lineLimit(1)
          }
          .foregroundStyle(file.tint).frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(file.tint.opacity(0.09))
        }
      }
      HStack(spacing: 4) {
        Image(systemName: file.icon).foregroundStyle(file.tint)
        Text(file.displayName).lineLimit(1).truncationMode(.middle)
      }.font(.caption).frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 7).frame(height: 28)
    }
    .background(Color.paper)
    .clipShape(.rect(cornerRadius: 12))
    .overlay { RoundedRectangle(cornerRadius: 12).stroke(.secondary.opacity(0.18)) }
  }
}

struct DraftPreviewButton<Label: View>: View {
  let file: DraftFile
  @ViewBuilder let label: () -> Label
  @State private var showing = false

  var body: some View {
    if file.thumbnail != nil {
      button.fullScreenCover(isPresented: $showing) {
        DraftImagePreview(draft: file).presentationBackground(.clear)
      }
    } else if let text = file.markdown {
      button.sheet(isPresented: $showing) {
        NavigationStack {
          MarkdownPreview(text: text).accessibilityIdentifier("markdown-draft")
            .navigationTitle(file.displayName).navigationBarTitleDisplayMode(.inline)
            .toolbar {
              Button("完成") { showing = false }.accessibilityIdentifier("draft-preview-done")
            }
        }
      }
    } else {
      label()
    }
  }

  private var button: some View {
    Button {
      showing = true
    } label: {
      label().contentShape(Rectangle())
    }
    .buttonStyle(.plain).accessibilityLabel("预览 " + file.displayName)
  }
}

struct DraftAttachments: View {
  @Binding var files: [DraftFile]
  let sending: Bool
  var body: some View {
    ScrollViewReader { scroll in
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 9) {
          ForEach(files) { file in
            ZStack(alignment: .topTrailing) {
              DraftPreviewButton(file: file) {
                DraftTile(file: file).accessibilityElement(children: .ignore)
                  .accessibilityLabel(file.displayName)
              }
              Button {
                files.removeAll { $0.id == file.id }
              } label: {
                Image(systemName: "xmark").font(.system(size: 11, weight: .bold))
                  .foregroundStyle(.white).frame(width: 23, height: 23)
                  .background(.black.opacity(0.63), in: .circle)
                  .padding(5).frame(width: 40, height: 40, alignment: .topTrailing)
                  .contentShape(Rectangle())
              }
              .buttonStyle(.plain).accessibilityLabel("移除 " + file.displayName)
              .accessibilityIdentifier("remove-attachment")
            }.frame(width: 116, height: 116).id(file.id)
          }
        }.padding(.vertical, 1)
      }.frame(height: 118)
        .onChange(of: files.count) { before, after in
          if after > before, let id = files.last?.id { scroll.scrollTo(id, anchor: .trailing) }
        }
    }
    .accessibilityLabel(sending ? "正在发送附件" : "未上传的附件")
  }
}
