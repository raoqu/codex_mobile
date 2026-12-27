// Use a unique namespace even if another Swift check runs at the same time.
private struct Example: LibraryTemplate, Equatable {
  static let key = "template-check." + UUID().uuidString
  static let defaults = [Example(id: "built-in", name: "默认")]
  let id: String
  var name: String
  var prompt = "原提示词"
  var summary: String { prompt }
}

private func testTemplates() throws {
  typealias Library = TemplateLibrary<Example>
  let a = TemplateScope(pin: "one", project: "a", name: "同名")
  let b = TemplateScope(pin: "one", project: "b", name: "同名")
  let otherHost = TemplateScope(pin: "two", project: "a", name: "同名")
  defer {
    for scope in [a, b, otherHost] {
      UserDefaults.standard.removeObject(forKey: scope.key(for: Example.key))
    }
    UserDefaults.standard.removeObject(forKey: Example.key)
    UserDefaults.standard.removeObject(forKey: Example.key + ".optional")
  }

  let settings = Library(scope: nil)
  let project = Library(scope: a)
  var preset = Example.defaults[0]
  precondition(project.available == [preset])
  project.update { $0.set(preset, included: false, optional: []) }
  precondition(Library(scope: a).available.isEmpty)

  preset.name = "修改后的预置模板"
  preset.prompt = "修改后的提示词"
  settings.save(preset)
  precondition(Library(scope: nil).editable == [preset])
  precondition(Library(scope: a).available.isEmpty)
  precondition(Library(scope: b).available == [preset])

  let extra = Example(id: "extra", name: "按需")
  settings.save(extra, byDefault: false)
  precondition(Library(scope: b).available == [preset])
  project.update { $0.set(extra, included: true, optional: project.optional) }
  let local = Example(id: "local", name: "按需")
  project.save(local)
  precondition(Library(scope: a).available == [local, extra])
  precondition(
    settings.editable == [preset, extra] && Library(scope: otherHost).available == [preset])

  project.update { $0.setAutomatic(false, global: settings.global, optional: settings.optional) }
  let renamed = Example(id: extra.id, name: "已修改")
  let added = Example(id: "new", name: "新增")
  settings.replace([added, renamed, preset])
  precondition(
    project.available == [local, renamed] && Library(scope: b).available == [added, preset])
  project.update {
    $0.set(preset, included: true, optional: project.optional)
    $0.setAutomatic(true, global: settings.global, optional: settings.optional)
  }
  precondition(project.available == [local, renamed, preset])
  settings.replace([preset])
  precondition(project.available == [local, preset] && settings.optional.isEmpty)
  project.replace([])
  settings.replace([])
  precondition(project.available.isEmpty && Library(scope: b).available.isEmpty)

  struct Legacy: Codable {
    let id: UUID
    let name: String
    let prompt: String
  }
  let saved = Legacy(id: UUID(), name: "已有模板", prompt: "已有提示词")
  let data = try JSONEncoder().encode([saved])
  precondition(
    Example.read(data) == [Example(id: saved.id.uuidString, name: saved.name, prompt: saved.prompt)]
  )
}

try testTemplates()
print("预置模板修改、全局默认、项目选择、跨主机隔离、重载与旧数据兼容检查通过")

private func testReviewDefaults() throws {
  typealias Library = TemplateLibrary<ReviewTemplate>
  let pin = UUID().uuidString
  let a = TemplateScope(pin: pin, project: "a", name: "同名")
  let b = TemplateScope(pin: pin, project: "b", name: "同名")
  let other = TemplateScope(pin: UUID().uuidString, project: "a", name: "同名")
  defer {
    for scope in [a, b, other] {
      UserDefaults.standard.removeObject(forKey: scope.key(for: ReviewTemplate.key))
    }
  }
  let old = Data(#"{"local":[],"automatic":false,"overrides":{"test":true}}"#.utf8)
  UserDefaults.standard.set(old, forKey: a.key(for: ReviewTemplate.key))
  let library = Library(scope: a)
  precondition(library.preferredReview == nil && !library.project.automatic)
  precondition(library.project.overrides == ["test": true])
  let presets = ReviewTemplate.presets
  precondition(
    presets.map(\.id) == [
      "preset.feature-discovery", "preset.architecture-review", "preset.interaction-optimization",
    ])
  for preset in presets {
    for stage in [preset.review, preset.design, preset.goal] {
      precondition(!stage.isEmpty && stage.utf8.count <= 4096)
    }
    precondition(preset.goal.contains("Git 提交") && preset.goal.contains("部署"))
    library.update { $0.preferredID = preset.id }
    precondition(Library(scope: a).preferredReview == preset)
    precondition(
      Library(scope: b).preferredReview == nil && Library(scope: other).preferredReview == nil)
  }

  // Presets also start enabled in old projects that disabled automatic custom additions.
  precondition(library.choices.presets == presets && Library(scope: b).choices.presets == presets)
  let removed = presets[2]
  library.update {
    $0.set(removed, included: false, optional: library.optional)
    $0.setAutomatic(true, global: library.global, optional: library.optional)
  }
  let reloaded = Library(scope: a)
  precondition(reloaded.project.preferredID == nil && reloaded.preferredReview == nil)
  precondition(reloaded.choices.presets == Array(presets.prefix(2)))
  precondition(!reloaded.available.contains(removed))
  precondition(Library(scope: b).available.contains(removed))
  precondition(Library(scope: other).available.contains(removed))
  library.update {
    $0.setAutomatic(false, global: library.global, optional: library.optional)
    $0.set(removed, included: true, optional: library.optional)
  }
  precondition(library.choices.presets == presets && library.preferredReview == nil)

  var copy = presets[0].editableCopy
  precondition(copy.id != presets[0].id && copy.design == presets[0].design)
  library.save(copy)
  library.update { $0.preferredID = copy.id }
  let snapshot = library.preferredReview
  copy.review = "自定义范围"
  library.save(copy)
  precondition(library.preferredReview == copy && snapshot?.review == presets[0].review)
  library.update {
    $0.set(removed, included: false, optional: library.optional)
    $0.restoreDefaults(optional: library.optional)
  }
  precondition(library.preferredReview == copy && library.choices.presets == presets)
  library.replace([])
  precondition(library.preferredReview == nil && library.project.preferredID == nil)
  library.update { $0.preferredID = "removed" }
  precondition(library.preferredReview == nil)
}

try testReviewDefaults()
print("多阶段预设、项目默认、旧设置、主机隔离和副本检查通过")
