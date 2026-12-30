import SwiftUI

struct ReplyCard: View {
  let prompt: ReplyPrompt
  let job: Job
  let enabled: Bool
  @Binding var sending: Bool
  @Binding var following: Bool
  @EnvironmentObject private var client: Client
  @State private var selected: [String: String] = [:]
  @State private var drafts: [String: String] = [:]
  @State private var requestID = UUID().uuidString
  @State private var submitted = false
  @State private var questionsHeight: CGFloat?
  @FocusState private var editing: String?

  private var answers: [String: String] {
    var result = selected
    for (id, text) in drafts where selected[id] == nil {
      let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
      if !value.isEmpty { result[id] = value }
    }
    return result
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      ScrollView {
        questions
          .onGeometryChange(for: CGFloat.self) {
            $0.size.height
          } action: {
            questionsHeight = $0
          }
      }
      .frame(maxHeight: questionsHeight)
      .defaultScrollAnchor(editing == prompt.questions.last?.id ? .bottom : nil)
      .scrollBounceBehavior(.basedOnSize)
      .scrollDismissesKeyboard(.interactively)
      Button(action: submit) {
        Label(submitted ? "已回复" : "回复", systemImage: submitted ? "checkmark" : "arrow.up")
          .font(.subheadline.bold()).frame(maxWidth: .infinity, minHeight: 34)
      }
      .buttonStyle(.borderedProminent).tint(Color.iris)
      .disabled(!enabled || answers.count != prompt.questions.count)
      .accessibilityIdentifier("submit-reply")
    }
    .padding(14).background(Color.paper, in: .rect(cornerRadius: 18))
    .disabled(sending || submitted)
    .preference(key: UnsentInput.self, value: !submitted && !answers.isEmpty)
    .onChange(of: answers) { _, _ in requestID = UUID().uuidString }
  }

  private var questions: some View {
    VStack(alignment: .leading, spacing: 16) {
      ForEach(prompt.questions) { question in
        VStack(alignment: .leading, spacing: 10) {
          if let header = question.header, !header.isEmpty {
            Text(header).font(.caption.bold()).foregroundStyle(Color.iris)
          }
          Text(question.question).font(.body.weight(.medium)).fixedSize(
            horizontal: false, vertical: true)
          let options = question.options ?? []
          if !options.isEmpty {
            let compact =
              options.count <= 4
              && options.allSatisfy {
                $0.label.count <= 3 && ($0.description ?? "").isEmpty
              }
            let layout =
              compact ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: 8))
            layout {
              ForEach(options.indices, id: \.self) { i in
                choice(options[i], for: question, compact: compact)
              }
            }
          }
          if options.isEmpty || question.isOther == true {
            TextField(
              options.isEmpty ? "输入回复…" : "或输入其他答案…",
              text: Binding(
                get: { drafts[question.id] ?? "" },
                set: {
                  drafts[question.id] = $0
                  selected[question.id] = nil
                }
              ), axis: .vertical
            )
            .focused($editing, equals: question.id)
            .lineLimit(1...5).padding(.horizontal, 12).frame(minHeight: 44)
            .background(Color.canvas, in: .rect(cornerRadius: 12))
            .accessibilityIdentifier("reply-text-" + question.id)
          }
        }
        if question.id != prompt.questions.last?.id { Divider() }
      }
    }
  }

  private func choice(_ option: InputQuestion.Option, for question: InputQuestion, compact: Bool)
    -> some View
  {
    let chosen = selected[question.id] == option.label
    return Button {
      editing = nil
      selected[question.id] = option.label
      drafts[question.id] = nil
    } label: {
      HStack(spacing: 10) {
        if !compact {
          Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
            .foregroundStyle(chosen ? Color.iris : Color.secondary)
        }
        VStack(alignment: .leading, spacing: 3) {
          Text(option.label).font(.body.weight(.semibold))
          if let description = option.description, !description.isEmpty {
            Text(description).font(.footnote).foregroundStyle(.secondary)
          }
        }.fixedSize(horizontal: false, vertical: true)
      }
      .padding(.horizontal, 10).padding(.vertical, 8)
      .frame(maxWidth: .infinity, minHeight: 44, alignment: compact ? .center : .leading)
      .foregroundStyle(chosen ? Color.iris : Color.primary)
      .background(chosen ? Color.highlight : Color.canvas, in: .rect(cornerRadius: 12))
      .overlay {
        if chosen { RoundedRectangle(cornerRadius: 12).stroke(Color.iris, lineWidth: 1.5) }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain).accessibilityAddTraits(chosen ? .isSelected : [])
    .accessibilityIdentifier("reply-option-" + question.id + "-" + option.label)
  }

  private func submit() {
    let values = answers
    guard enabled, !submitted, !sending, values.count == prompt.questions.count else { return }
    sending = true
    editing = nil
    following = true
    Task {
      defer { sending = false }
      do {
        if prompt.native {
          try await client.answer(prompt.id, in: job, answers: values)
        } else {
          let live = job.status == "running"
          try await client.perform(
            live ? "steer" : "enqueue", chat: job.chat, job: live ? job.id : "",
            text: prompt.replyText(values), id: requestID)
        }
        submitted = true
      } catch is CancellationError {
      } catch {
        client.alert = error.localizedDescription
      }
    }
  }
}
