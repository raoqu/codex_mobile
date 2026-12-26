import AppKit
import SwiftUI

@MainActor
final class MenuModel: ObservableObject {
  @Published var pair: Pairing?
  @Published var mode = Mode.off
  @Published var address = ""
  @Published var online: Bool?
  @Published var busy = false
  @Published var message = ""
  @Published var failed = false
  let install: Installation

  init(_ install: Installation = .current) {
    self.install = install
    refresh()
  }

  func refresh() {
    guard !busy else { return }
    do {
      let latest = try install.pair
      if latest != pair {
        pair = latest
        mode = latest.mode
        address = latest.relay ?? ""
        message = ""
      }
    } catch {
      pair = nil
      feedback("无法读取本机配对，请检查主机安装。", error: true)
    }
  }

  func ping() async {
    let current = install
    online = await Task.detached { (try? current.test("", mode: .off)) != nil }.value
  }

  var destination: String? {
    guard let pair, let result = mode.address(address), result != pair.url else { return nil }
    // A still-running outbound tunnel would make a forward-only probe to the same address
    // succeed even if the server had no private route at all.
    if mode == .existing && pair.mode == .reverse && result == pair.relay { return nil }
    return result
  }

  func feedback(_ text: String, error: Bool = false) {
    failed = error
    message = text
  }

  func save() {
    guard let old = pair, let endpoint = destination, !busy else { return }
    let choice = mode
    let current = install
    busy = true
    feedback(choice == .off ? "正在检查本机…" : "正在通过中继验证本机身份…")
    Task {
      defer { busy = false }
      do {
        pair = try await Task.detached {
          try current.apply(endpoint, mode: choice, replacing: old)
        }.value
        online = true
        feedback(choice == .off ? "已关闭中继，配对码已更新。" : "验证通过，已保存并更新配对码。")
      } catch {
        feedback("未更改配置。\(error.localizedDescription)", error: true)
      }
    }
  }

  func export() {
    guard let endpoint = destination, mode == .reverse, !busy else { return }
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "codex-relay.tar.gz"
    panel.canCreateDirectories = true
    panel.title = "导出 Linux 服务器部署包"
    panel.prompt = "导出"
    panel.message = "包含中继程序和本机认证摘要。仅上传到你自己的服务器。"
    guard panel.runModal() == .OK, let file = panel.url else { return }
    busy = true
    let current = install
    Task {
      defer { busy = false }
      do {
        try await Task.detached { try current.export(endpoint, to: file) }.value
        feedback("已导出。请按压缩包内 README 部署，再测试并保存。")
        NSWorkspace.shared.activateFileViewerSelecting([file])
      } catch {
        feedback("导出失败。请检查安装和保存位置。", error: true)
      }
    }
  }
}

