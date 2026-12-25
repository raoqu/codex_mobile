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

  init(groups: [String]?, projectGroups: [String], preferred: [String]) {
    let populated = Set(projectGroups)
    let names = (groups ?? []) + projectGroups
    var remaining = Set(names)
    // Pin by default, but respect an explicit move of the pinned group too.
    all = (preferred + ["置顶项目"] + names).filter { remaining.remove($0) != nil }
    visible = all.filter(populated.contains)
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
