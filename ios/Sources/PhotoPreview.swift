import ImageIO
import SwiftUI

struct PhotoPreview: View {
  let file: ReceivedFile
  var online = false
  var reload: (() -> Void)?
  @Environment(\.dismiss) private var dismiss
  @State private var bitmap: PhotoBitmap?
  @State private var failed = false
  @State private var dragging = false
  @State private var menu = false
  @State private var exporting = false
  @State private var saving = false
  @State private var saved = false

  var body: some View {
    ZStack(alignment: .bottomTrailing) {
      if let bitmap {
        PhotoCanvas(
          bitmap: bitmap, url: file.url, actions: { menu = true },
          dragging: { dragging = $0 }, close: close
        ).ignoresSafeArea()
      } else {
        Color.black.ignoresSafeArea().overlay {
          if failed {
            ContentUnavailableView(
              "无法预览图片", systemImage: "photo",
              description: Text("仍可通过右下角菜单存储或分享原文件。"))
          } else {
            ProgressView()
          }
        }.onTapGesture(perform: close)
      }
      Button {
        menu = true
      } label: {
        Image(systemName: "ellipsis").font(.system(size: 19, weight: .semibold))
          .foregroundStyle(.white).frame(width: 40, height: 40)
          .background(.ultraThinMaterial, in: .circle)
          .overlay(Circle().strokeBorder(.white.opacity(0.16)))
          .frame(width: 48, height: 48).contentShape(.circle)
      }
      .buttonStyle(.plain).accessibilityLabel("图片操作")
      .padding(.trailing, 16).padding(.bottom, 12)
      .opacity(dragging ? 0 : 1)
    }
    .accessibilityAction(.escape, close)
    .preferredColorScheme(.dark).statusBarHidden()
    .persistentSystemOverlays(.hidden)
    .sheet(isPresented: $menu) {
      List {
        Section {
          SaveToPhotos(file: file, saving: $saving, saved: $saved)
          Button {
            exporting = true
          } label: {
            Label("存储到文件", systemImage: "folder")
          }
          ShareLink(item: file.url) {
            Label("分享", systemImage: "square.and.arrow.up")
          }
          if file.cached, let reload {
            Button {
              menu = false
              reload()
            } label: {
              Label("从 Mac 重新下载", systemImage: "arrow.clockwise")
            }.disabled(!online || saving)
          }
        } header: {
          Text(verbatim: file.url.lastPathComponent).textCase(nil)
            .lineLimit(1).truncationMode(.middle)
        }
        Button("关闭预览") { dismiss() }.disabled(saving)
      }
      .tint(.primary)
      .presentationDetents([.height(file.cached ? 370 : 315), .large])
      .presentationDragIndicator(.visible)
      .interactiveDismissDisabled(saving)
      .sheet(isPresented: $exporting) { ExportFile(file: file).ignoresSafeArea() }
    }
    .task(id: file.url) {
      do {
        let image = try await Task.detached(priority: .userInitiated) { [file] in
          guard let source = CGImageSourceCreateWithURL(file.url as CFURL, nil)
          else { throw Failure("无法读取图片") }
          return try PhotoBitmap(source: source, pixelBudget: 24_000_000)
        }.value
        if !Task.isCancelled { bitmap = image }
      } catch { failed = true }
    }
  }

  private func close() {
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction) { dismiss() }
  }
}
