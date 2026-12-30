import SwiftUI
import UniformTypeIdentifiers

struct InlinePhoto: View {
  let file: ChatFile
  var compact = false
  @EnvironmentObject private var client: Client
  @State private var image: UIImage?
  @State private var failed = false
  @State private var progress = FileProgress("正在读取缩略图")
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
              FileProgress.Bar(step: progress, compact: true).padding(.horizontal, 12).frame(
                maxWidth: 210)
            }
          }.frame(maxWidth: compact ? 88 : 480).frame(height: compact ? 88 : 180)
        }
      }.clipShape(.rect(cornerRadius: compact ? 10 : 16)).contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("查看 " + file.name)
    .accessibilityValue(image != nil ? "缩略图已加载" : (failed ? "缩略图不可用" : "正在加载"))
    .fullScreenCover(isPresented: $viewing) { FileViewer(file: file, image: true) }
    .task(id: client.online) {
      guard image == nil else { return }
      failed = false
      do {
        let result = try await client.receive(file, preview: true) { progress = $0 }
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
      WrappingLayout {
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
    let prefix = AttributedString(steer == nil ? "" : "引导 · ")
    let attachments = steer == nil ? job.attachments : steer?.attachments
    if job.id.hasPrefix("desktop-"),
      let prompt = DesktopPrompt(text, imageCount: attachments?.filter(\.image).count ?? 0)
    {
      VStack(alignment: .leading, spacing: 8) {
        if !prompt.files.isEmpty {
          WrappingLayout {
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
          }
        }
        Text(prefix + InlineSyntax.prompt(prompt.request)).textSelection(.enabled)
      }
    } else if !text.isEmpty {
      Text(prefix + InlineSyntax.prompt(text)).textSelection(.enabled)
    }
  }
}

struct Prose: View {
  let job: Job
  let text: String
  var streaming = false
  @State private var selected: ChatFile?

  @State private var photo: ChatFile?

  private func open(_ file: ChatFile) {
    if file.type.conforms(to: .image) {
      photo = file
    } else {
      selected = file
    }
  }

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
        if case .visualization(let spec?) = blocks[i].content {
          let file = ChatFile(job: job, visualization: spec)
          VisualizationView(spec: spec, file: file).id(file.ref)
        } else {
          MarkdownBlockView(block: blocks[i], inline: inline)
        }
      }
    }.frame(maxWidth: .infinity, alignment: .leading)
      .environment(
        \.openURL,
        OpenURLAction { url in
          if let file = ChatFile(job: job, url: url) {
            open(file)
            return .handled
          }
          return .systemAction
        }
      )
      .sheet(item: $selected) { FileViewer(file: $0) }
      .fullScreenCover(item: $photo) { FileViewer(file: $0, image: true) }
  }

  private func inline(_ value: AttributedString) -> some View {
    let content = parts(value)
    return VStack(alignment: .leading, spacing: 8) {
      ForEach(content.indices, id: \.self) { i in
        switch content[i] {
        case .photo(let file):
          InlinePhoto(file: file).id(file.ref)
        case .links(let links):
          WrappingLayout(spacing: 12) { buttons(links) }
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
        open(link.file)
      } label: {
        HStack(spacing: 5) {
          Image(systemName: link.file.symbol).font(.subheadline)
          Text(link.label)
        }.frame(minHeight: 36).contentShape(Rectangle())
      }.accessibilityLabel(link.label)
    }
  }
}
