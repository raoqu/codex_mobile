import AppKit
import CoreImage.CIFilterBuiltins
import Foundation

enum Mode: String, CaseIterable, Identifiable {
  case off = "仅直连"
  case reverse = "自建服务器"
  case existing = "已有中继"
  var id: String { rawValue }

  func address(_ input: String) -> String? {
    if self == .off { return "" }
    let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
    if self == .existing, let parts = URLComponents(string: value),
      let ip = parts.host, let port = parts.port, (1...65535).contains(port),
      value == "https://\(ip):\(port)"
    {
      let octets = ip.split(separator: ".").compactMap { UInt8($0) }
      guard octets.count == 4, octets.map(String.init).joined(separator: ".") == ip,
        octets[0] == 10 || octets[0] == 127 || (octets[0] == 172 && (16...31).contains(octets[1]))
          || (octets[0] == 192 && octets[1] == 168)
      else { return nil }
      return value
    }
    var domain = value
    if domain.hasPrefix("wss://") {
      domain.removeFirst(6)
      if domain.hasSuffix("/v1/tunnel") { domain.removeLast(10) }
    }
    domain = domain.lowercased()
    let labels = domain.split(separator: ".", omittingEmptySubsequences: false)
    guard domain.utf8.count <= 253, labels.count > 1,
      labels.allSatisfy({ label in
        (1...63).contains(label.count) && label.first != "-" && label.last != "-"
          && label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
      }), let last = labels.last, last.contains(where: { $0.isLetter })
    else { return nil }
    return "wss://\(domain)/v1/tunnel"
  }
}

struct MenuError: LocalizedError {
  var message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

struct Pairing: Codable, Equatable {
  let name: String?
  let url: String
  let pin: String
  let token: String
  var relay: String?
  var reverse: Bool?
  var mode: Mode {
    if relay?.isEmpty != false { return .off }
    return reverse == true ? .reverse : .existing
  }

