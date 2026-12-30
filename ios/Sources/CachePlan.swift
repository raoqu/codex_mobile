import Foundation
import UniformTypeIdentifiers

// Visits are independent of read markers. Background reads, restoring the
// selected page, and "mark all read" must never displace an actual visit.
struct ChatVisits: Equatable {
  private(set) var ids: [String] = []
  static func key(_ host: String) -> String { "cacheVisits." + host }

  init(saved: [String] = []) {
    for id in saved.prefix(10).reversed() { open(id) }
  }

  mutating func open(_ id: String) {
    guard !id.isEmpty, ids.first != id else { return }
    ids.removeAll { $0 == id }
    ids.insert(id, at: 0)
    if ids.count > 10 { ids.removeLast() }
  }

  mutating func retain(_ visible: Set<String>) {
    ids.removeAll { !visible.contains($0) }
  }
}

struct CachePlan: Equatable {
  struct Page: Equatable {
    let chat: String
    let turn: String?
    let active: Bool
    let waiting: Int
  }

  let pages: [Page]
  let files: ViewedFileCache.Scope

  init(chats: [Chat], visits: ChatVisits) {
    let completed = chats.filter { !$0.active && $0.waiting == 0 && $0.completion != nil }
      .sorted {
        let a = $0.completion?.at ?? 0
        let b = $1.completion?.at ?? 0
        return a == b ? $0.id < $1.id : a > b
      }
    let latest = Array(completed.prefix(20))
    let byID = Dictionary(uniqueKeysWithValues: chats.map { ($0.id, $0) })
    let clicked = visits.ids.compactMap { byID[$0] }
    let pdfs = Set(latest.map(\.id))
    files = ViewedFileCache.Scope(images: pdfs.union(clicked.map(\.id)), pdfs: pdfs)
    var seen = Set<String>()
    let active = chats.filter { $0.active || $0.waiting > 0 }
    pages = Array(
      (latest + clicked + active + completed.dropFirst(20).prefix(10)).compactMap { chat -> Page? in
        guard seen.insert(chat.id).inserted else { return nil }
        return Page(
          chat: chat.id, turn: chat.completion?.id, active: chat.active, waiting: chat.waiting)
      }.prefix(30))
  }
}

struct CacheAsset {
  let file: ChatFile
  let kind: ViewedFileCache.Media

  // Use exactly the Markdown parser, attachment keys, and local URL rules
  // used by the transcript. Never interpret user prose or command output.
  static func collect(_ jobs: [Job], pdfs: Bool) -> [Self] {
    var assets: [Self] = []
    var seen = Set<ViewedFileCache.Key>()
    for job in jobs.reversed() {
      if Task.isCancelled { break }
      func add(_ file: ChatFile, _ kind: ViewedFileCache.Media) {
        guard seen.insert(file.cacheKey(host: "")).inserted else { return }
        assets.append(Self(file: file, kind: kind))
      }
      func images(_ attachments: [Attachment]?) {
        for (i, attachment) in (attachments ?? []).enumerated() {
          if let file = ChatFile(job: job, attachment: attachment, index: i),
            attachment.image || file.type.conforms(to: .image)
          {
            add(file, .image)
          }
        }
      }
      func links(_ text: String) {
        guard text.contains("[") || text.contains(":codex-file-citation") else { return }
        func inline(_ value: AttributedString) {
          for run in value.runs {
            guard let url = run.imageURL ?? run.link, let file = ChatFile(job: job, url: url)
            else { continue }
            if file.type.conforms(to: .image) {
              add(file, .image)
            } else if pdfs && file.type.conforms(to: .pdf) {
              add(file, .pdf)
            }
          }
        }
        for block in MessageBlock.parse(text) {
          switch block.content {
          case .paragraph(let value), .heading(_, let value): inline(value)
          case .table(let table):
            for row in table.rows { for value in row.cells.values { inline(value) } }
          default: break
          }
        }
      }
      if job.status == "completed" {
        if let summary = job.summary { links(summary) }
        for item in job.items ?? [] where item.kind == "image" {
          images(item.attachments)
          links(item.text)
        }
      }
      images(job.attachments)
      for item in job.items ?? [] where item.kind == "steer" { images(item.attachments) }
    }
    return assets
  }
}

extension CacheAsset {
  static func scan(_ jobs: [Job], pdfs: Bool) async -> [Self] {
    collect(jobs, pdfs: pdfs)
  }
}
