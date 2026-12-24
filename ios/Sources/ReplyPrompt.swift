import Foundation

// Only the current conversation offers controls. History and replay always
// render the original, immutable messages.
struct ReplyPrompt: Hashable {
  let id: String
  let questions: [InputQuestion]
  let native: Bool
  let replacesMessage: Bool

  init?(_ job: Job) {
    guard !job.compact, job.status == "running" || job.status == "completed",
      let items = job.items
    else { return nil }
    if job.status == "running",
      let pending = items.first(where: { $0.kind == "question" && $0.status == "pending" }),
      let questions = pending.questions, !questions.isEmpty
    {
      id = pending.id
      self.questions = questions
      native = true
      replacesMessage = true
      return
    }
    // Progress can continue after an async question. Keep it at the
    // bottom until the user replies or the turn produces a final answer.
    let recent = items.reversed().prefix { $0.kind != "steer" && $0.kind != "question" }
    let pending = recent.first { $0.questions?.isEmpty == false }
    guard let item = pending ?? recent.first(where: { $0.kind == "message" }),
      job.status == "running" || job.summary == item.text
    else { return nil }
    id = item.id
    native = false
    if let questions = item.questions, !questions.isEmpty {
      self.questions = questions
      let rendered = questions.map { question in
        ([question.question] + (question.options ?? []).map { "- " + $0.label })
          .joined(separator: "\n")
      }.joined(separator: "\n\n")
      let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
      replacesMessage = text == rendered || (questions.count == 1 && text == questions[0].question)
    } else {
      guard let question = Self.choiceList(item.text) else { return nil }
      questions = [question]
      replacesMessage = true
    }
  }

  func replyText(_ answers: [String: String]) -> String {
    questions.map { question in
      let value = answers[question.id] ?? ""
      return questions.count == 1 ? value : "\(question.question)\n\(value)"
    }.joined(separator: "\n\n")
  }

  // Legacy hosts only sent the visible Markdown. Require an explicit
  // invitation to choose followed by a short, flat list of plain labels.
  static func choiceList(_ text: String) -> InputQuestion? {
    guard text.utf8.count <= 1800, text.contains("\n"),
      !text.contains("`"), !text.contains("](")
    else { return nil }
    let lines = text.split(whereSeparator: \.isNewline).map(String.init)
      .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    guard (3...7).contains(lines.count), let prompt = lines.first,
      ["请选择", "选一个", "选一项", "选哪个", "你选", "choose ", "select ", "pick "].contains(where: {
        prompt.localizedCaseInsensitiveContains($0)
      })
    else { return nil }
    var labels: [String] = []
    for line in lines.dropFirst() {
      guard
        let marker = line.range(
          of: #"^(?:[-*+•]|[1-9][.)、])\s+"#, options: .regularExpression)
      else { return nil }
      let label = line[marker.upperBound...].trimmingCharacters(in: .whitespaces)
      guard (1...60).contains(label.count), !labels.contains(label),
        !label.contains("**"), !label.hasPrefix("["), !label.contains("://")
      else { return nil }
      labels.append(label)
    }
    return InputQuestion(
      id: "choice", question: prompt, options: labels.map { .init(label: $0) }, isOther: true)
  }
}
