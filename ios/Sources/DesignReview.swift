import SwiftUI

struct DesignReview: View {
  let item: PlanFeature
  let features: [PlanFeature]
  let ready: Bool
  let change: (String, String) -> Void
  @State private var feedback = ""
  @State private var criteria = ""
  @State private var screen = 0
  @State private var showHistory = false
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Divider()
      if let history = item.designs, let design = history.last {
        HStack {
          Text("设计 · 第 \(history.count) 版").font(.headline)
          Spacer()
          Text(item.stale == true ? "要求已变更" : item.approved == true ? "已通过" : "待确认").font(.caption)
            .foregroundStyle(Color.iris)
        }
        content(design)
        if history.count > 1 {
          DisclosureGroup("查看历史版本", isExpanded: $showHistory) {
            ForEach(history.indices.dropLast().reversed(), id: \.self) { index in
              DisclosureGroup("第 \(index+1) 版") { content(history[index]) }
            }
          }
        }
        if item.stale != true {
          Text("验收条件").font(.subheadline.bold())
          TextField("请输入验收条件", text: $criteria, axis: .vertical).lineLimit(2...8).textFieldStyle(
            .roundedBorder)
          if criteria != design.criteria {
            Button("保存为新版本") { change("revise", criteria) }.disabled(
              !ready || criteria.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || criteria.utf8.count > 8192)
          } else if item.approved == true {
            Button("撤回通过") { change("hold", "") }.disabled(!ready)
          } else {
            Button("通过设计") { change("approve", "") }.buttonStyle(.borderedProminent).disabled(
              !ready)
          }
        }
      }
      if let discussion = item.discussion {
        ForEach(discussion.indices, id: \.self) { i in
          line(discussion[i].question, discussion[i].answer)
        }
      }
      TextField("讨论问题或新的设计要求", text: $feedback, axis: .vertical)
        .lineLimit(1...6).textFieldStyle(.roundedBorder)
      HStack(spacing: 16) {
        Button("与 AI 讨论") { change("discuss", feedback) }
          .disabled(feedback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        if item.decision == "accepted" {
          Button(item.designs?.last == nil ? "生成设计" : "重新设计") {
            change("design", feedback)
          }
        }
      }.disabled(!ready || feedback.utf8.count > 8192)
    }
    .onChange(of: item.designs?.count, initial: true) {
      criteria = item.designs?.last?.criteria ?? ""
      screen = 0
    }
  }
  private func line(_ name: String, _ value: String) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(name).font(.caption).foregroundStyle(.secondary)
      Text(value).font(.subheadline).textSelection(.enabled)
    }
  }
  private func content(_ d: FeatureDesign) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      line("场景", d.scenario)
      line("范围", d.scope)
      line("本次不含", d.excluded)
      line("交互流程", d.interaction)
      if !d.screens.isEmpty {
        let index = d.screens.indices.contains(screen) ? screen : 0
        let page = d.screens[index]
        VStack(spacing: 12) {
          Text("交互预览 · \(index+1) / \(d.screens.count)").font(.caption).foregroundStyle(.secondary)
          Text(page.title).bold()
          Text(page.body).font(.subheadline)
          Button(page.action) { screen = (index + 1) % d.screens.count }.buttonStyle(.bordered)
        }.multilineTextAlignment(.center).padding().frame(maxWidth: .infinity).background(
          Color.canvas, in: .rect(cornerRadius: 16))
      }
      line("边界情况", d.edgeCases)
      line("技术方案", d.implementation)
      if !d.requires.isEmpty {
        line(
          "前置功能", features.filter { d.requires.contains($0.id) }.map(\.title).joined(separator: "、")
        )
      }
      line("验收标准", d.criteria)
    }
  }
}