struct MenuPanel: View {
  static let size = CGSize(width: 382, height: 490)
  @ObservedObject var model: MenuModel
  var close: () -> Void
  @State var settings = false
  @State var code: NSImage?
  private let accent = Color(red: 0.31, green: 0.35, blue: 0.9)

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 11) {
        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 42, height: 42)
          .clipShape(.rect(cornerRadius: 10))
        VStack(alignment: .leading, spacing: 3) {
          Text("Codex Mobile").font(.system(size: 16, weight: .semibold))
          Text(model.pair?.name ?? "我的 Mac").foregroundStyle(.secondary).lineLimit(1)
        }
        Spacer()
        HStack(spacing: 6) {
          Circle().fill(model.online == true ? .green : model.online == nil ? .gray : .orange)
            .frame(width: 7, height: 7)
          Text(model.online == true ? "主机在线" : model.online == nil ? "检测中" : "主机离线")
            .font(.callout)
        }
      }
      Picker("页面", selection: $settings) {
        Text("手机配对").tag(false)
        Text("服务器中继").tag(true)
      }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: .infinity)
      if let pair = model.pair {
        if settings {
          relayForm
        } else {
          pairing(pair)
        }
      } else {
        ContentUnavailableView(
          "主机未就绪", systemImage: "desktopcomputer.trianglebadge.exclamationmark",
          description: Text(model.message))
      }
      if !settings { Spacer(minLength: 0) }
      Divider()
      HStack {
        Text(
          "Mac · "
            + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
              ?? "")
        )
        .foregroundStyle(.secondary).font(.caption)
        Spacer()
        Button("刷新") {
          model.refresh()
          Task { await model.ping() }
        }.disabled(model.busy)
        Button("关闭", action: close)
          .keyboardShortcut(.cancelAction)
      }
    }
    .padding(20).frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
    .background(Color(nsColor: .windowBackgroundColor))
    .tint(accent)
    .onChange(of: settings) { _, _ in code = nil }
    .onChange(of: model.pair) { _, _ in code = nil }
    .onDisappear { code = nil }
  }

  private func pairing(_ pair: Pairing) -> some View {
    VStack(spacing: 10) {
      if let code {
        Button {
          self.code = nil
        } label: {
          Image(nsImage: code).interpolation(.none).resizable()
            .frame(width: 212, height: 212).clipShape(.rect(cornerRadius: 12))
        }.buttonStyle(.plain).accessibilityLabel("隐藏配对码").help("点击隐藏配对码")
      } else {
        VStack(spacing: 12) {
          Image(systemName: "qrcode.viewfinder").font(.system(size: 42, weight: .light))
            .foregroundStyle(accent)
          Text("连接这台 Mac").font(.headline)
          Text("在 iPhone 上打开 Codex Mobile，\n选择「扫描配对码」。")
            .multilineTextAlignment(.center).foregroundStyle(.secondary)
          Button("显示配对码") {
            if let png = try? pair.qr() { code = NSImage(data: png) }
          }.buttonStyle(.borderedProminent).controlSize(.large)
        }.frame(maxWidth: .infinity, minHeight: 212)
          .background(.background.opacity(0.65), in: .rect(cornerRadius: 14))
      }
      Text(pair.relay == nil ? "扫码后可直连这台 Mac。请勿分享配对码。" : "扫码自动添加直连和中继。请勿分享配对码。")
        .font(.callout)
      VStack(spacing: 6) {
        LabeledContent("直连", value: pair.url)
        LabeledContent("中继", value: pair.relay ?? "未启用")
      }.font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
    }.frame(maxWidth: .infinity)
  }

  private var relayForm: some View {
    VStack(alignment: .leading, spacing: 12) {
      Picker("连接方式", selection: $model.mode) {
        ForEach(Mode.allCases) { mode in Text(mode.rawValue).tag(mode) }
      }.onChange(of: model.mode) { _, _ in model.message = "" }
      if model.mode == .off {
        Label("仅使用局域网", systemImage: "wifi").font(.headline)
        Text("保存后会停用这台 Mac 的中继。已配对的手机需要在同一局域网内连接一次，以更新线路。")
          .foregroundStyle(.secondary)
      } else {
        Text(model.mode == .reverse ? "服务器域名" : "中继地址").font(.headline)
        TextField(
          model.mode == .reverse ? "relay.example.com" : "wss://relay.example.com/v1/tunnel",
          text: $model.address
        )
        .textFieldStyle(.roundedBorder).controlSize(.large).autocorrectionDisabled()
        .onChange(of: model.address) { _, _ in model.message = "" }
        if model.mode == .reverse {
          Text("将域名解析到你的 Linux 服务器，上传部署包并按包内说明启动。Mac 会主动连接，无需 VPN。")
            .foregroundStyle(.secondary)
          Button {
            model.export()
          } label: {
            Label("导出服务器部署包…", systemImage: "shippingbox")
          }.disabled(model.destination == nil)
        } else {
          Text("用于已配置私网转发的中继。可填 WSS 域名或 https://私网地址:端口。").foregroundStyle(.secondary)
        }
      }
      if !model.message.isEmpty {
        Text(model.message).foregroundStyle(model.failed ? Color.red : Color.secondary)
          .font(.callout).lineLimit(3)
      } else if !model.address.isEmpty && model.destination == nil {
        Text("地址无效，请检查域名或私网地址。").font(.callout).foregroundStyle(.orange)
      }
      Spacer(minLength: 0)
      HStack {
        if model.busy { ProgressView().controlSize(.small) }
        Spacer()
        Button(model.mode == .off ? "保存" : "测试并保存") { model.save() }
          .controlSize(.large).buttonStyle(.borderedProminent).disabled(model.destination == nil)
      }
    }.disabled(model.busy)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }
}

#if !MENU_CHECK
  @main
#endif
@MainActor
final class MenuApp: NSObject, NSApplicationDelegate {
  private var status: NSStatusItem!
  private let popover = NSPopover()
  private var model: MenuModel!

  static func main() {
    umask(0o077)
    let args = Array(CommandLine.arguments.dropFirst())
    if args.first?.hasPrefix("--") == true {
      do {
        try Installation.current.relayCommand(args)
        print(args.first == "--export-relay" ? "已导出中继部署包" : "中继验证通过，已保存并更新配对码")
        return
      } catch {
        let message = (error as? MenuError)?.message ?? "请检查安装目录、文件权限和目标文件是否已存在"
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(1)
      }
    }
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = MenuApp()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    if let icon = Bundle.main.image(forResource: "Icon") { NSApp.applicationIconImage = icon }
    model = MenuModel()
    status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let button = status.button
    button?.image = NSImage(systemSymbolName: "terminal", accessibilityDescription: "Codex Mobile")
    button?.toolTip = "Codex Mobile · 手机配对与服务器中继"
    button?.target = self
    button?.action = #selector(toggle)
    popover.behavior = .transient
  }

  static func prepare(_ popover: NSPopover, panel: MenuPanel, visibleFrame: CGRect) {
    // Leave space for AppKit's margins and arrow on the status item's display.
    let size = CGSize(
      width: min(MenuPanel.size.width, max(1, visibleFrame.width - 44)),
      height: min(MenuPanel.size.height, max(1, visibleFrame.height - 44)))
    if size == MenuPanel.size {
      popover.contentViewController = NSHostingController(rootView: panel)
    } else {
      popover.contentViewController = NSHostingController(
        rootView: ScrollView([.horizontal, .vertical]) { panel }
          .frame(width: size.width, height: size.height))
    }
    // AppKit positions the popover using contentSize before SwiftUI lays out its view.
    popover.contentSize = size
  }

  @objc private func toggle() {
    if popover.isShown {
      popover.performClose(nil)
      return
    }
    guard let button = status.button, let screen = button.window?.screen ?? NSScreen.main else {
      return
    }
    model.refresh()
    let panel = MenuPanel(model: model, close: { [weak self] in self?.popover.performClose(nil) })
    Self.prepare(popover, panel: panel, visibleFrame: screen.visibleFrame)
    NSApp.activate(ignoringOtherApps: true)
    popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    Task { await model.ping() }
  }
}
