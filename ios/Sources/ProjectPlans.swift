import CryptoKit
import SwiftUI

extension Client {
  fileprivate func canManagePlan(in project: Project?) -> Bool {
    guard online, !replaying, let project, project.readOnly != true else { return false }
    return project.desktop != true || data.syncIssue == nil
  }
}

struct PlanRow: View {
  let plan: PlanSummary
  let project: Project?
  var inSessions = false
  @EnvironmentObject private var client: Client
  @State private var confirming: PlanSummary?
  @State private var busy = false

  private var canCancel: Bool {
    (plan.planningVersion ?? 0) >= 7 && !busy && client.canManagePlan(in: project)
  }

  var body: some View {
    let title = inSessions ? project?.name ?? plan.title : plan.title
    NavigationLink(value: Destination.plan(plan.id)) {
      HStack(spacing: 12) {
        Image(systemName: plan.needsReview ? "checklist" : "doc.text").foregroundStyle(Color.iris)
        VStack(alignment: .leading, spacing: 4) {
          Text(title).font(.headline)
          Text(plan.subtitle).font(.subheadline).foregroundStyle(.secondary)
          if !plan.decisions.isEmpty {
            Text(plan.decisions).font(.caption).foregroundStyle(Color.iris)
          }
        }
        Spacer()
        if busy {
          ProgressView().accessibilityLabel("正在取消计划")
        } else {
          Text(
            Date(timeIntervalSince1970: TimeInterval(plan.created)),
            format: .dateTime.month().day().hour().minute()
          ).font(.caption).foregroundStyle(.secondary)
        }
      }.padding(.vertical, 4)
    }
    .accessibilityIdentifier("plan-" + plan.id)
    .background {
      if inSessions && canCancel { PlanSwipePriority() }
    }
    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
      if canCancel {
        Button("取消", systemImage: "trash") { confirming = plan }
          .tint(.red).accessibilityHint("取消并清除这份计划")
      }
    }
    .alert(
      "取消并清除计划？",
      isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
      presenting: confirming
    ) { target in
      Button("保留", role: .cancel) {}
      Button("取消并清除", role: .destructive) { cancel(target) }
    } message: { target in
      let created = Date(timeIntervalSince1970: TimeInterval(target.created))
      Text(
        "\(project?.name ?? title) · \(target.title)\n\(created.formatted(date: .abbreviated, time: .shortened))\n\n将停止这份计划的任务，永久清除全部提案、设计和报告。已有会话、项目改动和定期体检设置会保留。"
      )
    }
  }

  private func cancel(_ target: PlanSummary) {
    guard canCancel, target == plan else {
      client.alert = "计划或连接状态已变化，请刷新后重试。"
      return
    }
    busy = true
    Task {
      defer { busy = false }
      do {
        try await client.planAction(
          "cancel", project: target.project, id: target.id, version: target.version)
      } catch { client.alert = error.localizedDescription }
    }
  }
}

// Let the list reveal its native actions before the enclosing tab pager
// can change pages. Only a single leftward drag inside this row takes priority.
private struct PlanSwipePriority: UIViewRepresentable {
  func makeUIView(context: Context) -> Marker { Marker() }
  func updateUIView(_ view: Marker, context: Context) {}

  final class Marker: UIView, UIGestureRecognizerDelegate {
    private lazy var pan = UIPanGestureRecognizer()

    override func didMoveToWindow() {
      super.didMoveToWindow()
      pan.view?.removeGestureRecognizer(pan)
      guard window != nil else { return }
      isUserInteractionEnabled = false
      var parent = superview
      while let view = parent, !(view is UIScrollView) { parent = view.superview }
      pan.delegate = self
      pan.maximumNumberOfTouches = 1
      pan.cancelsTouchesInView = false
      parent?.addGestureRecognizer(pan)
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
      let y = touch.location(in: self).y
      return bounds.minY <= y && y < bounds.maxY
    }

    override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
      let velocity = pan.velocity(in: self)
      return -velocity.x > abs(velocity.y)
    }

