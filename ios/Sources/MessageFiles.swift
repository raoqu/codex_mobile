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

// Desktop file mentions are descriptive. Authorization still comes only
// from a real attachment or a file link in the assistant's response.
struct PromptText: View {
  let job: Job
  var steer: Item?

  var body: some View {
    let text = steer?.text ?? job.prompt
    let prefix = steer == nil ? "" : "引导 · "
    let attachments = steer == nil ? job.attachments : steer?.attachments
    if job.id.hasPrefix("desktop-"),
      let prompt = DesktopPrompt(text, imageCount: attachments?.filter(\.image).count ?? 0)
    {
      VStack(alignment: .leading, spacing: 8) {
        ForEach(prompt.files.indices, id: \.self) { index in
          let path = prompt.files[index]
          let name = (path as NSString).lastPathComponent
          Label(name, systemImage: ChatFile.symbol(for: name))
            .lineLimit(2).truncationMode(.middle)
            .font(.subheadline.weight(.medium)).foregroundStyle(Color.iris)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(Color.paper.opacity(0.8), in: .rect(cornerRadius: 10))
            .contextMenu {
              Button("复制文件路径", systemImage: "doc.on.doc") { UIPasteboard.general.string = path }
            }
        }
        Text(prefix + prompt.request).textSelection(.enabled)
      }
    } else if !text.isEmpty {
      Text(prefix + text).textSelection(.enabled)
    }
  }
}

struct Prose: View {
  let job: Job
  let text: String
  var streaming = false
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
  private func parts(_ value: AttributedString) -> [Part] {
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
    let blocks = MessageBlock.parse(text, streaming: streaming)
    VStack(alignment: .leading, spacing: 12) {
      ForEach(blocks.indices, id: \.self) { i in
        let block = blocks[i]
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
    }.frame(maxWidth: .infinity, alignment: .leading)
      .environment(
        \.openURL,
        OpenURLAction { url in
          if let file = ChatFile(job: job, url: url) {
            selected = file
            return .handled
          }
          return .systemAction
        }
      )
      .sheet(item: $selected) { FileViewer(file: $0) }
  }

  @ViewBuilder private func content(_ content: MessageBlock.Content) -> some View {
    switch content {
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
      }.background(Color.paper, in: .rect(cornerRadius: 12))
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
                  return max(columnWidth, width / CGFloat(count))
                }
            }
          }
          .background(row.index == 0 ? Color.highlight : Color.paper)
        }
      }
    }
    .clipShape(shape)
    .overlay(shape.strokeBorder(.secondary.opacity(0.18)))
  }

  private func inline(_ value: AttributedString) -> some View {
    let content = parts(value)
    return VStack(alignment: .leading, spacing: 8) {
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
          Text(paragraph).lineSpacing(4).textSelection(.enabled)
        }
      }
    }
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
