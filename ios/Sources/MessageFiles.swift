import SwiftUI
import UniformTypeIdentifiers

struct InlinePhoto: View {
  let file: ChatFile
  var compact = false
  @EnvironmentObject private var client: Client
  @State private var image: UIImage?
  @State private var failed = false
  @State private var viewing = false

  var body: some View {
    Button {
      viewing = true
    } label: {
      Group {
        if let image {
          if compact {
            Image(uiImage: image).resizable().scaledToFill().frame(width: 88, height: 88).clipped()
          } else {
            Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: 480, maxHeight: 540)
          }
        } else {
          ZStack {
            Color.secondary.opacity(0.09)
            if failed {
              Label("查看原图", systemImage: "photo").font(.caption).foregroundStyle(Color.iris)
            } else {
              ProgressView()
            }
          }.frame(maxWidth: compact ? 88 : 480).frame(height: compact ? 88 : 180)
        }
      }.clipShape(.rect(cornerRadius: compact ? 10 : 16))
    }
    .buttonStyle(.plain)
    .accessibilityLabel("查看 " + file.name)
    .accessibilityValue(image != nil ? "缩略图已加载" : (failed ? "缩略图不可用" : "正在加载"))
    .sheet(isPresented: $viewing) { FileViewer(file: file) }
    .task(id: client.online) {
      guard client.online, image == nil else { return }
      failed = false
      do {
        let result = try await client.receive(file, preview: true)
        let thumb = try await Task.detached { try result.thumbnail() }.value
        try Task.checkCancellation()
        image = thumb
      } catch {
        if !Task.isCancelled { failed = true }
      }
    }
  }
}

struct SentAttachments: View {
  let job: Job
  let files: [Attachment]?
  var compact = true
  @State private var selected: ChatFile?
  var body: some View {
    if let files, !files.isEmpty {
      VStack(alignment: .leading, spacing: 6) {
        ForEach(files.indices, id: \.self) { i in
          let attachment = files[i]
          if let file = ChatFile(job: job, attachment: attachment, index: i) {
            if attachment.image || file.type.conforms(to: .image) {
              InlinePhoto(file: file, compact: compact).id(file.ref)
            } else {
              Button {
                selected = file
              } label: {
                HStack(spacing: 5) {
                  Image(systemName: file.symbol)
                  Text(file.name).lineLimit(1).truncationMode(.middle)
                  Text(attachment.sizeLabel).foregroundStyle(.secondary).fixedSize()
                  Image(systemName: "arrow.down.circle")
                }.frame(minHeight: 36).contentShape(Rectangle())
              }.buttonStyle(.borderless)
            }
          } else {
            Label(attachment.name, systemImage: "doc")
          }
        }
      }.font(.caption)
        .sheet(item: $selected) { FileViewer(file: $0) }
    }
  }
}

struct Prose: View {
  let job: Job
  let text: String
  @State private var selected: ChatFile?

  private struct LinkLabel {
    let label: String
    let file: ChatFile
  }
  private enum Part {
    case text(AttributedString)
    case links([LinkLabel])
    case photo(ChatFile)
  }

  // Preserve Foundation's inline formatting. Image runs need their own view,
  // and local links must never be sent to the device's file URL handler.
  private var parts: [Part] {
    let source =
      text.contains("](")
      ? text.replacingOccurrences(
        of: #"\]\(([^()<>"'\r\n ]+ [^()<>"'\r\n]*\.[a-zA-Z0-9]+)\)"#,
        with: "](<$1>)", options: .regularExpression)
      : text
    let value =
      (try? AttributedString(
        markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
      ?? AttributedString(text)
    guard value.runs.contains(where: { $0.link != nil || $0.imageURL != nil }) else {
      return [.text(value)]
    }
    var output: [Part] = []
    var pending = AttributedString()
    func flush() {
      let chars = pending.characters
      guard let start = chars.firstIndex(where: { !$0.isNewline }),
        let last = chars.lastIndex(where: { !$0.isNewline })
      else {
        pending = AttributedString()
        return
      }
      let piece = AttributedString(pending[start...last])
      pending = AttributedString()
      var links: [LinkLabel] = []
      for run in piece.runs {
        let label = String(piece[run.range].characters)
        if let url = run.link, let file = ChatFile(job: job, url: url) {
          links.append(LinkLabel(label: label, file: file))
        } else if !label.allSatisfy({ $0.isWhitespace || "·|•".contains($0) }) {
          output.append(.text(piece))
          return
        }
      }
      if links.isEmpty { output.append(.text(piece)) } else { output.append(.links(links)) }
    }
    for run in value.runs {
      if let url = run.imageURL, let file = ChatFile(job: job, url: url) {
        flush()
        output.append(.photo(file))
      } else if let url = run.imageURL {
        var label = AttributedString(String(value[run.range].characters))
        label.link = url
        pending.append(label)
      } else {
        let segment = value[run.range]
        // A paragraph of file links uses native buttons with type icons.
        if run.link == nil, segment.characters.contains(where: \.isNewline) {
          var start = segment.startIndex
          for index in segment.characters.indices where segment.characters[index].isNewline {
            pending.append(AttributedString(segment[start..<index]))
            flush()
            start = segment.characters.index(after: index)
          }
          pending.append(AttributedString(segment[start...]))
        } else {
          pending.append(AttributedString(segment))
        }
      }
    }
    flush()
    return output
  }

  var body: some View {
    let content = parts
    VStack(alignment: .leading, spacing: 12) {
      ForEach(content.indices, id: \.self) { i in
        switch content[i] {
        case .photo(let file):
          InlinePhoto(file: file).id(file.ref)
        case .links(let links):
          ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) { buttons(links) }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 4) { buttons(links) }
          }
        case .text(let paragraph):
          Text(paragraph).lineSpacing(5).textSelection(.enabled)
            .environment(
              \.openURL,
              OpenURLAction { url in
                if let file = ChatFile(job: job, url: url) {
                  selected = file
                  return .handled
                }
                return .systemAction
              })
        }
      }
    }.frame(maxWidth: .infinity, alignment: .leading)
      .sheet(item: $selected) { FileViewer(file: $0) }
  }

  private func buttons(_ links: [LinkLabel]) -> some View {
    ForEach(links.indices, id: \.self) { i in
      let link = links[i]
      Button {
        selected = link.file
      } label: {
        HStack(spacing: 5) {
          Image(systemName: link.file.symbol).font(.subheadline)
          Text(link.label)
        }.frame(minHeight: 36).contentShape(Rectangle())
      }.accessibilityLabel(link.label)
    }
  }
}