    func gestureRecognizer(
      _ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer
    ) -> Bool {
      guard let scroll = other.view as? UIScrollView else { return false }
      return scroll.isPagingEnabled && other === scroll.panGestureRecognizer
    }

    func gestureRecognizer(
      _ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
      other.view === gesture.view
    }
  }
}

struct ProjectPlans: View {
  let id: String
  let open: (String) -> Void
  @EnvironmentObject private var client: Client
  @State private var creating = false
  @State private var scheduling = false
  var body: some View {
    let items = (client.data.plans ?? []).filter { $0.project == id }
    let project = client.data.projects.first { $0.id == id }
    List {
      if let project {
        Section {
          Button("项目体检", systemImage: "sparkle.magnifyingglass") { creating = true }
            .disabled(!client.online || project.readOnly == true || client.data.plans == nil)
          if let reviews = client.data.reviews {
            let existing = reviews.first { $0.project == id }
            Button("定期体检", systemImage: "calendar.badge.clock") { scheduling = true }
              .disabled(!client.online || (project.readOnly == true && existing == nil))
            if let existing {
              LabeledContent("下次体检") {
                Text(existing.nextDate, format: .dateTime.month().day().hour().minute())
              }.font(.footnote).foregroundStyle(.secondary)
            }
          }
        } header: {
          Text(project.name).textCase(nil)
        } footer: {
          if client.data.plans == nil {
            Text("项目计划需要 1.56 或更高版本的主机。")
          } else {
            Text("只读分析项目，生成可评审的提案。")
          }
        }
        if !items.isEmpty {
          Section("历史计划") {
            ForEach(items.reversed()) { plan in PlanRow(plan: plan, project: project) }
          }
        }
      } else {
        Text("项目不可用")
      }
    }
    .sheet(isPresented: $scheduling) {
      NavigationStack {
        PlanStart(project: id, scheduling: true) { _ in scheduling = false }
          .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("取消") { scheduling = false } }
          }
      }
    }
    .sheet(isPresented: $creating) {
      NavigationStack {
        PlanStart(project: id) { result in
          creating = false
          open(result)
        }.toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("取消") { creating = false } }
        }
      }
    }
    .navigationTitle("项目计划").navigationBarTitleDisplayMode(.inline)
    .refreshable { await client.refresh() }
  }
}

