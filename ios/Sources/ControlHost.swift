import CryptoKit
import Foundation

// The control extension receives display information only. Neither the
// position in the pairing list nor the displayed name identifies a machine.
struct ControlHost: Codable, Equatable, Identifiable, Sendable {
  let id: String
  let name: String
  let number: Int

  static let kind = "NewSessionControl"

  static func kind(for number: Int) -> String {
    number == 1 ? kind : "\(kind).\(number)"
  }

  static func button(_ number: Int, in hosts: [Self]) -> Self {
    hosts.first { $0.number == number }
      ?? Self(id: "unpaired:\(number)", name: "主机", number: number)
  }

  static func identifier(_ pin: String) -> String {
    Data(SHA256.hash(data: Data(("session-control:" + pin).utf8))).base64EncodedString()
  }

  var title: String { number > 0 ? "\(number) · \(name)" : name }
  var symbol: String {
    switch number {
    case 1...50: return "\(number).circle"
    case 51...100: return "\(number - 50).square"
    case 101...: return "plus.bubble"
    default: return "exclamationmark.triangle"
    }
  }

  static func resolve(_ id: String, in hosts: [Self]) -> Self {
    // A cached, unconfigured 1.71 button can still send the old ID.
    if id == "choose" { return button(1, in: hosts) }
    return hosts.first { $0.id == id } ?? Self(id: id, name: "主机已移除", number: -1)
  }

  static func updating(_ previous: [Self], with pairs: [(pin: String, name: String?)]) -> [Self] {
    let machines = pairs.map { (id: identifier($0.pin), name: $0.name) }
    let ids = Set(machines.map(\.id))
    let retained = previous.filter { ids.contains($0.id) }
    var used = Set(retained.map(\.number))
    var next = 1
    return machines.map { machine in
      let name = machine.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      let number: Int
      if let saved = retained.first(where: { $0.id == machine.id }) {
        number = saved.number
      } else {
        while used.contains(next) { next += 1 }
        number = next
        used.insert(next)
      }
      return Self(id: machine.id, name: name.isEmpty ? "Mac" : name, number: number)
    }.sorted { $0.number < $1.number }
  }
}
