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
    let title = inSessions ? project?.name ?? plan.displayTitle : plan.displayTitle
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
        "\(project?.name ?? title) · \(target.displayTitle)\n\(created.formatted(date: .abbreviated, time: .shortened))\n\n将停止这份计划的任务，永久清除全部提案、设计和报告。已有会话、项目改动和定时任务设置会保留。"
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
  let open: (Destination) -> Void
  @EnvironmentObject private var client: Client
  @State private var sheet: Editor?
  // Present from the list, since closing swipe actions can recycle the row.
  @State private var editingTemplate: ReviewTemplate?

  private enum Editor: Identifiable {
    case start(ReviewTemplate?)
    case scheduleReview
    case scheduleTask
    var id: String {
      switch self {
      case .start(let item): "start." + (item?.id ?? "")
      case .scheduleReview: "scheduleReview"
      case .scheduleTask: "scheduleTask"
      }
    }
  }

  var body: some View {
    let items = (client.data.plans ?? []).filter { $0.project == id }
    let project = client.data.projects.first { $0.id == id }
    List {
      if let project {
        let enabled = client.canManagePlan(in: project)
        Section {
          Button("普通任务", systemImage: "text.bubble") { open(.draft(id)) }
            .disabled(!enabled)
          Button("多阶段任务", systemImage: "square.stack.3d.up") { sheet = .start(nil) }
            .foregroundStyle(Color.multiStage)
            .disabled(!enabled || client.data.plans == nil)
        } header: {
          Text(project.name).textCase(nil)
        }
        if let reviews = client.data.reviews {
          let review = reviews.first { $0.project == id }
          let task = client.data.scheduledTasks?.first { $0.project == id }
          Section {
            scheduleButton("定时普通任务", next: task?.nextDate, editor: .scheduleTask)
              .disabled(client.data.scheduledTasks == nil || (!enabled && task == nil))
            scheduleButton("定时多阶段任务", next: review?.nextDate, editor: .scheduleReview)
              .disabled(!enabled && review == nil)
          } header: {
            Text("定时任务 · 项目空闲时运行")
          } footer: {
            if client.data.scheduledTasks == nil {
              Text("定时普通任务需要 1.65 或更高版本的主机。")
            }
          }.disabled(!client.online || client.replaying)
          if let pin = client.pair?.pin, project.readOnly != true {
            ProjectReviewSection(
              scope: .init(pin: pin, project: id, name: project.name), edit: $editingTemplate
            ) {
              sheet = .start($0)
            }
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
    .sheet(item: $editingTemplate) { item in
      if let pin = client.pair?.pin, let project {
        TemplateEditor(
          item: item, library: .init(scope: .init(pin: pin, project: id, name: project.name)))
      }
    }
    .sheet(item: $sheet) { editor in
      NavigationStack {
        Group {
          switch editor {
          case .start(let item):
            PlanStart(project: id, initial: item) { result in
              sheet = nil
              open(.plan(result))
            }
          case .scheduleReview:
            PlanStart(project: id, scheduling: true) { _ in sheet = nil }
          case .scheduleTask:
            ScheduledTaskEditor(project: id) { sheet = nil }
          }
        }.toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("取消") { sheet = nil } }
        }
      }
    }
    .navigationTitle("项目计划").navigationBarTitleDisplayMode(.inline)
    .refreshable { await client.refresh() }
  }

  private func scheduleButton(_ title: String, next: Date?, editor: Editor) -> some View {
    Button {
      sheet = editor
    } label: {
      LabeledContent {
        if let next {
          Text(next, format: .dateTime.month().day().hour().minute())
        } else {
          Text("未开启")
        }
      } label: {
        Label(title, systemImage: "calendar.badge.clock")
      }
    }.accessibilityLabel(title)
  }
}

private struct Recurrence: View {
  @Binding var days: Int

  var body: some View {
    Section {
      Picker("运行间隔", selection: $days) {
        Text("每天").tag(1)
        Text("每周").tag(7)
        Text("每 30 天").tag(30)
      }.pickerStyle(.segmented)
    } header: {
      Text("运行间隔")
    } footer: {
      Text("从保存时起计算。到期后等 Mac 在线、项目空闲时运行。错过多次只补一次。")
    }
  }
}

private struct ScheduledTaskEditor: View {
  let project: String
  let close: () -> Void
  @EnvironmentObject private var client: Client
  @State private var previous: TaskSchedule?
  @State private var loaded = false
  @State private var prompt = ""
  @State private var days = 7
  @State private var busy = false
  @State private var confirming = false
  @State private var error: String?

  private var target: Project? { client.data.projects.first { $0.id == project } }
  private var title: String { previous == nil ? "开启定时普通任务" : "更新定时普通任务" }

  var body: some View {
    Form {
      if let previous {
        Section {
          LabeledContent("下次运行") {
            Text(previous.nextDate, format: .dateTime.month().day().hour().minute())
          }
          Button("关闭定时普通任务", role: .destructive) { submit(stop: true) }
        }
      }
      Section {
        LabeledContent("项目", value: target?.name ?? "不可用")
        if let pin = client.pair?.pin, let target {
          let scope = TemplateScope(pin: pin, project: project, name: target.name)
          let choices = TemplateLibrary<TaskTemplate>(scope: scope).available
          if !choices.isEmpty {
            Menu("从普通任务模板填入", systemImage: "doc.on.doc") {
              ForEach(choices) { item in Button(item.name) { prompt = item.prompt } }
            }
          }
        }
        TextField("任务内容", text: $prompt, axis: .vertical).lineLimit(3...10)
        if prompt.utf8.count > 32768 {
          Text("超出 32768 字节限制").foregroundStyle(Color.errorText)
        }
      } footer: {
        Text("每次新建会话，直接执行上面的内容。任务会使用模型额度，可按主机权限修改文件。")
      }
      Recurrence(days: $days)
      if let error { Text(error).foregroundStyle(Color.errorText) }
      Button(title) { confirming = true }
        .disabled(
          !client.canManagePlan(in: target) || prompt.utf8.count > 32768
            || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
    .disabled(busy || !client.online || client.replaying)
    .navigationTitle("定时普通任务").navigationBarTitleDisplayMode(.inline)
    .alert(title + "？", isPresented: $confirming) {
      Button("取消", role: .cancel) {}
      Button("确认") { submit(stop: false) }
    } message: {
      Text("「\(target?.name ?? "")」每 \(days) 天空闲时自动执行，可能修改项目。")
    }
    .onAppear {
      guard !loaded else { return }
      loaded = true
      previous = client.data.scheduledTasks?.first { $0.project == project }
      if let previous {
        prompt = previous.prompt
        days = previous.days
      }
    }
  }

  private func submit(stop: Bool) {
    busy = true
    error = nil
    Task {
      defer { busy = false }
      do {
        try await client.planAction(
          stop ? "unscheduleTask" : "scheduleTask", project: project, id: UUID().uuidString,
          text: stop ? "" : prompt, days: days, previous: previous?.id ?? "")
        close()
      } catch { self.error = error.localizedDescription }
    }
  }
}

struct PlanStart: View {
  let project: String
  var initial: ReviewTemplate?
  var scheduling = false
  let open: (String) -> Void
  @EnvironmentObject private var client: Client
  @State private var template: ReviewTemplate?
  @State private var previous: ReviewSchedule?
  @State private var loaded = false
  @State private var days = 7
  @State private var limit = 5
  @State private var incremental = false
  @State private var showingHelp = false
  @State private var key = UUID().uuidString
  @State private var busy = false
  @State private var error: String?

  private var title: String { scheduling ? "定时多阶段任务" : "多阶段任务" }
  private var target: Project? { client.data.projects.first { $0.id == project } }
  private var templateScope: TemplateScope? {
    guard client.data.reviews != nil, let pin = client.pair?.pin, let target else { return nil }
    return TemplateScope(pin: pin, project: project, name: target.name)
  }
  private var baseline: String? {
    let review = template?.review ?? ""
    let scope = review.isEmpty ? "" : "\0" + review
    let hash = SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
    return client.data.plans?.last(where: {
      $0.project == project && $0.scanFocus == hash && $0.head != nil && $0.status != "scan"
        && $0.status != "failed"
    })?.head
  }

  var body: some View {
    Form {
      if scheduling, let previous {
        Section {
          LabeledContent("下次运行") {
            Text(previous.nextDate, format: .dateTime.month().day().hour().minute())
          }
          Button("关闭定时多阶段任务", role: .destructive) { submit("unschedule") }
        }
      }
      Section {
        LabeledContent("项目", value: target?.name ?? "不可用")
        if let initial {
          ReviewTemplateDetail(template: initial)
        }
        Stepper("最多 \(limit) 条提案", value: $limit, in: 1...10)
        if !scheduling, let baseline {
          Toggle("只分析新提交", isOn: $incremental)
          if incremental {
            Text("仅分析 " + String(baseline.prefix(8)) + " 之后的提交。没有新提交时跳过模型请求。").font(.footnote)
              .foregroundStyle(.secondary)
          }
        }
      }
      if initial == nil, let templateScope {
        ReviewTemplatePicker(library: .init(scope: templateScope), template: $template)
      }
      if scheduling {
        Recurrence(days: $days)
        if let previous, !previous.focus.isEmpty {
          Section("保留的旧版补充要求") { Text(previous.focus) }
        }
      }
      Section {
        Label("只读生成提案", systemImage: "list.bullet")
        Label("采纳后讨论并确认设计", systemImage: "bubble.left.and.bubble.right")
        Label("批准后逐项执行", systemImage: "flag")
      } footer: {
        Text(
          scheduling
            ? "定时只生成提案，保留保存时的模板内容。已有基线时只分析新提交，结果在项目计划中评审。"
            : "生成提案会使用模型额度。未经你确认，不会修改项目。")
      }
      if let error { Text(error).foregroundStyle(Color.errorText) }
      Button(scheduling ? (previous == nil ? "开启定时多阶段任务" : "更新定时多阶段任务") : "开始多阶段任务") {
        submit(scheduling ? "schedule" : "scan")
      }
      .disabled(!client.canManagePlan(in: target) || (incremental && baseline == nil))
    }.disabled(busy || !client.online || client.replaying)
      .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button(title + "说明", systemImage: "questionmark.circle") { showingHelp = true }
            .labelStyle(.iconOnly)
        }
      }
      .sheet(isPresented: $showingHelp) { PlanHelp(scheduling: scheduling) }
      .onAppear {
        guard !loaded else { return }
        loaded = true
        if scheduling, let item = client.data.reviews?.first(where: { $0.project == project }) {
          previous = item
          days = item.days
          limit = item.limit
          template = item.template
        } else if let templateScope {
          template =
            initial ?? TemplateLibrary<ReviewTemplate>(scope: templateScope).preferredReview
        }
      }
      .onChange(of: template) {
        incremental = false
        key = UUID().uuidString
      }
      .onChange(of: incremental) { key = UUID().uuidString }
      .onChange(of: limit) { key = UUID().uuidString }
      .onChange(of: days) { key = UUID().uuidString }
  }

  private func submit(_ kind: String) {
    busy = true
    error = nil
    Task {
      defer { busy = false }
      do {
        let id = try await client.planAction(
          kind, project: project, id: key, text: previous?.focus ?? "", limit: limit,
          base: incremental ? baseline ?? "" : "", template: initial ?? template,
          days: scheduling ? days : 0,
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
          if !plan.focus.isEmpty { Text(plan.focus).font(.headline) }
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
            Button("重新生成提案") { change("retryScan") }.disabled(!ready)
          } else if plan.features.isEmpty {
            Text(summary.base != nil && summary.head == summary.base ? "没有新提交，本次未调用模型" : "没有新的提案")
              .foregroundStyle(.secondary)
          }
        } header: {
          Text(client.data.projects.first { $0.id == plan.project }?.name ?? summary.displayTitle)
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
    .navigationTitle(summary?.displayTitle ?? "项目计划").navigationBarTitleDisplayMode(.inline)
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
