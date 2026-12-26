import Foundation
import Security

struct ShareTemplate: Codable, Equatable, Identifiable {
  let id: UUID
  let name: String
  let prompt: String
  let pin: String
  var project: Project
  var unavailable = false
}

struct ShareDestination: Equatable, Identifiable {
  let pair: Pair
  let project: Project
  var template: ShareTemplate?
  var id: String { template?.id.uuidString ?? pair.pin }
  var title: String { template?.name ?? "创建会话" }

  static func preference(for pin: String) -> String { "shareProject." + pin }

  static func recent(for pin: String) -> String { "recentShareProject." + pin }

  static func readAll() throws -> [Self] { try ShareMenu.read().destinations }

  // Shortcuts always use the active host's default, never a template.
  static func current() throws -> Self? {
    guard let active = try Vault.read().first else { return nil }
    return try ShareMenu.read().defaults.first { $0.pair == active }
  }
}

// Publish the menu and its credentials in one keychain update. Only hosts
// with a usable action need credentials. Templates refer to them by pin.
struct ShareMenu: Codable, Equatable {
  struct Host: Codable, Equatable {
    let pair: Pair
    let project: Project?
  }

  private var hosts = [Host]()
  var templates = [ShareTemplate]()

  var defaults: [ShareDestination] {
    hosts.compactMap { host in
      host.project.map { ShareDestination(pair: host.pair, project: $0) }
    }
  }

  var destinations: [ShareDestination] {
    let actions = templates.compactMap { template -> ShareDestination? in
      guard !template.unavailable,
        let host = hosts.first(where: { $0.pair.pin == template.pin })
      else { return nil }
      return ShareDestination(pair: host.pair, project: template.project, template: template)
    }
    return defaults + actions
  }

  fileprivate static func query(_ account: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrAccessGroup as String: Bundle.main.object(forInfoDictionaryKey: "ShareAccessGroup")
        as? String ?? "",
      kSecAttrService as String: "cc.raoqu.codex-mobile",
      kSecAttrAccount as String: account,
    ]
  }

  static func read() throws -> Self {
    guard let data = try Vault.readValue(query("share.v1")) else { return Self() }
    let decoder = JSONDecoder()
    var menu = Self()
    if let saved = try? decoder.decode(Self.self, from: data) {
      menu = saved
    } else if let list = try? decoder.decode([Host].self, from: data) {
      menu.hosts = list
    } else {
      // Through 1.42 the keychain contained only the active destination.
      menu.hosts = [try decoder.decode(Host.self, from: data)]
    }
    guard menu.hosts.allSatisfy({ $0.pair.valid && $0.project?.readOnly != true }),
      Set(menu.hosts.map(\.pair.pin)).count == menu.hosts.count,
      Set(menu.templates.map(\.id)).count == menu.templates.count,
      menu.templates.allSatisfy({ $0.project.readOnly != true })
    else { throw Failure("分享设置无效") }
    return menu
  }

  mutating func refreshTemplates(for pin: String, from catalog: Snapshot) {
    // Keep the last label for editing. A missing project must never redirect
    // to the host's default or to another project with the same name.
    guard catalog.syncIssue == nil else { return }
    for i in templates.indices where templates[i].pin == pin {
      let id = templates[i].project.id
      let project = catalog.projects.first { $0.id == id && $0.readOnly != true }
      templates[i].unavailable = project == nil
      if let project { templates[i].project = project }
    }
  }

  // Host order only affects the default actions. Closing sharing hides
  // templates without destroying them. Forgetting a host removes them.
  @MainActor
  mutating func sync(
    _ pairs: [Pair], updating pin: String? = nil, project: Project? = nil, enabled: Bool = true
  ) {
    let paired = Set(pairs.map(\.pin))
    templates.removeAll { !paired.contains($0.pin) }
    let projects = Dictionary(uniqueKeysWithValues: defaults.map { ($0.pair.pin, $0.project) })
    let active = Set(templates.filter { !$0.unavailable }.map(\.pin))
    hosts = pairs.compactMap { pair in
      let key = ShareDestination.preference(for: pair.pin)
      guard pair.pin == pin ? enabled : UserDefaults.standard.string(forKey: key) != "" else {
        return nil
      }
      let value = pair.pin == pin ? project : projects[pair.pin]
      guard value != nil || active.contains(pair.pin) else { return nil }
      return Host(pair: pair, project: value)
    }
  }

  func save() throws {
    let encoder = JSONEncoder()
    let query = Self.query("share.v1")
    if templates.isEmpty {
      try Vault.writeValue(hosts.isEmpty ? nil : try encoder.encode(hosts), for: query)
    } else {
      try Vault.writeValue(try encoder.encode(self), for: query)
    }
  }
}

// The URL only wakes the app. Only the paired extension can supply a chat,
// and this record can never issue a new message or contain the shared input.
struct SharedChat: Codable, Equatable {
  static let url = URL(string: "cc.raoqu.codex-mobile://shared-chat")!
  private static let query = ShareMenu.query("shared-chat.v1")
  let pin: String
  let chat: String
  var created = Date()

  func save() throws {
    try Vault.writeValue(JSONEncoder().encode(self), for: Self.query)
  }

  static func take() throws -> Self? {
    guard let data = try Vault.readValue(query) else { return nil }
    try Vault.writeValue(nil, for: query)
    let receipt = try JSONDecoder().decode(Self.self, from: data)
    guard (0...1800).contains(-receipt.created.timeIntervalSinceNow) else { return nil }
    return receipt
  }
}
