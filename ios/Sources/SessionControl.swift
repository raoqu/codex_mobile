import AppIntents
import Security
import SwiftUI
import WidgetKit

extension ControlHost {
  static var query: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrAccessGroup as String: Bundle.main.object(forInfoDictionaryKey: "ControlAccessGroup")
        as? String ?? "",
      kSecAttrService as String: kind,
      kSecAttrAccount as String: "hosts.v1",
    ]
  }

  static func read() throws -> [Self] {
    var request = query
    request[kSecReturnData as String] = true
    var result: CFTypeRef?
    let status = SecItemCopyMatching(request as CFDictionary, &result)
    if status == errSecItemNotFound { return [] }
    guard status == errSecSuccess, let data = result as? Data else {
      throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
    }
    return try JSONDecoder().decode([Self].self, from: data)
  }
}

@available(iOS 18.0, *)
extension ControlHost: AppEntity {
  static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "主机")
  static var defaultQuery = ControlHostQuery()

  var displayRepresentation: DisplayRepresentation {
    DisplayRepresentation(title: "\(title)")
  }
}

@available(iOS 18.0, *)
struct ControlHostQuery: EntityQuery {
  func entities(for identifiers: [String]) async throws -> [ControlHost] {
    let hosts = try ControlHost.read()
    // Keep a removed ID distinct from a new, unconfigured button.
    return identifiers.map { ControlHost.resolve($0, in: hosts) }
  }

  func suggestedEntities() async throws -> [ControlHost] { try ControlHost.read() }
}

@MainActor
final class SessionControlLaunch: ObservableObject {
  static let shared = SessionControlLaunch()
  @Published var target: String?
  @Published var hosts = [ControlHost]()
}

// OpenIntent belongs to both targets. iOS executes it in the foreground app.
// Retain the request until its window and the paired host's stack are ready.
@available(iOS 18.0, *)
struct OpenSessionIntent: OpenIntent {
  static var title: LocalizedStringResource = "AI 新会话"
  static var isDiscoverable: Bool { false }
  @Parameter(title: "主机") var target: ControlHost

  init() {}
  init(_ host: ControlHost) { target = host }

  @MainActor
  func perform() async throws -> some IntentResult {
    SessionControlLaunch.shared.target = target.id
    return .result()
  }
}
