import SwiftUI

// Share block layout between messages and documents. Only messages have
// a job that can authorize local file links and image downloads.
struct MarkdownBlockView<Inline: View>: View {
  let block: MessageBlock
  var codeBackground: Color = .paper
  let inline: (AttributedString) -> Inline

  var body: some View {
    HStack(alignment: .top, spacing: 6) {
      if block.listDepth > 0 {
        Text(block.marker ?? "").monospacedDigit()
          .frame(minWidth: 18, alignment: .trailing)
      }
      content(block.content)
    }
    .padding(.leading, CGFloat(min(5, max(0, block.listDepth - 1))) * 20)
    .padding(.leading, block.quote ? 12 : 0)
    .overlay(alignment: .leading) {
      if block.quote { Capsule().fill(Color.iris.opacity(0.6)).frame(width: 3) }
    }
  }

  @ViewBuilder private func content(_ content: MessageBlock.Content) -> some View {
    switch content {
    case .visualization:
      ProgressView("正在生成图表…").font(.subheadline)
    case .browserActivity(let title):
      Label(title.map { "浏览器 · " + $0 } ?? "浏览器", systemImage: "safari")
        .font(.subheadline).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
    case .paragraph(let value):
      inline(value)
    case .heading(let level, let value):
      inline(value)
        .font(headingFont(level)).accessibilityAddTraits(.isHeader)
        .padding(.top, 6)
    case .code(let code):
      ScrollView(.horizontal) {
        Text(verbatim: code).font(.system(.callout, design: .monospaced))
          .lineSpacing(3).textSelection(.enabled).padding(12)
      }.background(codeBackground, in: .rect(cornerRadius: 12))
    case .rule:
      VStack { Divider() }.padding(.vertical, 4)
    case .table(let table):
      messageTable(table)
    }
  }

  private func headingFont(_ level: Int) -> Font {
    switch level {
    case 1: .title.bold()
    case 2: .title2.bold()
    case 3: .title3.weight(.semibold)
    default: .headline
    }
  }

  @ScaledMetric(relativeTo: .subheadline) private var columnWidth: CGFloat = 118

  private func messageTable(_ table: MessageBlock.Table) -> some View {
    let count = table.columns.count
    let shape = RoundedRectangle(cornerRadius: 12)
    return ScrollView(.horizontal) {
      VStack(alignment: .leading, spacing: 0) {
        ForEach(table.rows, id: \.index) { row in
          if row.index != 0 { Divider() }
          HStack(alignment: .top, spacing: 0) {
            ForEach(table.columns.indices, id: \.self) { column in
              let alignment = table.columns[column].alignment
              inline(row.cells[column] ?? AttributedString())
                .font(.subheadline.weight(row.index == 0 ? .semibold : .regular))
                .multilineTextAlignment(
                  alignment == .center ? .center : alignment == .right ? .trailing : .leading
                )
                .frame(
                  maxWidth: .infinity,
                  alignment:
                    alignment == .center ? .center : alignment == .right ? .trailing : .leading
                )
                .padding(.horizontal, 11).padding(.vertical, 9)
                .containerRelativeFrame(.horizontal) { width, _ in
                  if count == 2 {
                    let first = max(columnWidth, width * 0.36)
                    return column == 0 ? first : max(columnWidth, width - first)
                  }
                  // Fit a whole number of columns at either end of a wide table.
                  let visible = min(CGFloat(count), max(1, (width / columnWidth).rounded()))
                  return width / visible
                }
            }
          }
          .background(row.index == 0 ? Color.highlight : Color.paper)
        }
      }
    }
    .scrollIndicatorsFlash(onAppear: true)
    .clipShape(shape)
    .overlay(shape.strokeBorder(.secondary.opacity(0.18)))
  }
}

struct MarkdownPreview: View {
  let text: String
  @State private var document: MarkdownDocument?

  var body: some View {
    if let document {
      ScrollViewReader { scroll in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 12) {
            ForEach(document.blocks.indices, id: \.self) { index in
              MarkdownBlockView(
                block: document.blocks[index],
                codeBackground: Color(uiColor: .secondarySystemBackground)
              ) { value in
                Text(document.inline(value)).lineSpacing(4).textSelection(.enabled)
              }
            }
          }.font(.body).padding()
        }
        .environment(
          \.openURL,
          OpenURLAction { url in
            if let index = document.destination(url) {
              scroll.scrollTo(index, anchor: .top)
              return .handled
            }
            return .systemAction
          })
      }
    } else {
      ProgressView("正在排版…")
        .task {
          let source = text
          let parsed = await Task.detached(priority: .userInitiated) {
            MarkdownDocument(source)
          }.value
          if !Task.isCancelled { document = parsed }
        }
    }
  }
}
