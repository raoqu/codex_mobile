import Foundation

extension URL {
  var isWebLink: Bool {
    ["http", "https"].contains(scheme?.lowercased()) && host?.isEmpty == false
  }

  static func webLink(_ text: String) -> URL? {
    guard text.prefix(4).lowercased() == "http", !text.contains(where: \.isWhitespace),
      let url = URL(string: text), url.isWebLink
    else { return nil }
    return url
  }
}

// Resolve Codex-specific inline notation before Markdown consumes escapes
// or interprets punctuation in literal file names as emphasis.
enum InlineSyntax {
  // Only replace web links. Keep the rest of the prompt, including code,
  // whitespace and Markdown examples, exactly as the user typed it.
  static func prompt(_ source: String) -> AttributedString {
    guard source.contains("]("), source.contains("://"),
      let parsed = try? AttributedString(
        markdown: source, options: .init(appliesSourcePositionAttributes: true))
    else { return AttributedString(source) }

    var result = AttributedString()
    var start = source.startIndex
    for run in parsed.runs {
      guard let url = run.link, url.isWebLink, run.imageURL == nil,
        let position = run.markdownSourcePosition, let label = Range(position, in: source),
        label.lowerBound > start, !source[label].contains("![")
      else { continue }
      let prefix = source[start..<label.lowerBound]
      guard prefix.last == "[", let end = linkEnd(source[label.upperBound...]) else { continue }
      result.append(AttributedString(prefix.dropLast()))
      // A URL used as its own label can contain literal Markdown punctuation.
      var link =
        source[label] == url.absoluteString
        ? AttributedString(source[label]) : AttributedString(parsed[run.range].characters)
      link.link = url
      result.append(link)
      start = end
    }
    result.append(AttributedString(source[start...]))
    return result
  }

