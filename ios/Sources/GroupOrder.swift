import SwiftUI

// The host requires nonempty group names. Keep existing names in AppStorage,
// reserve the empty string for favorites and use nil for all projects.
enum GroupFilter: RawRepresentable, Hashable {
  case favorites
  case group(String)

  init(rawValue: String) {
    self = rawValue.isEmpty ? .favorites : .group(rawValue)
  }

  var rawValue: String {
    switch self {
    case .favorites: ""
    case .group(let name): name
    }
  }

  var title: String {
    switch self {
    case .favorites: "收藏"
    case .group(let name): name == "全部" || name == "收藏" ? "\(name)（项目组）" : name
    }
  }
}

struct GroupOrder {
  let all: [String]
  let visible: [String]
  let members: [String: [Project]]
  var destinations: [String] { all.filter { $0 != Project.pinnedGroup } }

  init(groups: [String]?, projects: [Project], preferred: [String]) {
    // Rebuild both sections in catalog order, even when every pin has a mobile group.
    var grouped = [String: [Project]]()
    var names = (groups ?? []).filter { $0 != Project.pinnedGroup }
    for project in projects {
      let group = project.displayGroup
      names.append(group)
      grouped[group, default: []].append(project)
      if project.sourceGroup == Project.pinnedGroup && group != Project.pinnedGroup {
        names.append(Project.pinnedGroup)
        grouped[Project.pinnedGroup, default: []].append(project)
      }
    }
    members = grouped
    var remaining = Set(names)
    // Pin by default, but respect an explicit move of the pinned group too.
    all = (preferred + [Project.pinnedGroup] + names).filter { remaining.remove($0) != nil }
    visible = all.filter { grouped[$0] != nil }
  }

  func sections(for filter: GroupFilter?, favorites: Set<String>) -> [(String, [Project])] {
    switch filter {
    case .favorites:
      var remaining = favorites
      let unique = visible.flatMap { members[$0] ?? [] }.filter { remaining.remove($0.id) != nil }
      return [(GroupFilter.favorites.rawValue, unique)]
    case .group(let name):
      return [(name, members[name] ?? [])]
    case nil:
      return visible.map { ($0, members[$0] ?? []) }
    }
  }

  func moving(from offsets: IndexSet, to destination: Int) -> [String] {
    // A catalog refresh can remove rows during a drag.
    guard (0...visible.count).contains(destination), offsets.allSatisfy(visible.indices.contains)
    else { return all }
    var moved = visible
    moved.move(fromOffsets: offsets, toOffset: destination)
    // Empty groups have picker entries but no distribution rows. Keep their slots.
    let replacements = Dictionary(uniqueKeysWithValues: zip(visible, moved))
    return all.map { replacements[$0] ?? $0 }
  }
}
