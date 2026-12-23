import SwiftUI
import VisionKit

struct Pairing: View {
  @EnvironmentObject var client: Client
  @Environment(\.dismiss) var dismiss
  @State private var raw = ""
  @State private var scanning = false
  @State private var problem: String?
  @State private var removing = false
  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: 24) {
          Mark(size: 80)
          VStack(spacing: 9) {
            Text("连接研发主机").font(.title.bold())
            Text("在 Mac 上打开配对码，用手机扫码连接。\n两台设备需要在同一局域网或 VPN 内。")
              .foregroundStyle(.secondary).font(.subheadline).multilineTextAlignment(.center)
              .lineSpacing(4)
          }
          if let pair = client.pair {
            Label(pair.url, systemImage: "lock.shield").font(.footnote.monospaced())
              .foregroundStyle(.secondary)
          }
          VStack(spacing: 16) {
            if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
              Button {
                scanning = true
              } label: {
                Label("扫描配对码", systemImage: "qrcode.viewfinder").frame(maxWidth: .infinity)
              }
              .buttonStyle(.borderedProminent).controlSize(.large)
            }
            HStack {
              SecureField("粘贴 pair.json 的内容", text: $raw).textInputAutocapitalization(.never)
                .autocorrectionDisabled()
              Button("连接") { save(raw) }.disabled(raw.isEmpty)
            }.padding(14).background(.background, in: .rect(cornerRadius: 16))
            if let problem { Text(problem).font(.footnote).foregroundStyle(.red) }
            Text("配对信息保存在本机钥匙串。请勿分享二维码或配对文件。").font(.footnote).foregroundStyle(.secondary)
          }
          if client.pair != nil {
            Button("解除配对", role: .destructive) { removing = true }
              .confirmationDialog("移除本机的配对信息？", isPresented: $removing, titleVisibility: .visible) {
                Button("解除配对", role: .destructive) { save(nil) }
              }
          }
        }.padding(.horizontal, 26).padding(.top, 60)
      }.background(Color.canvas)
        .toolbar { if client.pair != nil { Button("关闭") { dismiss() } } }
        .sheet(isPresented: $scanning) {
          NavigationStack {
            Scanner { value in
              scanning = false
              save(value)
            } failed: {
              scanning = false
              problem = "无法访问相机，请允许相机权限或粘贴配对信息。"
            }
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle("扫描主机配对码").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("取消") { scanning = false } }
          }
        }
    }
  }
  func save(_ value: String?) {
    do {
      try client.setPair(value)
      dismiss()
    } catch { problem = error.localizedDescription }
  }
}
struct Scanner: UIViewControllerRepresentable {
  let scanned: (String) -> Void
  let failed: () -> Void
  func makeCoordinator() -> Coordinator { Coordinator(self) }
  func makeUIViewController(context: Context) -> DataScannerViewController {
    let controller = DataScannerViewController(
      recognizedDataTypes: [.barcode(symbologies: [.qr])], isHighlightingEnabled: true)
    controller.delegate = context.coordinator
    DispatchQueue.main.async { do { try controller.startScanning() } catch { failed() } }
    return controller
  }
  func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}
  final class Coordinator: NSObject, DataScannerViewControllerDelegate {
    let parent: Scanner
    var used = false
    init(_ parent: Scanner) { self.parent = parent }
    func dataScanner(
      _ scanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
      allItems: [RecognizedItem]
    ) {
      guard !used, case .barcode(let b) = addedItems.first, let value = b.payloadStringValue else {
        return
      }
      used = true
      scanner.stopScanning()
      parent.scanned(value)
    }
  }
}