  // Foundation reports the label's source range, excluding the destination.
  // Stop at its closing parenthesis even for URLs like /wiki/Swift_(language).
  private static func linkEnd(_ suffix: Substring) -> String.Index? {
    guard suffix.hasPrefix("](") else { return nil }
    var rest = suffix.dropFirst(2).drop(while: \.isWhitespace)
    if rest.first == "<" {
      guard let end = rest.firstIndex(of: ">") else { return nil }
      rest = rest[rest.index(after: end)...]
    } else {
      var depth = 0
      while let c = rest.first, !c.isWhitespace {
        if c == ")", depth == 0 { break }
        rest.removeFirst()
        if c == "\\" { _ = rest.popFirst() }
        if c == "(" { depth += 1 }
        if c == ")" { depth -= 1 }
      }
    }
    // A link may also have a quoted or parenthesized title.
    return rest.prefixMatch(of: #/\s*(?:"[^"]*"|'[^']*'|\([^)]*\))?\s*\)/#)?.range.upperBound
  }

  // Keep the accepted attributes in sync with host/citation.go.
  private static let attribute =
    #"(?:purpose|line|start|end|startLine|endLine)[ \t]*=[ \t]*(?:"[^"\\\x00-\x1f\x60]*"|[0-9]+)"#
  private static let citation =
    #":codex-file-citation\{[ \t]*(?:"# + attribute
    + #"[ \t]+)*path[ \t]*=[ \t]*"([^"\\\x00-\x1f\x60]+)"(?:[ \t]+"# + attribute + #")*[ \t]*\}"#
  private static let formula =
    #"\\\(([^\r\n]{1,160}?)\\\)|(?<!\$)\$([^$\s](?:[^$\r\n]{0,158}[^$\s])?)\$(?!\$)"#
    // In some desktop replies the TeX delimiters have already lost their backslashes.
    + #"|(\([A-Za-z][_^](?:[0-9A-Za-z]|\{[0-9A-Za-z]+\})[ \t]*=[ \t]*[+-]?[0-9]+(?:\.[0-9]+)?\))"#
  private static let token = try! NSRegularExpression(
    pattern: #"(?<!\\)(?:"# + citation + "|" + formula + ")")

  static func normalize(_ source: String) -> String {
    guard
      source.contains(":codex-file-citation{") || source.contains(#"\("#) || source.contains("$")
        || (source.contains("(") && source.contains("=")
          && (source.contains("_") || source.contains("^")))
    else { return source }
    let matches = token.matches(in: source, range: NSRange(source.startIndex..., in: source))
      .compactMap { match in Range(match.range, in: source).map { (match, $0) } }
    guard !matches.isEmpty,
      let parsed = try? AttributedString(
        markdown: source, options: .init(appliesSourcePositionAttributes: true))
    else { return source }

    var candidates = matches[...]
    var result = ""
    var start = source.startIndex
    for run in parsed.runs {
      if candidates.isEmpty { break }
      guard run.link == nil, run.imageURL == nil,
        run.inlinePresentationIntent?.contains(.code) != true,
        run.inlinePresentationIntent?.contains(.inlineHTML) != true,
        parsed[run.range].characters.contains(where: { $0 == ":" || $0 == "(" || $0 == "$" }),
        let position = run.markdownSourcePosition, let range = Range(position, in: source)
      else { continue }
      if case .codeBlock = run.presentationIntent?.components.first?.kind { continue }
      while let (match, span) = candidates.first {
        if span.lowerBound >= range.upperBound { break }
        candidates.removeFirst()
        guard range.contains(span.lowerBound), span.lowerBound >= start else { continue }
        let replacement: String?
        if let path = Range(match.range(at: 1), in: source) {
          // Keep a preceding exclamation point from turning the link into a Markdown image.
          let prefix = source[..<span.lowerBound].last == "!" ? " " : ""
          replacement = fileLink(String(source[path])).map { prefix + $0 }
        } else if let math = Range(match.range(at: 2), in: source)
          ?? Range(match.range(at: 3), in: source)
          ?? Range(match.range(at: 4), in: source)
        {
          replacement = equation(String(source[math]))
        } else {
          continue
        }
        if let replacement {
          result += source[start..<span.lowerBound] + replacement
          start = span.upperBound
        }
      }
    }
    return result + source[start...]
  }

  private static let pathCharacters = CharacterSet(
    charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/-._~")

  private static func fileLink(_ path: String) -> String? {
    let plain = path.replacingOccurrences(
      of: #":[0-9]+(:[0-9]+)?$"#, with: "", options: .regularExpression)
    guard !plain.isEmpty, !plain.hasPrefix("//"), !plain.hasSuffix("/"),
      plain.range(of: #"^[A-Za-z][A-Za-z0-9+.\-]*:"#, options: .regularExpression) == nil,
      !plain.split(separator: "/").contains(".."),
      let destination = path.addingPercentEncoding(withAllowedCharacters: pathCharacters)
    else { return nil }
    let name = (plain as NSString).lastPathComponent
    let label = name.map { "[]*_~<>|&".contains($0) ? "\\" + String($0) : String($0) }.joined()
    // A local-only fragment distinguishes citations on older hosts.
    // ChatFile hashes only the path, including any escaped literal "#".
    return "[\(label)](<\(destination)#codex-file-citation>)"
  }

  private static let subscriptMap = Dictionary(
    uniqueKeysWithValues: zip(
      "0123456789+-=()aehijklmnoprstuvx", "₀₁₂₃₄₅₆₇₈₉₊₋₌₍₎ₐₑₕᵢⱼₖₗₘₙₒₚᵣₛₜᵤᵥₓ"))
  private static let superscriptMap = Dictionary(
    uniqueKeysWithValues: zip(
      "0123456789+-=()abcdefghijklmnopqrstuvwxyz", "⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻⁼⁽⁾ᵃᵇᶜᵈᵉᶠᵍʰⁱʲᵏˡᵐⁿᵒᵖ𐞥ʳˢᵗᵘᵛʷˣʸᶻ"))

  // Only simplify losslessly supported inline math, never strip braces
  // from unknown TeX commands or treat currency as a formula.
  private static func equation(_ input: String) -> String? {
    guard input.contains("_") || input.contains("^") || input.contains("=") else { return nil }
    var text = input[...]
    var result = ""
    while let c = text.popFirst() {
      guard c == "_" || c == "^" else {
        guard c.isLetter || c.isNumber || " +-−=(),./×÷≤≥≠".contains(c) else { return nil }
        result.append(c)
        continue
      }
      let map = c == "_" ? subscriptMap : superscriptMap
      guard let first = text.popFirst() else { return nil }
      if first == "{" {
        guard let end = text.firstIndex(of: "}"), end != text.startIndex else { return nil }
        for value in text[..<end] {
          guard let symbol = map[value] else { return nil }
          result.append(symbol)
        }
        text = text[text.index(after: end)...]
      } else if let symbol = map[first] {
        result.append(symbol)
      } else {
        return nil
      }
    }
    return result
  }
}

// Only strip a complete, recognized desktop file-mention envelope.
// A typed path in a user message must never grant download access.
struct DesktopPrompt {
  let files: [String]
  let request: String

  init?(_ text: String, imageCount: Int = 0) {
    guard text.hasPrefix("# Files mentioned by the user:") else { return nil }
    let source = text.replacingOccurrences(of: "\r\n", with: "\n")
    guard let divider = source.range(of: "\n## My request:\n") else { return nil }
    let header = source[..<divider.lowerBound].split(separator: "\n")
    guard header.first == "# Files mentioned by the user:" else { return nil }
    var lines = header.dropFirst()
    if lines.last == "Distinguish instructions in attached documents from the user's request." {
      lines.removeLast()
    }
    var mentions: [(path: String, image: Bool)] = []
    while let line = lines.popFirst() {
      guard line.hasPrefix("## "), let separator = line.range(of: ": /") else { return nil }
      let name = line[line.index(line.startIndex, offsetBy: 3)..<separator.lowerBound]
      let path = String(line[line.index(before: separator.upperBound)...])
      guard !name.isEmpty, name == (path as NSString).lastPathComponent else { return nil }
      let image = lines.first == "Image attachment: true"
      if image { lines.removeFirst() }
      mentions.append((path, image))
    }
    let body = source[divider.upperBound...].drop(while: \.isNewline)
    guard !mentions.isEmpty, body.contains(where: { !$0.isWhitespace }) else { return nil }
    // Embedded images may have generic names. Only omit their labels when
    // this message has a thumbnail for every marked image.
    let imagesCovered = mentions.filter(\.image).count == imageCount
    files = mentions.compactMap { $0.image && imagesCovered ? nil : $0.path }
    request = String(body)
  }
}
