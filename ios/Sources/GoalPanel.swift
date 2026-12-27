import SwiftUI

struct GoalPanel: View {
  let plan: ProjectPlan
  let ready: Bool
  let change: (String, [String], String) -> Void
  @State private var editing = false
  @State private var skip = false
  @State private var receipt = ""
  @State private var confirm = false
  @State private var resume = false
  private var current: PlanFeature? { plan.features.first { $0.id == plan.current } }
  private var options: [String] {
    if plan.locked { return plan.sequence ?? [] }
    return plan.features.filter {
      $0.approved == true && $0.delivered != true && $0.decision == "accepted"
    }.map(\.id)
  }
  var body: some View {
    if plan.locked || !options.isEmpty {
      Section("执行计划") {
        if let current {
          VStack(alignment: .leading, spacing: 6) {
            Text(current.title).font(.headline)
            Text(current.goalLabel).foregroundStyle(Color.iris)
            if let tokens = current.tokens {
              Text("\(tokens) tokens · \(current.seconds ?? 0) 秒").font(.caption).foregroundStyle(
                .secondary)
            }
            if let report = current.report { Text(report).font(.footnote).textSelection(.enabled) }
          }
          if let chat = current.chat { NavigationLink("查看执行会话", value: Destination.chat(chat)) }
          if plan.status == "blocked" || plan.status == "verify" {
            recovery(current)
          } else if !options.isEmpty {
            Button(plan.pause == true ? "取消后续暂停" : "本项完成后暂停") { change("pauseNext", [], "") }
              .disabled(!ready)
          }
        }
        if plan.status == "paused" {
          Button("继续后续任务") { change("continue", [], "") }.disabled(!ready)
        }
        if !options.isEmpty {
          Button(plan.locked ? "调整后续顺序（\(options.count)）" : "选择并排序已通过的设计（\(options.count)）") {
            editing = true
          }
          .disabled(!ready)
          .sheet(isPresented: $editing) {
            ExecutionOrder(plan: plan, ids: options, ready: ready) { ids in
              editing = false
              change(plan.locked ? "reorder" : "start", ids, "")
            }
          }
        }
      }
    }
    let shipped = plan.features.filter { $0.delivered == true }
    if !shipped.isEmpty {
      Section("交付报告（\(shipped.count)）") {
        ForEach(shipped) { f in
          DisclosureGroup(f.title) {
            Text(f.report ?? "已核验").font(.subheadline).textSelection(.enabled)
            if let chat = f.chat { NavigationLink("查看会话", value: Destination.chat(chat)) }
          }
        }
      }
    }
  }

  @ViewBuilder private func recovery(_ f: PlanFeature) -> some View {
    if plan.status == "blocked" {
      Button("核对并恢复原目标") { resume = true }
        .alert("恢复原目标？", isPresented: $resume) {
          Button("取消", role: .cancel) {}
          Button("继续执行") { change("resumeGoal", [f.id], "") }
        } message: {
          Text("请先确认没有其他执行者。主机会查询原目标，内容不符时停止。")
        }
        .disabled(!ready)
    }
    DisclosureGroup("人工核验") {
      TextField("填写提交、验证、构建和发布结果", text: $receipt, axis: .vertical).lineLimit(2...6)
      Button("确认已交付") { confirm = true }
        .disabled(!ready || receipt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .alert("已核实本项实际交付？", isPresented: $confirm) {
          Button("取消", role: .cancel) {}
          Button("通过并继续") {
            change("verify", [f.id], receipt)
            receipt = ""
          }
        } message: {
          Text("会将这条记录写入交付报告，放行后续任务。")
        }
    }
    Button("跳过本项", role: .destructive) { skip = true }
      .disabled(!ready)
      .alert("跳过并继续？", isPresented: $skip) {
        Button("取消", role: .cancel) {}
        Button("跳过", role: .destructive) { change("skip", [f.id], "") }
      } message: {
        Text("不会撤销已有改动。有依赖冲突时，剩余提案将退回待办。")
      }
  }
}

private struct ExecutionOrder: View {
  let plan: ProjectPlan
  @State var ids: [String]
  let ready: Bool
  let submit: ([String]) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var version: Int?
  @State private var confirm = false
  var body: some View {
    NavigationStack {
      List {
        Section {
          ForEach(ids, id: \.self) { id in
            if let f = plan.features.first(where: { $0.id == id }) {
              VStack(alignment: .leading, spacing: 6) {
                Text(f.title).font(.headline)
                Text(f.designs?.last?.criteria ?? "").font(.footnote).foregroundStyle(.secondary)
                if let deps = f.designs?.last?.requires, !deps.isEmpty {
                  Text(
                    "依赖 · "
                      + plan.features.filter { deps.contains($0.id) }.map(\.title).joined(
                        separator: "、")
                  ).font(.caption)
                }
              }.padding(.vertical, 4)
            }
          }.onMove { from, to in ids.move(fromOffsets: from, toOffset: to) }
            .onDelete { offsets in ids.remove(atOffsets: offsets) }
        } footer: {
          Text("拖动排序，移除的提案保留在待办。每项使用独立会话，按顺序执行，依赖或核验未通过时停止。")
        }
        if let goal = plan.template?.goal, !goal.isEmpty {
          Section("模板中的执行要求") { Text(goal).font(.subheadline) }
        }
        if version != plan.version { Text("计划已变更，请关闭后重新核对。").foregroundStyle(Color.warningText) }
      }
      .environment(\.editMode, .constant(.active))
      .navigationTitle("执行顺序").navigationBarTitleDisplayMode(.inline)
      .onAppear { if version == nil { version = plan.version } }
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
      .safeAreaInset(edge: .bottom) {
        Button(plan.locked ? "保存顺序" : "开始执行 /goal（\(ids.count)）") {
          if plan.locked { submit(ids) } else { confirm = true }
        }.buttonStyle(.borderedProminent).controlSize(.large)
          .disabled(!ready || version != plan.version || (!plan.locked && ids.isEmpty))
          .padding()
      }
      .alert("批准执行这 \(ids.count) 项任务？", isPresented: $confirm) {
        Button("取消", role: .cancel) {}
        Button("批准并执行") { if version == plan.version && ready { submit(ids) } }
      } message: {
        Text("将在 Mac 上修改项目，每项单独验证、Git 提交、构建和部署。核验通过后自动开始下一项，即使手机离线也会继续。")
      }
    }
  }
}
