import SwiftUI

struct WrappingLayout: Layout {
  var spacing: CGFloat = 8
  var centered = false

  private struct Row {
    var items: [(LayoutSubview, CGSize)] = []
    var width: CGFloat = 0
    var height: CGFloat = 0
  }

  private func rows(_ subviews: Subviews, width: CGFloat?) -> [Row] {
    var rows: [Row] = []
    var row = Row()
    let limit = width ?? .infinity
    for item in subviews {
      // Measure against a full row so only oversized items need to shrink.
      let size = item.sizeThatFits(ProposedViewSize(width: width, height: nil))
      if !row.items.isEmpty, row.width + spacing + size.width > limit {
        rows.append(row)
        row = Row()
      }
      if !row.items.isEmpty { row.width += spacing }
      row.items.append((item, size))
      row.width += size.width
      row.height = max(row.height, size.height)
    }
    if !row.items.isEmpty { rows.append(row) }
    return rows
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let rows = rows(subviews, width: proposal.width)
    let width = rows.map(\.width).max() ?? 0
    let height = rows.reduce(0) { $0 + $1.height } + CGFloat(max(0, rows.count - 1)) * spacing
    return CGSize(width: width, height: height)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    var y = bounds.minY
    for row in rows(subviews, width: proposal.width) {
      var x = centered ? bounds.midX - row.width / 2 : bounds.minX
      for (item, size) in row.items {
        item.place(
          at: CGPoint(x: x, y: y + row.height / 2), anchor: .leading,
          proposal: ProposedViewSize(size))
        x += size.width + spacing
      }
      y += row.height + spacing
    }
  }
}
