// Use a unique namespace even if another Swift check runs at the same time.
private struct Example: LibraryTemplate, Equatable {
  static let key = "template-check." + UUID().uuidString
  static let defaults = [Example(id: "built-in", name: "默认")]
  let id: String
  var name: String
  var summary: String { name }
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
  let old = Example.defaults[0]
  precondition(project.available == [old])
  project.update { $0.set(old, included: false, optional: []) }
  precondition(Library(scope: a).available.isEmpty)
  precondition(settings.editable == [old] && Library(scope: b).available == [old])

  let extra = Example(id: "extra", name: "按需")
  settings.save(extra, byDefault: false)
  precondition(Library(scope: b).available == [old])
  project.update { $0.set(extra, included: true, optional: project.optional) }
  let local = Example(id: "local", name: "按需")
  project.save(local)
  precondition(Library(scope: a).available == [local, extra])
  precondition(settings.editable == [old, extra] && Library(scope: otherHost).available == [old])

  project.update { $0.setAutomatic(false, global: settings.global, optional: settings.optional) }
  let renamed = Example(id: extra.id, name: "已修改")
  let added = Example(id: "new", name: "新增")
  settings.replace([added, renamed, old])
  precondition(
    project.available == [local, renamed] && Library(scope: b).available == [added, old])
  project.update {
    $0.set(old, included: true, optional: project.optional)
    $0.setAutomatic(true, global: settings.global, optional: settings.optional)
  }
  precondition(project.available == [local, renamed, old])
  settings.replace([old])
  precondition(project.available == [local, old] && settings.optional.isEmpty)
  project.replace([])
  settings.replace([])
  precondition(project.available.isEmpty && Library(scope: b).available.isEmpty)

  struct Legacy: Codable {
    let id: UUID
    let name: String
  }
  let saved = Legacy(id: UUID(), name: "已有模板")
  let data = try JSONEncoder().encode([saved])
  precondition(Example.read(data) == [Example(id: saved.id.uuidString, name: saved.name)])
}

try testTemplates()
print("任务模板的全局默认、项目选择、跨主机隔离、重载与旧数据兼容检查通过")
