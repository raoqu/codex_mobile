import Foundation
import Security

// The extension sees only hosts with a writable sharing destination.
// Pairing order and preferences are managed by the main app.
struct ShareDestination: Codable, Equatable, Identifiable {
  let pair: Pair
  let project: Project
  var id: String { pair.pin }
  var label: String { "\(pair.label) · \(project.name)" }

  static func preference(for pin: String) -> String { "shareProject." + pin }

  static func recent(for pin: String) -> String { "recentShareProject." + pin }

  private static var query: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrAccessGroup as String: Bundle.main.object(forInfoDictionaryKey: "ShareAccessGroup")
        as? String ?? "",
      kSecAttrService as String: "cc.raoqu.codex-mobile",
      kSecAttrAccount as String: "share.v1",
    ]
  }

  static func readAll() throws -> [Self] {
    guard let data = try Vault.readValue(query) else { return [] }
    let decoder = JSONDecoder()
    let targets: [Self]
    if let list = try? decoder.decode([Self].self, from: data) {
      targets = list
    } else {
      // Through 1.42 the keychain contained only the active destination.
      targets = [try decoder.decode(Self.self, from: data)]
    }
    guard targets.allSatisfy({ $0.pair.valid && $0.project.readOnly != true }),
      Set(targets.map(\.id)).count == targets.count
    else { throw Failure("分享设置无效") }
    return targets
  }

  // Shortcuts open the main app. Never fall through to another host when
  // sharing is disabled on the active one.
  static func current() throws -> Self? {
    guard let active = try Vault.read().first else { return nil }
    return try readAll().first { $0.pair == active }
  }

  // Always take the order and connection details from the private pairing
  // list. Only replace the project for the host whose catalog was refreshed.
  @MainActor
  static func sync(_ hosts: [Pair], updating pin: String? = nil, project: Project? = nil) throws {
    let previous = try readAll()
    let projects = Dictionary(uniqueKeysWithValues: previous.map { ($0.id, $0.project) })
    let targets = hosts.compactMap { host -> Self? in
      guard let value = host.pin == pin ? project : projects[host.pin] else { return nil }
      return Self(pair: host, project: value)
    }
    if targets != previous {
      try Vault.writeValue(targets.isEmpty ? nil : try JSONEncoder().encode(targets), for: query)
    }
  }
}
