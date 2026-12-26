import AppKit
import SwiftUI
import Vision

@main
@MainActor
struct MenuChecks {
  static func main() throws {
    umask(0o077)
    NSApplication.shared.setActivationPolicy(.accessory)
    NSApp.applicationIconImage = Bundle.main.image(forResource: "Icon")
    let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let install = Installation(root: root)
    let original = try install.pair
    precondition(original.mode == .off)
    let address = "wss://relay.example.com/v1/tunnel"
    for good in [" Relay.Example.Com ", address, "wss://relay.example.com"] {
      precondition(Mode.reverse.address(good) == address)
    }
    for bad in [
      "", "localhost", "-x.example.com", "x..com", "wss://user@example.org/v1/tunnel",
      "relay.example.com:4000", "1.2.3.4", "a.b?key=test", "a.b\nc.d", "x.com/other",
      "https://x.com",
      "relay.example.com {", "http://example.org/v1/tunnel", "https://8.8.8.8:82",
    ] {
      precondition(Mode.reverse.address(bad) == nil && Mode.existing.address(bad) == nil, bad)
    }
    precondition(Mode.existing.address("https://10.0.0.1:1234") != nil)
    precondition(Mode.off.address(address) == "")
    try original.qr().write(to: root.appendingPathComponent("pair.png"))
    // The fixture accepts only the expected domain and listener. Never dial a real relay.
    let cliRoot = root.appendingPathComponent("cli")
    let fm = FileManager.default
    try fm.createDirectory(
      at: cliRoot.appendingPathComponent("current"), withIntermediateDirectories: true)
    for name in ["pair.json", "pair.png"] {
      try fm.copyItem(
        at: root.appendingPathComponent(name), to: cliRoot.appendingPathComponent(name))
    }
    let listener = ["EnvironmentVariables": ["MOBILE_LISTEN": "127.0.0.1:18765"]]
    try PropertyListEncoder().encode(listener).write(
      to: cliRoot.appendingPathComponent("current/service.plist"))
    let fixture = """
      #!/bin/sh
      test "$1" = relay-test && test "$2" = "\(address)" && test "$3" = 127.0.0.1:18765
      """
    precondition(
      fm.createFile(
        atPath: cliRoot.appendingPathComponent("host").path,
        contents: Data(fixture.utf8), attributes: [.posixPermissions: 0o700]))
    let cli = Installation(root: cliRoot)
    for bad in ["other.example.com", "127.0.0.1"] {
      do {
        try cli.relayCommand(["--enable-relay", bad])
        fatalError("an invalid relay was saved")
      } catch is MenuError {}
      let unchanged = try cli.pair
      precondition(unchanged == original)
    }
    try cli.relayCommand(["--enable-relay", "Relay.Example.Com"])
    let next = try cli.pair
    precondition(next.relay == address && next.reverse == true)
    try install.save(next, replacing: original)
    let saved = try install.pair
    precondition(saved == next && saved.mode == .reverse)
    func scan(_ file: String) throws -> Pairing {
      let request = VNDetectBarcodesRequest()
      request.symbologies = [.qr]
      try VNImageRequestHandler(url: root.appendingPathComponent(file)).perform([request])
      let decoded = request.results?.first?.payloadStringValue ?? ""
      return try JSONDecoder().decode(Pairing.self, from: Data(decoded.utf8))
    }
    let scanned = try scan("pair.png")
    precondition(scanned == next)
    do {
      try install.save(original, replacing: original)
      fatalError("overwrote changed pairing")
    } catch is MenuError {}
    let target = root.appendingPathComponent("server.tar.gz")
    try install.relayCommand(["--export-relay", "relay.example.com", target.path])
    do {
      try install.relayCommand(["--export-relay", "relay.example.com", target.path])
      fatalError("an existing file was overwritten")
    } catch let error as CocoaError where error.code == .fileWriteFileExists {}
    let model = MenuModel(install)
    model.online = true
    let popover = NSPopover()
    let normal = CGRect(x: 0, y: 80, width: 1728, height: 1004)
    let compact = CGRect(x: -1024, y: 0, width: 1024, height: 460)
    let panel = MenuPanel(model: model, close: {})
    MenuApp.prepare(popover, panel: panel, visibleFrame: compact)
    precondition(popover.contentSize.width == MenuPanel.size.width)
    precondition(popover.contentSize.height <= compact.height - 40)
    precondition(popover.contentViewController?.view.fittingSize == popover.contentSize)
    let qr = try NSImage(data: saved.qr())!
    for name in ["pair", "server", "qr"] {
      let content = MenuPanel(
        model: model, close: {}, settings: name == "server", code: name == "qr" ? qr : nil)
      MenuApp.prepare(popover, panel: content, visibleFrame: normal)
      let view = popover.contentViewController!.view
      precondition(popover.contentSize == MenuPanel.size && view.fittingSize == popover.contentSize)
      let window = NSWindow(
        contentRect: CGRect(origin: .zero, size: view.fittingSize),
        styleMask: .borderless, backing: .buffered, defer: false)
      window.contentView = view
      window.displayIfNeeded()
      view.layoutSubtreeIfNeeded()
      let area = view.bounds
      let rep = view.bitmapImageRepForCachingDisplay(in: area)!
      view.cacheDisplay(in: area, to: rep)
      try rep.representation(using: .png, properties: [:])!.write(
        to: root.appendingPathComponent("menu-\(name).png"))
    }
    let visible = try scan("menu-qr.png")
    precondition(visible == saved && visible.relay == address)
    try install.save(original, replacing: saved)
    let cleared = try install.pair
    let direct = try scan("pair.png")
    precondition(cleared == original && direct == original && direct.relay == nil)
    print("菜单栏弹窗尺寸、屏幕配对码扫描、直连和中继切换与导出通过")
  }
}
