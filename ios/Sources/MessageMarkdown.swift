import Foundation

struct Visualization: Decodable {
  let path: String
  let title: String?
  let mode: String?

  static let prefix = "\u{e200}visualize\u{e202}"
  static let end: Character = "\u{e201}"

  init?(_ line: Substring) {
    guard line.hasPrefix(Self.prefix), line.last == Self.end,
      let spec = try? JSONDecoder().decode(
        Self.self, from: Data(line.dropFirst(Self.prefix.count).dropLast().utf8)),
      spec.path.hasPrefix("/"), !spec.path.hasPrefix("//"),
      !spec.path.split(separator: "/").contains(".."),
      !spec.path.contains(where: { $0.isNewline || $0 == "\0" || $0 == "\\" }),
      spec.path.lowercased().hasSuffix(".html")
    else { return nil }
    self = spec
  }
}

struct MessageBlock {
  enum Content {
    case browserActivity(String?)
    case visualization(Visualization?)
    case paragraph(AttributedString)
    case heading(Int, AttributedString)
    case code(String)
    case rule
    case table(Table)
  }

  struct Table {
    struct Row {
      let index: Int
      var cells: [Int: AttributedString] = [:]
    }

    let columns: [PresentationIntent.TableColumn]
    var rows: [Row] = []

    mutating func add(_ text: AttributedString, row: Int, column: Int) {
      // Empty cells have no attributed runs. Keep the parser's column indices.
      if rows.last?.index != row { rows.append(Row(index: row)) }
      rows[rows.count - 1].cells[column] = text
    }
  }

  let content: Content
  var quote = false
  var listDepth = 0
  var marker: String?

