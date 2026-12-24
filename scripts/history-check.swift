// Run together with ios/Sources/History.swift, using only synthetic data.
import Foundation

func testHistoryCache() throws {
  var cache = HistoryCache()
  var data = Snapshot()
  let decoder = JSONDecoder()
  for i in 0...30 {
    let chat = try decoder.decode(
      Chat.self,
      from: Data(
        #"""
        {"id":"\#(i)","project":"p","title":"chat","mode":"inherit","last":"","running":false,
         "waiting":0,"compactions":0,"used":0,"window":0}
        """#.utf8))
    data.chats.append(chat)
  }
  func visit(_ i: Int) throws {
    let id = String(i)
    let job = try decoder.decode(
      Job.self,
      from: Data(
        #"""
        {"id":"j","chat":"\#(id)","prompt":"test","status":"running","created":0,"compact":false,
         "items":[{"id":"m","kind":"message","text":"原文"}]}
        """#.utf8))
    data.selected = id
    data.jobs = [job]
    data.order = ["j"]
    data.older = i == 0
    data.indexVersion = "catalog"
    data.versions = ["j": "v" + id]
    cache.update(data, limit: i == 0 ? 60 : 20, indexChanged: true)
  }
  for i in 0..<30 { try visit(i) }
  precondition(cache.select("0", in: &data) == 60)
  try visit(30)
  precondition(cache.select("1", in: &data) == 20)
  precondition(data.jobs.isEmpty && data.order.isEmpty && data.resumeTokens == nil)
  for i in 2...30 {
    _ = cache.select(String(i), in: &data)
    precondition(data.jobs.first?.chat == String(i) && !data.older)
  }
  _ = cache.select("", in: &data)
  precondition(data.jobs.isEmpty)
  precondition(cache.select("0", in: &data) == 60)
  precondition(data.older && data.resumeTokens == "v0" && data.jobs[0].items?[0].text == "原文")

  var update = try decoder.decode(
    Snapshot.self,
    from: Data(
      #"""
      {"selected":"0","projects":[],"chats":[],"reuseIndex":true,"indexVersion":"catalog",
       "older":false,"order":["older","j"],"versions":{"older":"old","j":"new"},
       "jobs":[{"id":"older","chat":"0","prompt":"earlier","status":"completed","created":0,"compact":false}],
       "appends":[{"id":"j","base":"v0","text":"🙂","summaryFromLast":true,
                   "items":[{"id":"t","kind":"tool","text":"Test"}]}]}
      """#.utf8))
  try update.merge(with: data, first: true, resumed: true)
  precondition(update.chats == data.chats && update.jobs.map(\.id) == ["older", "j"])
  precondition(update.jobs[1].items?.count == 2 && update.jobs[1].summary == "原文🙂")
  precondition(update.resumeTokens == "old,new" && !update.older)
  precondition(data.jobs[0].items?[0].text == "原文")
  var next = Snapshot(selected: "0", order: ["j"], reuseIndex: true, indexVersion: "catalog")
  try next.merge(with: update, first: false, resumed: true)
  precondition(next.jobs.count == 1 && next.resumeTokens == "new")
  for invalid in [
    Snapshot(selected: "0", order: ["missing"]),
    Snapshot(selected: "0", order: ["j", "j"], indexVersion: "catalog"),
    Snapshot(selected: "0", order: ["j"], reuseIndex: true, indexVersion: "stale"),
    Snapshot(
      selected: "0", order: ["j"], indexVersion: "catalog", versions: ["j": "v2"],
      appends: [
        JobAppend(id: "j", base: "v0", text: "again", detail: nil, items: nil, summaryFromLast: nil)
      ]),
    Snapshot(selected: "0", order: ["j"]),
    Snapshot(selected: "another"),
  ] {
    var frame = invalid
    do {
      try frame.merge(with: next, first: true, resumed: true)
      preconditionFailure("Accepted an invalid delta")
    } catch HistoryError.invalidDelta {}
  }
  var legacy = Snapshot(jobs: [data.jobs[0]], selected: "0", order: ["j"])
  try legacy.merge(with: next, first: true, resumed: true)
  precondition(legacy.resumeTokens == nil && legacy.jobs == data.jobs)
  data.chats.removeFirst()
  cache.update(data, limit: 60, indexChanged: true)
  _ = cache.select("0", in: &data)
  precondition(data.jobs.isEmpty && data.versions == nil)
}

try testHistoryCache()
print("Swift 会话 LRU、增量合并和失效检查通过")