  func qr() throws -> Data {
    let code = CIFilter.qrCodeGenerator()
    code.message = try JSONEncoder().encode(self)
    code.correctionLevel = "M"
    guard let image = code.outputImage else { throw MenuError("无法生成配对码") }
    let margin = image.extent.insetBy(dx: -5, dy: -5)
    let padded = image.composited(over: CIImage(color: .white).cropped(to: margin))
    let output = padded.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
    guard
      let data = CIContext().pngRepresentation(
        of: output, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
    else { throw MenuError("无法生成配对码") }
    return data
  }
}

struct Installation {
  let root: URL
  static let current = Installation(
    root: FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Application Support/codex-mobile"))
  private var json: URL { root.appendingPathComponent("pair.json") }
  var pair: Pairing {
    get throws {
      let pair = try JSONDecoder().decode(Pairing.self, from: Data(contentsOf: json))
      guard pair.pin.count == 64, pair.token.count == 64, pair.url.hasPrefix("https://")
      else { throw MenuError("请检查 Mac 主机的配对文件") }
      return pair
    }
  }

  func save(_ next: Pairing, replacing old: Pairing) throws {
    let png = root.appendingPathComponent("pair.png")
    let encoded = try JSONEncoder().encode(next)
    let image = try next.qr()
    guard try pair == old, next.pin == old.pin, next.token == old.token, next.url == old.url else {
      throw MenuError("配对信息已更新，请重新打开菜单")
    }
    // The host watches the JSON file. Publish it last, as one atomic rename.
    let previous = try Data(contentsOf: png)
    try image.write(to: png, options: .atomic)
    do {
      try encoded.write(to: json, options: .atomic)
    } catch {
      try previous.write(to: png, options: .atomic)
      throw error
    }
  }

  func run(_ executable: URL, _ args: [String], in dir: URL? = nil) throws -> Data {
    let task = Process()
    task.executableURL = executable
    task.arguments = args
    task.environment = [
      "MOBILE_HOME": root.path, "COPYFILE_DISABLE": "1", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
    ]
    task.currentDirectoryURL = dir
    let output = Pipe()
    task.standardOutput = output
    task.standardError = FileHandle.nullDevice
    try task.run()
    let result = output.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    guard task.terminationStatus == 0 else {
      throw MenuError("连接失败。请检查域名、证书和服务器上的路由配置。")
    }
    return result
  }

  func host(_ args: [String]) throws -> Data {
    try run(root.appendingPathComponent("host"), args)
  }

  func test(_ address: String, mode: Mode) throws {
    let file = root.appendingPathComponent("current/service.plist")
    let plist =
      try PropertyListSerialization.propertyList(
        from: Data(contentsOf: file), format: nil) as? [String: Any]
    guard let env = plist?["EnvironmentVariables"] as? [String: String],
      let listen = env["MOBILE_LISTEN"]
    else { throw MenuError("请检查 Mac 主机安装") }
    if mode == .reverse {
      _ = try host(["relay-test", address, listen])
    } else {
      let local = listen.replacingOccurrences(
        of: "0.0.0.0:", with: "127.0.0.1:", options: .anchored)
      let target =
        mode == .off
        ? local : address.replacingOccurrences(of: "https://", with: "", options: .anchored)
      let commit = try String(
        contentsOf: root.appendingPathComponent("current/COMMIT"), encoding: .utf8)
      _ = try host(["probe", target, commit.trimmingCharacters(in: .whitespacesAndNewlines)])
    }
  }

  func apply(_ address: String, mode: Mode, replacing old: Pairing) throws -> Pairing {
    try test(address, mode: mode)
    var next = old
    next.relay = address.isEmpty ? nil : address
    next.reverse = mode == .reverse ? true : nil
    try save(next, replacing: old)
    return next
  }

  func relayCommand(_ args: [String]) throws {
    guard args.count >= 2, let endpoint = Mode.reverse.address(args[1]) else {
      throw MenuError("请指定自建中继的独立域名")
    }
    switch (args[0], args.count) {
    case ("--export-relay", 3):
      let destination = URL(fileURLWithPath: args[2])
      try export(endpoint, to: destination, overwrite: false)
    case ("--enable-relay", 2):
      _ = try apply(endpoint, mode: .reverse, replacing: pair)
    default:
      throw MenuError("用法：--export-relay 域名 新文件路径 或 --enable-relay 域名")
    }
  }

  func export(_ address: String, to destination: URL, overwrite: Bool = true) throws {
    guard Mode.reverse.address(address) == address, let domain = URL(string: address)?.host else {
      throw MenuError("请填写独立域名")
    }
    let routes = try host(["relay-routes", address])
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(
      at: tmp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: tmp) }
    let folder = tmp.appendingPathComponent("codex-relay")
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    try routes.write(to: folder.appendingPathComponent("routes.json"))
    for arch in ["amd64", "arm64"] {
      let name = "linux-" + arch
      let source = root.appendingPathComponent("current/\(name)/relay")
      try fm.copyItem(at: source, to: folder.appendingPathComponent("relay-" + arch))
    }
    for name in ["SHA256SUMS", "SHA256SUMS.sig", "release.pub"] {
      try fm.copyItem(
        at: root.appendingPathComponent("current/" + name), to: folder.appendingPathComponent(name))
    }
    let resources = Bundle.main.resourceURL!
    for name in ["compose.yaml", "Dockerfile", "README.md", "verify.sh"] {
      try fm.copyItem(
        at: resources.appendingPathComponent(name), to: folder.appendingPathComponent(name))
    }
    let site = """
      {
      \tadmin off
      }

      \(domain) {
      \troute {
      \t\treverse_proxy /v1/tunnel 127.0.0.1:8766
      \t\trespond 404
      \t}
      }

      """
    try Data(site.utf8).write(to: folder.appendingPathComponent("Caddyfile"))
    let archive = tmp.appendingPathComponent("server.tar.gz")
    _ = try run(
      URL(fileURLWithPath: "/usr/bin/tar"), ["-czf", archive.path, "codex-relay"], in: tmp)
    try Data(contentsOf: archive).write(
      to: destination, options: overwrite ? .atomic : .withoutOverwriting)
  }
}
