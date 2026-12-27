import SwiftUI

protocol LibraryTemplate: Identifiable, Codable where ID == String {
  static var key: String { get }
  static var defaults: [Self] { get }
  static var presets: [Self] { get }
  var name: String { get set }
  var summary: String { get }
}

extension LibraryTemplate {
  static var presets: [Self] { [] }

  static func read(_ data: Data) -> [Self] {
    (try? JSONDecoder().decode([Self].self, from: data)) ?? defaults
  }
}

struct TemplateScope {
  let pin: String
  let project: String
  let name: String

  func key(for library: String) -> String { "\(library).project.\(pin).\(project)" }
}

// Keep global references by ID. Renaming or reordering a template never changes
// membership, and removing a global template cannot leave a stale prompt behind.
struct ProjectTemplates<Item: LibraryTemplate>: Codable {
  var local: [Item] = []
  var preferredID: String?
  var automatic = true
  var overrides: [String: Bool] = [:]

  private func inherited(_ item: Item, optional: Set<String>) -> Bool {
    // Read-only presets were available even in projects that opted out of new custom templates.
    Item.presets.contains { $0.id == item.id } || (automatic && !optional.contains(item.id))
  }

  func includes(_ item: Item, optional: Set<String>) -> Bool {
    overrides[item.id] ?? inherited(item, optional: optional)
  }

  mutating func set(_ item: Item, included: Bool, optional: Set<String>) {
    if !included && preferredID == item.id { preferredID = nil }
    overrides[item.id] = included == inherited(item, optional: optional) ? nil : included
  }

  // Switching how future additions are handled preserves today's selection.
  mutating func setAutomatic(_ value: Bool, global: [Item], optional: Set<String>) {
    let previous = self
    automatic = value
    overrides = [:]
    for item in Item.presets + global {
      set(item, included: previous.includes(item, optional: optional), optional: optional)
    }
  }

  mutating func restoreDefaults(optional: Set<String>) {
    automatic = true
    overrides = [:]
    if let id = preferredID, optional.contains(id) { preferredID = nil }
  }
}

struct TemplateLibrary<Item: LibraryTemplate>: DynamicProperty {
  let scope: TemplateScope?
  @AppStorage private var globalData: Data
  @AppStorage private var optionalData: Data
  @AppStorage private var projectData: Data

  init(scope: TemplateScope?) {
    self.scope = scope
    _globalData = AppStorage(wrappedValue: Data(), Item.key)
    _optionalData = AppStorage(wrappedValue: Data(), Item.key + ".optional")
    _projectData = AppStorage(
      wrappedValue: Data(), scope?.key(for: Item.key) ?? Item.key + ".unused")
  }

  var global: [Item] { Item.read(globalData) }
  var optional: Set<String> {
    (try? JSONDecoder().decode(Set<String>.self, from: optionalData)) ?? []
  }
  var project: ProjectTemplates<Item> {
    (try? JSONDecoder().decode(ProjectTemplates<Item>.self, from: projectData)) ?? .init()
  }
  var choices: (presets: [Item], local: [Item], global: [Item]) {
    let selection = project
    let optional = optional
    func included(_ item: Item) -> Bool { selection.includes(item, optional: optional) }
    return (Item.presets.filter(included), selection.local, global.filter(included))
  }
  var available: [Item] {
    let items = choices
    return items.presets + items.local + items.global
  }
  var editable: [Item] { scope == nil ? global : project.local }

  func update(_ change: (inout ProjectTemplates<Item>) -> Void) {
    guard scope != nil else { return }
    var selection = project
    change(&selection)
    if let data = try? JSONEncoder().encode(selection) { projectData = data }
  }

  func save(_ item: Item, byDefault: Bool = true) {
    var items = editable
    if let index = items.firstIndex(where: { $0.id == item.id }) {
      items[index] = item
    } else {
      items.append(item)
    }
    var excluded = optional
    if byDefault { excluded.remove(item.id) } else { excluded.insert(item.id) }
    replace(items, optionalIDs: excluded)
  }

  func replace(_ items: [Item], optionalIDs: Set<String>? = nil) {
    if scope != nil {
      update { selection in
        if let id = selection.preferredID, selection.local.contains(where: { $0.id == id }),
          !items.contains(where: { $0.id == id })
        {
          selection.preferredID = nil
        }
        selection.local = items
      }
    } else {
      let excluded = (optionalIDs ?? optional).intersection(items.map(\.id))
      if let bytes = try? JSONEncoder().encode(items),
        let flags = try? JSONEncoder().encode(excluded)
      {
        optionalData = flags
        globalData = bytes
      }
    }
  }
}
