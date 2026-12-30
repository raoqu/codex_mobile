import Foundation

func checkCachePlan() throws {
  func chat(_ number: Int, active: Bool = false) -> Chat {
    let id = String(number)
    return Chat(
      id: id, project: "p", title: id, mode: "parallel", last: "", thread: nil, desktop: nil,
      readOnly: nil, busy: nil, pinned: nil,
      completion: active ? nil : Completion(id: "t" + id, at: Int64(100 - number)), running: active,
      waiting: 0, compactions: 0, used: 0, window: 0)
  }
  let chats = (0..<40).reversed().map { chat($0) } + [chat(40, active: true)]
  var visits = ChatVisits()
  for i in 20...30 { visits.open(String(i)) }
  visits.open("")
  visits.open("25")
  precondition(visits.ids.first == "25" && !visits.ids.contains("20"))
  precondition(visits == ChatVisits(saved: visits.ids))
  let plan = CachePlan(chats: chats, visits: visits)
  precondition(plan.files.pdfs == Set((0..<20).map(String.init)))
  precondition(plan.files.images == plan.files.pdfs.union((21...30).map(String.init)))
  precondition(plan.pages.count == 30 && !plan.files.pdfs.contains("25"))
  visits.open("3")
  let duplicate = CachePlan(chats: chats, visits: visits)
  precondition(duplicate.files.images.count == 29 && duplicate.files.pdfs.count == 20)
  precondition(duplicate.pages.contains(where: { $0.chat == "40" && $0.active }))
  visits.retain(["25", "30"])
  precondition(visits.ids == ["25", "30"])
  precondition(ChatVisits.key("a") != ChatVisits.key("b"))

  let raw = #"""
    {"id":"job","chat":"x","prompt":"![ignored](prompt.png)","created":0,"status":"completed","compact":false,
     "attachments":[{"image":true,"name":"sent.jpg","ref":"one","size":12},
       {"image":false,"name":"user.pdf","ref":"two","size":12},
       {"image":false,"name":"clip.mp4","ref":"three","size":12}],
     "items":[{"kind":"steer","text":"note","id":"s","attachments":[{"name":"extra.HEIC","image":false,"size":12,"batch":"b"}]},
       {"kind":"message","id":"ignored","text":"![intermediate](work.png)"},
       {"kind":"image","id":"i","text":"","attachments":[{"name":"native.png","image":true,"size":12,"ref":"generated"}]}]}
    """#
  var job = try JSONDecoder().decode(Job.self, from: Data(raw.utf8))
  job.summary = """
    ![输出](< /tmp/输出 图.png >) [重复](< /tmp/输出 图.png >)
    [图像](chart.JPG) [视频](clip.mp4) [文件](readme.txt) ![外部](https://example.invalid/a.jpg)

    :codex-file-citation{path="/tmp/paper.PDF" purpose="output"}

    | A | B |
    |---|---|
    | ![格子](grid.gif) | [表](report.pdf) |

    `![代码](code.png)`
    """
  let latest = CacheAsset.collect([job], pdfs: true)
  let images: Set<String> = [
    "sent.jpg", "extra.HEIC", "native.png", "输出 图.png", "chart.JPG", "grid.gif",
  ]
  precondition(latest.count == 8, "错误的文件列表 \\(latest.map { $0.file.name })")
  precondition(
    Set(latest.filter { $0.kind == .pdf }.map { $0.file.name }) == ["paper.PDF", "report.pdf"])
  let clicked = CacheAsset.collect([job], pdfs: false)
  precondition(Set(clicked.map { $0.file.name }) == images)
  precondition(clicked.first(where: { $0.file.name == "extra.HEIC" })?.file.ref == "b-0")
  precondition(CacheAsset.collect([job, job], pdfs: true).count == 8)

  var cache = HistoryCache()
  var frame = Snapshot(chats: chats)
  for i in 0...30 {
    frame.selected = String(i)
    frame.jobs = [
      Job(
        id: "job", chat: frame.selected, prompt: "test", status: "completed",
        compact: false, created: 0, turn: "t" + frame.selected, error: nil, writerRetries: nil,
        attachments: nil)
    ]
    cache.receive(frame, limit: i == 0 ? 60 : 20, protecting: ["0"])
  }
  precondition(cache.page("0")?.limit == 60 && cache.page("1") == nil)
  precondition(cache.select("30", in: &frame) == 20 && frame.jobs.first?.prompt == "test")
  frame.selected = "0"
  frame.syncIssue = "failed"
  cache.receive(frame, limit: 60, protecting: [])
  precondition(cache.page("0")?.jobs.first?.chat == "0")
}
try checkCachePlan()
print("按会话缓存、最近 20 / 点击 10 去重、结论与用户图片、PDF、视频排除和静默消息 LRU 检查通过")