struct PlanStart: View {
  let project: String
  var scheduling = false
  let open: (String) -> Void
  @EnvironmentObject private var client: Client
  @State private var template: ReviewTemplate?
  @State private var previous: ReviewSchedule?
  @State private var loaded = false
  @State private var days = 7
  @State private var focus = ""
  @State private var limit = 5
  @State private var incremental = false
  @State private var showingHelp = false
  @State private var key = UUID().uuidString
  @State private var busy = false
  @State private var error: String?
  private var templateScope: TemplateScope? {
    guard client.data.reviews != nil, let pin = client.pair?.pin,
      let target = client.data.projects.first(where: { $0.id == project })
    else { return nil }
    return TemplateScope(pin: pin, project: project, name: target.name)
  }
  private var baseline: String? {
    var scope = focus.trimmingCharacters(in: .whitespacesAndNewlines)
    if let template, !template.review.isEmpty { scope += "\0" + template.review }
    let hash = SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
    return client.data.plans?.last(where: {
      $0.project == project && $0.scanFocus == hash && $0.head != nil && $0.status != "scan"
        && $0.status != "failed"
    })?.head
  }
  var body: some View {
    Form {
      if scheduling, let previous {
        Section("已开启") {
          LabeledContent("下次体检") {
            Text(previous.nextDate, format: .dateTime.month().day().hour().minute())
          }
          Button("关闭定期体检", role: .destructive) { submit("unschedule") }
        }
      }
      Section("分析范围") {
        LabeledContent("项目", value: client.data.projects.first { $0.id == project }?.name ?? "不可用")
        TextField("整个项目，也可指定模块或场景", text: $focus, axis: .vertical).lineLimit(2...5)
        if !scheduling, let baseline {
          Toggle("增量体检", isOn: $incremental)
          if incremental {
            Text("仅检查 " + String(baseline.prefix(8)) + " 之后的提交。没有新提交时跳过模型请求。").font(.footnote)
              .foregroundStyle(.secondary)
          }
        }
        Stepper("最多 \(limit) 条提案", value: $limit, in: 1...10)
      }
      if let templateScope {
        ReviewTemplatePicker(scope: templateScope, template: $template)
      }
      if scheduling {
        recurrence
      } else {
        Section {
          Label("只读检查文档、代码与测试", systemImage: "eye")
          Label("按价值、影响范围和成本排序", systemImage: "list.number")
          Label("由你选择采纳的提案", systemImage: "checklist")
        } footer: {
          Text("分析会使用模型额度。不会修改项目或自动启动实现。")
        }
      }
      if let error { Text(error).foregroundStyle(Color.errorText) }
      Button(scheduling ? (previous == nil ? "开启定期体检" : "更新定期体检") : "开始体检") {
        submit(scheduling ? "schedule" : "scan")
      }
      .disabled(
        focus.utf8.count > 8192 || client.data.projects.first { $0.id == project }?.readOnly == true
          || (incremental && baseline == nil))
    }.disabled(busy || !client.online || client.replaying)
      .navigationTitle(scheduling ? "定期体检" : "项目体检").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button(scheduling ? "定期体检说明" : "项目体检说明", systemImage: "questionmark.circle") {
            showingHelp = true
          }.labelStyle(.iconOnly)
        }
      }
      .sheet(isPresented: $showingHelp) {
        PlanHelp(scheduling: scheduling, supportsTemplates: client.data.reviews != nil)
      }
      .onAppear {
        guard !loaded else { return }
        loaded = true
        if scheduling, let item = client.data.reviews?.first(where: { $0.project == project }) {
          previous = item
          days = item.days
          focus = item.focus
          limit = item.limit
          template = item.template
        } else if let templateScope {
          template = TemplateLibrary<ReviewTemplate>(scope: templateScope).preferredReview
        }
      }
      .onChange(of: template) {
        incremental = false
        key = UUID().uuidString
      }
      .onChange(of: incremental) { key = UUID().uuidString }
      .onChange(of: focus) {
        incremental = false
        key = UUID().uuidString
      }
      .onChange(of: limit) { key = UUID().uuidString }
      .onChange(of: days) { key = UUID().uuidString }
  }
  private var recurrence: some View {
    Section {
      Picker("检查间隔", selection: $days) {
        Text("每天").tag(1)
        Text("每周").tag(7)
        Text("每 30 天").tag(30)
      }.pickerStyle(.segmented)
    } header: {
      Text("检查间隔")
    } footer: {
      Text("从保存时起按间隔运行。Mac 在线且项目空闲时只读体检，错过多次只补一次。没有基线时完整检查，之后按提交增量检查。可能消耗模型额度，结果留在项目计划中等你评审。")
    }
  }
  private func submit(_ kind: String) {
    busy = true
    error = nil
    Task {
      defer { busy = false }
      do {
        let id = try await client.planAction(
          kind, project: project, id: key, text: focus, limit: limit,
          base: incremental ? baseline ?? "" : "", template: template, days: scheduling ? days : 0,
          previous: previous?.id ?? "")
        open(id)
      } catch { self.error = error.localizedDescription }
    }
  }
}

