import SwiftUI
import VisionKit

struct Pairing: View {
  @EnvironmentObject var client: Client
  @AppStorage(Appearance.storageKey) private var appearance = Appearance.system
  @Environment(\.dismiss) var dismiss
  @ObservedObject private var controls = SessionControlLaunch.shared
  @State private var raw = ""
  @State private var scanning = false
  @State private var problem: String?
  @State private var removing: Pair?
  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: 24) {
          if client.hosts.isEmpty {
            Mark(size: 80)
            Text("连接研发主机").font(.title.bold())
          } else {
            VStack(alignment: .leading, spacing: 12) {
              Text("我的主机").font(.title2.bold())
              VStack(spacing: 0) {
                ForEach(client.hosts) { host in
                  HStack(spacing: 0) {
                    Button {
                      update { try client.activate(host) }
                    } label: {
                      HStack(spacing: 12) {
                        let id = ControlHost.identifier(host.pin)
                        let symbol = controls.hosts.first { $0.id == id }?.symbol
                        Image(systemName: symbol ?? "desktopcomputer").foregroundStyle(Color.iris)
                          .font(.title3)
                        VStack(alignment: .leading, spacing: 5) {
                          Text(host.label).font(.headline).lineLimit(1)
                          Text(host.url).font(.caption.monospaced()).foregroundStyle(.secondary)
                            .lineLimit(1).minimumScaleFactor(0.7)
                          if let relay = host.relay {
                            Text("中继  " + relay).font(.caption2.monospaced())
                              .foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                          }
                        }
                        Spacer()
                        if client.pair?.id == host.id {
                          Image(systemName: "checkmark.circle.fill").foregroundStyle(
                            client.online ? .green : .orange)
                        }
                      }.contentShape(Rectangle()).frame(minHeight: 68)
                    }.buttonStyle(.plain).accessibilityLabel("连接 \(host.label)")
                      .accessibilityValue(host.relay == nil ? "仅直连" : "支持中继")
                      .accessibilityAddTraits(client.pair?.id == host.id ? .isSelected : [])
                    Button {
                      removing = host
                    } label: {
                      Image(systemName: "minus.circle").foregroundStyle(.secondary)
                        .frame(width: 44, height: 52).contentShape(Rectangle())
                    }.accessibilityLabel("移除 \(host.label)")
                  }
                  if host.id != client.hosts.last?.id { Divider() }
                }
              }.padding(.leading, 14).background(Color.paper, in: .rect(cornerRadius: 16))
              if client.hosts.contains(where: { $0.relay != nil }) {
                Label(
                  client.online ? (client.viaRelay ? "当前通过中继连接" : "当前通过局域网直连") : "正在连接主机",
                  systemImage: client.viaRelay ? "arrow.triangle.swap" : "network"
                ).font(.subheadline).foregroundStyle(Color.iris)
                Text("优先直连，离开局域网后自动尝试中继。")
                  .font(.footnote).foregroundStyle(.secondary)
              }
              Text("切换主机后，原主机的任务会继续运行。").font(.footnote).foregroundStyle(.secondary)
              if #available(iOS 18, *) {
                Label(
                  "在控制中心搜索「二狗子」，按这里的编号添加新会话按钮。点按即可打开对应主机。", systemImage: "plus.bubble"
                )
                .font(.footnote).foregroundStyle(.secondary)
              }
            }
          }
          AppearancePicker(appearance: $appearance)
          VStack(spacing: 8) {
            if !client.hosts.isEmpty { Text("添加主机").font(.headline) }
            Text("扫描 Mac 上的配对码，自动添加直连地址和已启用的中继。未启用中继时，请连接同一局域网。")
              .foregroundStyle(.secondary).font(.subheadline).multilineTextAlignment(.center)
              .lineSpacing(4)
          }
          VStack(spacing: 16) {
            if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
              Button {
                scanning = true
              } label: {
                Label("扫描配对码", systemImage: "qrcode.viewfinder").frame(maxWidth: .infinity)
              }
              .foregroundStyle(Color.onIris).buttonStyle(.borderedProminent).controlSize(.large)
            }
            HStack {
              SecureField("粘贴 pair.json 的内容", text: $raw).textInputAutocapitalization(.never)
                .autocorrectionDisabled()
              Button("连接") { save(raw) }.disabled(raw.isEmpty)
            }.padding(14).background(Color.paper, in: .rect(cornerRadius: 16))
            if let problem { Text(problem).font(.footnote).foregroundStyle(Color.errorText) }
            Text("配对信息保存在本机钥匙串。请勿分享二维码或配对文件。").font(.footnote).foregroundStyle(.secondary)
          }
        }.padding(.horizontal, 26).padding(.vertical, client.hosts.isEmpty ? 60 : 16)
      }.background(Color.canvas)
        .toolbar { if client.pair != nil { Button("关闭") { dismiss() } } }
        .alert(
          "移除主机",
          isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
          presenting: removing
        ) { host in
          Button("移除", role: .destructive) { update { try client.forget(host) } }
          Button("取消", role: .cancel) {}
        } message: { host in
          if client.shareTemplates.contains(where: { $0.pin == host.pin }) {
            Text("从这台设备移除「\(host.label)」的配对和相关快捷功能？主机上的任务和历史会保留。")
          } else {
            Text("从这台设备移除「\(host.label)」的配对？主机上的任务和历史会保留。")
          }
        }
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
          }.preferredColorScheme(appearance.scheme)
        }
    }
    .preferredColorScheme(appearance.scheme)
  }
  func save(_ value: String) {
    update { try client.addHost(value) }
  }
  func update(_ action: () throws -> Void) {
    do {
      try action()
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
