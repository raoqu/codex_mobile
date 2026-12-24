import SwiftUI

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
