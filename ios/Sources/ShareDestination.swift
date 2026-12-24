import Foundation
import Security

// Separate from the app's host list. The extension can only see the active
// destination. Preferences and other host credentials stay in the app.
struct ShareDestination: Codable, Equatable {
  let pair: Pair
  let project: Project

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

  static func read() throws -> Self? {
    guard let data = try Vault.readValue(query) else { return nil }
    let target = try JSONDecoder().decode(Self.self, from: data)
    guard target.pair.valid, target.project.readOnly != true else { throw Failure("分享设置无效") }
    return target
  }

  static func save(_ target: Self?) throws {
    try Vault.writeValue(try target.map { try JSONEncoder().encode($0) }, for: query)
  }
}
