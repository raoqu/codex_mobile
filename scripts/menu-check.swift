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
    var next = original
    next.relay = address
    next.reverse = true
    try original.qr().write(to: root.appendingPathComponent("pair.png"))
    try install.save(next, replacing: original)
    let saved = try install.pair
    precondition(saved == next && saved.mode == .reverse)
    let request = VNDetectBarcodesRequest()
    request.symbologies = [.qr]
    try VNImageRequestHandler(url: root.appendingPathComponent("pair.png")).perform([request])
    let decoded = request.results?.first?.payloadStringValue ?? ""
    let scanned = try JSONDecoder().decode(Pairing.self, from: Data(decoded.utf8))
    precondition(scanned == next)
    do {
      try install.save(original, replacing: original)
      fatalError("overwrote changed pairing")
    } catch is MenuError {}
    let target = root.appendingPathComponent("server.tar.gz")
    try install.export(address, to: target)
    let model = MenuModel(install)
    model.online = true
    for showSettings in [false, true] {
      let view = NSHostingView(rootView: MenuPanel(model: model, close: {}, settings: showSettings))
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
        to: root.appendingPathComponent(showSettings ? "menu-server.png" : "menu-pair.png"))
    }
    try install.save(original, replacing: saved)
    let cleared = try install.pair
    precondition(cleared == original)
    print("菜单栏地址校验、配对码扫描、配置更新与中继导出通过")
  }
}