struct PlanDetail: View {
  let id: String
  @EnvironmentObject private var client: Client
  @State private var detail: ProjectPlan?
  @State private var selected = Set<String>()
  @State private var expanded: String?
  @State private var editing: PlanFeature?
  @State private var note = ""
  @State private var editVersion: Int?
  @State private var busy = false
  @State private var error: String?
  @State private var reload = 0
  private var summary: PlanSummary? { client.data.plans?.first { $0.id == id } }
  private var ready: Bool {
    guard let summary, let detail, summary.version == detail.version, !busy else { return false }
    return client.canManagePlan(in: client.data.projects.first { $0.id == summary.project })
  }
  var body: some View {
    List {
      if let error {
        Section {
          Text(error).foregroundStyle(Color.errorText)
          Button("重新载入") { reload += 1 }
        }
      }
      if !client.online { Label("离线 · 等待主机同步", systemImage: "wifi.slash") }
      if let plan = detail, let summary {
        Section {
          Text(plan.focus.isEmpty ? "整个项目" : plan.focus).font(.headline)
          if let template = plan.template { ReviewTemplateDetail(template: template) }
          if let head = summary.head {
            Text((summary.base.map { String($0.prefix(8)) + " → " } ?? "") + String(head.prefix(8)))
              .font(.footnote.monospaced()).foregroundStyle(.secondary)
          }
          if let filtered = summary.filtered {
            Text("已过滤历史重复提案 " + String(filtered) + " 项").font(.footnote)
          }
          if let message = plan.error { Text(message).foregroundStyle(Color.errorText) }
          if plan.task != nil {
            HStack {
              ProgressView()
              Text(summary.subtitle)
              Spacer()
              Button("停止") { change("stop") }.disabled(!ready)
            }
          } else if plan.status == "failed" {
            Button("重新体检") { change("retryScan") }.disabled(!ready)
          } else if plan.features.isEmpty {
            Text(summary.base != nil && summary.head == summary.base ? "没有新提交，本次未调用模型" : "没有新的提案")
              .foregroundStyle(.secondary)
          }
        } header: {
          Text(client.data.projects.first { $0.id == plan.project }?.name ?? summary.title)
            .textCase(nil)
        }
        if (summary.planningVersion ?? 0) >= 4 {
          GoalPanel(plan: plan, ready: ready && plan.task == nil) { kind, ids, text in
            change(kind, ids: ids, text: text)
          }
        }
        if !plan.locked && (summary.planningVersion ?? 0) >= 3 {
          let missing = plan.features.filter {
            $0.decision == "accepted" && ($0.designs == nil || $0.stale == true)
          }
          if !missing.isEmpty {
            Section {
              Button("为待办生成设计（\(missing.count)）") { change("design", ids: missing.map(\.id)) }
                .disabled(!ready || plan.task != nil)
            } footer: {
              Text("每项单独生成，只读分析。通过设计后仍需批准执行。")
            }
          }
        }
        if !plan.locked { proposals(plan) }
      } else if error == nil {
        if client.online && summary == nil {
          Text(detail == nil ? "正在同步计划，或项目已不可用" : "计划已清除或项目已不可用")
        } else {
          ProgressView("载入计划")
        }
      }
    }
    .navigationTitle(summary?.title ?? "项目计划").navigationBarTitleDisplayMode(.inline)
    .task(id: "\(summary?.version ?? 0)-\(client.online)-\(reload)") { await fetch() }
    .refreshable { await fetch() }
    .safeAreaInset(edge: .bottom) {
      if summary != nil && !selected.isEmpty && detail?.locked == false {
        Button("采纳到待办（\(selected.count)）") { change("accepted", ids: Array(selected)) }
          .buttonStyle(.borderedProminent).controlSize(.large).disabled(
            !ready || detail?.task != nil
          )
          .frame(maxWidth: .infinity).padding(10).background(.bar)
      }
    }
    .sheet(item: $editing) { item in
      NavigationStack {
        Form {
          Section(item.title) {
            TextEditor(text: $note).frame(minHeight: 130).accessibilityLabel("补充要求或拒绝原因")
          }
          if let error { Text(error).foregroundStyle(Color.errorText) }
          if editVersion != detail?.version { Text("计划已更新，请重新打开评审意见。") }
          Section {
            Button("保存补充要求") { change("note", ids: [item.id], text: note) }
            Button("拒绝提案", role: .destructive) { change("rejected", ids: [item.id], text: note) }
          }.disabled(!ready || editVersion != detail?.version || note.utf8.count > 8192)
        }
        .navigationTitle("评审意见").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { editing = nil } } }
      }
    }
  }
  private func fetch() async {
    guard client.online, let summary else { return }
    do {
      let next = try await client.fetchPlan(id)
      try Task.checkCancellation()
      guard next.project == summary.project, next.version >= summary.version,
        next.version >= (detail?.version ?? 0)
      else { return }
      detail = next
      selected.formIntersection(next.features.filter { $0.decision == "review" }.map(\.id))
      error = nil
    } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
  }
  private func change(_ kind: String, ids: [String] = [], text: String = "") {
    guard let detail, ready else { return }
    busy = true
    error = nil
    Task {
      defer { busy = false }
      do {
        try await client.planAction(
          kind, project: detail.project, id: id, version: detail.version, ids: ids, text: text)
        editing = nil
        selected.subtract(ids)
        await fetch()
      } catch { self.error = error.localizedDescription }
    }
  }

  @ViewBuilder private func proposals(_ plan: ProjectPlan) -> some View {
    ForEach(["review", "accepted", "later", "rejected"], id: \.self) { state in
      let items = plan.features.filter { $0.decision == state && $0.delivered != true }
      if let first = items.first {
        Section("\(state=="accepted" ? "待办" : first.label)（\(items.count)）") {
          ForEach(items) { item in
            VStack(alignment: .leading, spacing: 10) {
              HStack(alignment: .top, spacing: 8) {
                if state == "review" {
                  Button {
                    if !selected.insert(item.id).inserted { selected.remove(item.id) }
                  } label: {
                    Image(
                      systemName: selected.contains(item.id) ? "checkmark.circle.fill" : "circle"
                    )
                    .font(.title2).frame(width: 44, height: 44)
                  }.accessibilityLabel("选择" + item.title).disabled(!ready)
                }
                Button {
                  expanded = expanded == item.id ? nil : item.id
                } label: {
                  VStack(alignment: .leading, spacing: 5) {
                    HStack {
                      Text(item.title).font(.headline)
                      Spacer()
                      Image(systemName: expanded == item.id ? "chevron.up" : "chevron.down").font(
                        .caption)
                    }
                    if let designs = item.designs {
                      Text(
                        item.stale == true
                          ? "需要重新设计" : item.approved == true ? "设计已通过" : "第 \(designs.count) 版待确认"
                      ).font(.caption).foregroundStyle(Color.iris)
                    }
                    Text(item.value).font(.subheadline).foregroundStyle(.secondary)
                    Text(item.category + " · " + item.effort).font(.caption).foregroundStyle(
                      Color.iris)
                  }.frame(minHeight: 44).contentShape(Rectangle())
                }.foregroundStyle(.primary)
              }
              if expanded == item.id { evidence(item) }
            }.buttonStyle(.borderless).padding(.vertical, 4)
          }
        }
      }
    }
  }
  private func evidence(_ item: PlanFeature) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      field("使用场景", item.problem)
      field("代码依据", item.evidence)
      field("依赖", item.dependencies)
      field("验收条件", item.criteria)
      if let note = item.note { field("评审意见", note) }
      if let detail, (summary?.planningVersion ?? 0) >= 3 {
        DesignReview(item: item, features: detail.features, ready: ready && detail.task == nil) {
          kind, text in change(kind, ids: [item.id], text: text)
        }
        .id(item.id + "-\(detail.version)")
      }
      HStack(spacing: 18) {
        if item.decision != "accepted" { Button("采纳") { change("accepted", ids: [item.id]) } }
        if item.decision != "later" { Button("暂缓") { change("later", ids: [item.id]) } }
        Button("补充或拒绝") {
          note = item.note ?? ""
          editVersion = detail?.version
          editing = item
        }
      }.disabled(!ready || detail?.task != nil).frame(minHeight: 44)
    }
  }
  private func field(_ label: String, _ text: String) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(label).foregroundStyle(.secondary).font(.caption)
      Text(text).font(.subheadline).textSelection(.enabled)
    }
  }
}