  // This directive occupies a whole assistant message. Read it before Markdown
  // can consume escapes or turn a title into a link, image or file preview.
  private static func browserActivity(_ text: String, streaming: Bool) -> Content? {
    guard let line = text.drop(while: \.isNewline).wholeMatch(of: #/ {0,3}(::[^\r\n]*)\s*/#)?.1
    else { return nil }
    if let match = line.wholeMatch(of: #/::browser-complete\{\h*title\h*=\h*("[^\r\n]*")\h*\}\h*/#),
      let value = try? JSONDecoder().decode(String.self, from: Data(match.1.utf8))
    {
      let title = value.trimmingCharacters(in: .whitespacesAndNewlines)
      if !title.isEmpty { return .browserActivity(title) }
    }
    // A delta can end inside the directive. Only the active tail may be partial.
    let prefix = #"::browser-complete{title=""#
    if streaming, prefix.hasPrefix(line) || (line.hasPrefix(prefix) && !line.contains("}")) {
      return .browserActivity(nil)
    }
    return nil
  }

  static func parse(_ text: String, streaming: Bool = false) -> [MessageBlock] {
    if let activity = browserActivity(text, streaming: streaming) {
      return [MessageBlock(content: activity)]
    }
    func prose(_ value: String) -> [MessageBlock] {
      markdown(source(InlineSyntax.normalize(value)))
    }
    guard text.contains("\u{e200}"),
      let parsed = try? AttributedString(
        markdown: text, options: .init(appliesSourcePositionAttributes: true))
    else { return prose(text) }

    // Match the original line, before Markdown can consume JSON escapes or
    // format the path. Only accept markers beginning in ordinary prose.
    var ranges = parsed.runs.compactMap { run -> Range<String.Index>? in
      guard run.link == nil, run.imageURL == nil,
        run.inlinePresentationIntent?.contains(.code) != true,
        run.inlinePresentationIntent?.contains(.inlineHTML) != true,
        case .paragraph = run.presentationIntent?.components.first?.kind,
        parsed[run.range].characters.contains("\u{e200}"),
        let position = run.markdownSourcePosition
      else { return nil }
      return Range(position, in: text)
    }[...]
    var blocks: [MessageBlock] = []
    var start = text.startIndex
    func append(_ part: Substring) {
      if part.contains(where: { !$0.isWhitespace }) { blocks += prose(String(part)) }
    }
    text.enumerateSubstrings(in: text.startIndex..., options: [.byLines, .substringNotRequired]) {
      _, range, enclosing, _ in
      let raw = text[range]
      let line = raw.drop(while: { $0 == " " })
      guard line.first == "\u{e200}", raw.count - line.count <= 3 else { return }
      while let first = ranges.first, first.upperBound <= line.startIndex { ranges.removeFirst() }
      guard ranges.first?.contains(line.startIndex) == true else { return }
      var marker = line
      while marker.last == " " || marker.last == "\t" { marker.removeLast() }
      let content: Content
      if let spec = Visualization(marker) {
        content = .visualization(spec)
      } else if streaming && range.upperBound == text.endIndex
        && (Visualization.prefix.hasPrefix(marker)
          || (marker.hasPrefix(Visualization.prefix) && !marker.contains(Visualization.end)))
      {
        content = .visualization(nil)
      } else if marker.hasPrefix(Visualization.prefix), marker.last == Visualization.end {
        content = .paragraph(AttributedString("无法识别图表引用"))
      } else {
        return
      }
      append(text[start..<range.lowerBound])
      blocks.append(MessageBlock(content: content))
      start = enclosing.upperBound
    }
    if blocks.isEmpty { return prose(text) }
    append(text[start...])
    return blocks
  }

  static func markdown(_ text: String) -> [MessageBlock] {
    guard let value = try? AttributedString(markdown: text),
      !value.characters.isEmpty
    else {
      return [MessageBlock(content: .paragraph(AttributedString(text)))]
    }
    var blocks: [MessageBlock] = []
    var seenItems: Set<Int> = []
    var pending: (id: Int, intent: PresentationIntent?, table: Table)?

    func append(_ content: Content, in intent: PresentationIntent?) {
      var block = MessageBlock(content: content)
      var ordered = false
      for component in (intent?.components ?? []).reversed() {
        switch component.kind {
        case .blockQuote: block.quote = true
        case .orderedList: ordered = true
        case .unorderedList: ordered = false
        case .listItem(let ordinal):
          block.listDepth += 1
          block.marker =
            seenItems.insert(component.identity).inserted
            ? (ordered ? "\(ordinal)." : "•") : nil
        default: break
        }
      }
      blocks.append(block)
    }

    // A single cell or paragraph can span multiple inline runs (links, bold, code).
    for (intent, range) in value.runs[\.presentationIntent] {
      let components = intent?.components ?? []
      let piece = AttributedString(value[range])
      // Foundation puts the cell, row and owning table first, in that order.
      let owner = components.dropFirst(2).first
      if let previous = pending, previous.id != owner?.identity {
        append(.table(previous.table), in: previous.intent)
        pending = nil
      }
      if case .tableCell(let column) = components.first?.kind, let owner,
        case .table(let columns) = owner.kind
      {
        if pending == nil { pending = (owner.identity, intent, Table(columns: columns)) }
        let row: Int
        if case .tableRow(let index) = components[1].kind { row = index } else { row = 0 }
        pending?.table.add(inline(piece), row: row, column: column)
        continue
      }
      switch components.first?.kind {
      case .header(let level): append(.heading(level, inline(piece)), in: intent)
      case .codeBlock:
        var code = String(piece.characters)
        if code.last == "\n" { code.removeLast() }
        append(.code(code), in: intent)
      case .thematicBreak: append(.rule, in: intent)
      default: append(.paragraph(inline(piece)), in: intent)
      }
    }
    if let pending { append(.table(pending.table), in: pending.intent) }
    return blocks
  }

  private static func inline(_ value: AttributedString) -> AttributedString {
    // Keep intentional line breaks, including consecutive lines of file links.
    var text = AttributedString()
    for run in value.runs {
      let part = value[run.range]
      if run.inlinePresentationIntent?.contains(.softBreak) == true
        || (run.inlinePresentationIntent?.contains(.inlineHTML) == true
          && ["<br>", "<br/>", "<br />"].contains(String(part.characters).lowercased()))
      {
        text.append(AttributedString("\n"))
      } else {
        text.append(AttributedString(part))
      }
    }
    text.presentationIntent = nil
    return text
  }

  // The host also accepts unescaped spaces in file destinations. Only normalize
  // prose, so copying a code sample always gives the original path syntax.
  private static func source(_ text: String) -> String {
    let pattern = #"\]\(([^()<>"'\r\n ]+ [^()<>"'\r\n]*\.[a-zA-Z0-9]+)\)"#
    guard text.contains("]("), text.range(of: pattern, options: .regularExpression) != nil,
      let parsed = try? AttributedString(
        markdown: text, options: .init(appliesSourcePositionAttributes: true))
    else { return text }
    func normalized(_ part: Substring) -> String {
      part.replacingOccurrences(of: pattern, with: "](<$1>)", options: .regularExpression)
    }
    var output = ""
    var start = text.startIndex
    for run in parsed.runs {
      if run.inlinePresentationIntent?.contains(.code) != true {
        guard case .codeBlock = run.presentationIntent?.components.first?.kind else { continue }
      }
      guard let position = run.markdownSourcePosition, let range = Range(position, in: text),
        range.lowerBound >= start
      else { continue }
      output += normalized(text[start..<range.lowerBound]) + text[range]
      start = range.upperBound
    }
    return output + normalized(text[start...])
  }
}

struct MarkdownDocument {
  static let previewLimit = 2 * 1024 * 1024

  static func supports(_ name: String) -> Bool {
    ["md", "markdown"].contains((name as NSString).pathExtension.lowercased())
  }

  let blocks: [MessageBlock]
  private var headings: [String: Int] = [:]

  init(_ text: String) {
    blocks = MessageBlock.markdown(text)
    var duplicates: [String: Int] = [:]
    for (index, block) in blocks.enumerated() {
      guard case .heading(_, let title) = block.content else { continue }
      let slug = String(title.characters).lowercased()
        .filter { $0.isLetter || $0.isNumber || $0.isWhitespace || $0 == "-" || $0 == "_" }
        .replacingOccurrences(of: " ", with: "-")
      var suffix = duplicates[slug, default: 0]
      var key = slug
      while headings[key] != nil {
        suffix += 1
        key = slug + "-" + String(suffix)
      }
      duplicates[slug] = suffix
      headings[key] = index
    }
  }

  func destination(_ url: URL) -> Int? {
    guard url.absoluteString.hasPrefix("#"), let fragment = url.fragment(percentEncoded: false)
    else { return nil }
    return fragment.isEmpty ? 0 : headings[fragment.lowercased()]
  }

  // A downloaded document cannot grant access to other files. Keep image
  // descriptions and unsupported link labels as text, including in tables.
  func inline(_ value: AttributedString) -> AttributedString {
    var result = value
    for run in value.runs {
      if run.imageURL != nil { result[run.range].imageURL = nil }
      if let url = run.link, destination(url) == nil,
        !["http", "https", "mailto"].contains(url.scheme?.lowercased())
      {
        result[run.range].link = nil
      }
    }
    return result
  }
}
