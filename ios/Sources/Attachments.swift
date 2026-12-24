import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct Attachment: Codable, Equatable {
  let name: String
  let image: Bool
  let size: Int
  var sizeLabel: String { ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file) }
}

struct DraftFile: Identifiable {
  static let maximumCount = 8
  static let maximumSize = 20 * 1024 * 1024
  static let maximumTotal = 32 * 1024 * 1024
  let id = UUID()
  let name: String
  let data: Data
  let thumbnail: UIImage?
  var fromPhotos = false
  var info: Attachment { Attachment(name: name, image: thumbnail != nil, size: data.count) }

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
  static func photo(_ source: CGImageSource) throws -> DraftFile {
    let image = try thumbnail(source, limit: 4096)
    guard let data = image.jpegData(compressionQuality: 0.9), data.count <= maximumSize else {
      throw Failure("图片过大，请选择较小的照片")
    }
    return DraftFile(
      name: "照片-\(UUID().uuidString.prefix(8)).jpg", data: data,
      thumbnail: try thumbnail(source, limit: 144), fromPhotos: true)
  }

  static func document(_ url: URL) throws -> DraftFile {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    var error: NSError?
    var result: Result<DraftFile, Error>?
    NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { local in
      result = Result {
        let name = url.lastPathComponent
        let values = try local.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else { throw Failure("请选择普通文件") }
        guard (values.fileSize ?? 0) <= maximumSize else {
          throw Failure("「\(name)」超过单个文件 20 MB 的限制")
        }
        let handle = try FileHandle(forReadingFrom: local)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maximumSize + 1) ?? Data()
        guard data.count <= maximumSize else { throw Failure("单个文件最多 20 MB") }
        if let size = values.fileSize, data.count != size { throw Failure("文件读取不完整，请重新选择") }
        var preview: UIImage?
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
          let type = CGImageSourceGetType(source) as String?,
          [UTType.png.identifier, UTType.jpeg.identifier].contains(type)
        {
          preview = try thumbnail(source, limit: 144)
        }
        return DraftFile(name: name, data: data, thumbnail: preview)
      }
    }
    if let error { throw error }
    guard let result else { throw Failure("无法读取所选文件") }
    return try result.get()
  }

  static func body(_ fields: [String: String], files: [DraftFile], boundary: String) throws -> Data
  {
    var meta: [String: Any] = fields
    meta["files"] = files.map { ["name": $0.name, "image": $0.thumbnail != nil] as [String: Any] }
    var data = Data()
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

private struct ChosenPhoto: Transferable {
  let file: DraftFile
  static var transferRepresentation: some TransferRepresentation {
    FileRepresentation(importedContentType: .image) { received in
      guard let source = CGImageSourceCreateWithURL(received.file as CFURL, nil)
      else { throw Failure("无法打开照片，请稍后重试") }
      return ChosenPhoto(file: try DraftFile.photo(source))
    }
  }
}

struct AttachmentPicker: View {
  @EnvironmentObject var client: Client
  @Binding var files: [DraftFile]
  @Binding var loading: Bool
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
      maxSelectionCount: max(1, DraftFile.maximumCount - files.count), selectionBehavior: .ordered,
      matching: .images
    )
    .onChange(of: photos) { _, items in
      guard !items.isEmpty else { return }
      photos = []
      add(items) { item in
        guard let photo = try await item.loadTransferable(type: ChosenPhoto.self) else {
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
        add(urls) { url in try await Task.detached { try DraftFile.document(url) }.value }
      }
    }
  }

  private func add<T>(_ items: [T], load: @escaping (T) async throws -> DraftFile) {
    guard files.count + items.count <= DraftFile.maximumCount else {
      client.alert = "每条消息最多添加 8 个附件"
      return
    }
    loading = true
    Task {
      defer { loading = false }
      do {
        for item in items {
          let file = try await load(item)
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

struct DraftAttachments: View {
  @Binding var files: [DraftFile]
  @State private var photo: DraftFile?
  var body: some View {
    ScrollViewReader { scroll in
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          ForEach(files) { file in
            HStack(spacing: 8) {
              if let preview = file.thumbnail {
                Button {
                  photo = file
                } label: {
                  Image(uiImage: preview).resizable().scaledToFill().frame(width: 44, height: 44)
                    .clipShape(.rect(cornerRadius: 9))
                }.accessibilityLabel("预览 " + file.name)
              } else {
                Image(systemName: "doc.fill").font(.title2).foregroundStyle(Color.iris).frame(
                  width: 32)
              }
              VStack(alignment: .leading, spacing: 3) {
                Text(file.fromPhotos ? "照片" : file.name).font(.footnote.weight(.medium)).lineLimit(
                  1
                ).truncationMode(.middle)
                Text(file.info.sizeLabel).font(.caption2).foregroundStyle(.secondary)
              }.frame(maxWidth: 139, alignment: .leading)
              Button {
                files.removeAll { $0.id == file.id }
              } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(
                  width: 36, height: 44)
              }.accessibilityLabel("移除 " + file.name).accessibilityIdentifier("remove-attachment")
            }
            .padding(.leading, 8).padding(.trailing, 2).padding(.vertical, 7)
            .background(Color.paper, in: .rect(cornerRadius: 15))
            .id(file.id)
          }
        }
      }.onChange(of: files.count) { before, after in
        if after > before, let id = files.last?.id { scroll.scrollTo(id, anchor: .trailing) }
      }
    }.sheet(item: $photo) { file in
      NavigationStack {
        if let image = UIImage(data: file.data) {
          Image(uiImage: image).resizable().scaledToFit().navigationTitle(file.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { photo = nil } }
        }
      }
    }
  }
}

struct SentAttachments: View {
  let files: [Attachment]?
  var body: some View {
    if let files, !files.isEmpty {
      VStack(alignment: .leading, spacing: 4) {
        ForEach(files.indices, id: \.self) { i in
          let file = files[i]
          HStack(spacing: 5) {
            Image(systemName: file.image ? "photo" : "doc")
            Text(file.name).lineLimit(1).truncationMode(.middle)
            Text(file.sizeLabel).foregroundStyle(.secondary).fixedSize()
          }
        }
      }.font(.caption)
    }
  }
}
