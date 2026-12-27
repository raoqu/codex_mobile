import SwiftUI

protocol EditableTemplate: LibraryTemplate {
  associatedtype Fields: View
  static var title: String { get }
  static var blank: Self { get }
  mutating func trim()
  var valid: Bool { get }
  @ViewBuilder static func fields(_ item: Binding<Self>) -> Fields
}

struct TemplateRow<Item: LibraryTemplate>: View {
  let item: Item
  var optional = false

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack {
        Text(item.name).font(.headline)
        if optional {
          Text("按需添加").font(.caption).foregroundStyle(Color.iris).fixedSize()
        }
      }
      Text(item.summary).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()).padding(
      .vertical, 3)
  }
}

struct TemplateManager<Item: EditableTemplate, Header: View>: View {
  var library: TemplateLibrary<Item>
  @ViewBuilder let header: () -> Header
  @State private var edit: Item?

  var body: some View {
    List {
      header()
      editable
      if library.scope != nil { globalSelection }
    }.sheet(item: $edit) { TemplateEditor(item: $0, library: library) }
  }

  private var editable: some View {
    let items = library.editable
    let optional = library.optional
    return Section {
      Button("新建" + Item.title, systemImage: "plus") { edit = Item.blank }
      ForEach(items) { item in
        Button {
          edit = item
        } label: {
          TemplateRow(item: item, optional: !Item.usesProjectCopies && optional.contains(item.id))
        }
        .buttonStyle(.plain).accessibilityLabel(item.name).accessibilityHint("修改模板")
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
          Button("删除", systemImage: "trash", role: .destructive) {
            library.replace(items.filter { $0.id != item.id })
          }
          Button("修改", systemImage: "pencil") { edit = item }.tint(.indigo)
        }
      }
      .onMove { from, to in
        var sorted = items
        sorted.move(fromOffsets: from, toOffset: to)
        library.replace(sorted)
      }
    } header: {
      Text(library.scope.map { "项目专属 · " + $0.name } ?? "全局模板").textCase(nil)
    } footer: {
      Text(
        library.scope != nil
          ? "仅在本项目中使用。轻点修改，长按拖动排序，左滑可修改或删除。"
          : Item.usesProjectCopies
            ? "自动显示在各项目中。修改或删除全局模板不会影响项目中已修改的副本。"
            : "轻点修改，长按拖动排序，左滑可修改或删除。修改会同步到本机已启用该模板的项目。删除后会从所有项目移除。")
    }
  }

  private var globalSelection: some View {
    let global = library.global
    let optional = library.optional
    let project = library.project
    return Section {
      Toggle(
        "自动加入新全局模板",
        isOn: Binding(
          get: { project.automatic },
          set: { enabled in
            library.update { $0.setAutomatic(enabled, global: global, optional: optional) }
          }))
      switches(global)
      if !project.automatic || !project.overrides.isEmpty {
        Button("恢复全局默认") {
          library.update { $0.restoreDefaults(optional: optional) }
        }
      }
    } header: {
      Text("全局模板")
    } footer: {
      Text("开关只影响本项目。自动加入遵循全局模板的默认设置。恢复默认会保留项目专属模板。")
    }
  }

  private func switches(_ items: [Item]) -> some View {
    let project = library.project
    let optional = library.optional
    return ForEach(items) { item in
      Toggle(
        isOn: Binding(
          get: { project.includes(item, optional: optional) },
          set: { enabled in
            library.update { $0.set(item, included: enabled, optional: optional) }
          })
      ) {
        TemplateRow(item: item)
      }.accessibilityLabel(item.name)
    }
  }
}

struct TemplateEditor<Item: EditableTemplate>: View {
  @State private var item: Item
  @State private var byDefault: Bool
  let library: TemplateLibrary<Item>
  @Environment(\.dismiss) private var dismiss

  init(item: Item, library: TemplateLibrary<Item>) {
    _item = State(initialValue: item)
    _byDefault = State(initialValue: !library.optional.contains(item.id))
    self.library = library
  }

  private var trimmed: Item {
    var result = item
    result.trim()
    return result
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("模板名称", text: $item.name)
          if library.scope == nil && !Item.usesProjectCopies {
            Toggle("默认加入项目", isOn: $byDefault)
          }
        } footer: {
          if let scope = library.scope {
            Text("仅用于「\(scope.name)」。")
          } else if Item.usesProjectCopies {
            Text("各项目自动显示此模板。项目中已修改或删除的模板不会被覆盖。")
          } else {
            Text("关闭后，可在项目中按需添加。项目已有的单独选择优先。")
          }
        }
        Item.fields($item)
      }
      .navigationTitle("编辑" + Item.title).navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("保存") {
            library.save(trimmed, byDefault: byDefault)
            dismiss()
          }.disabled(!trimmed.valid)
        }
      }
    }
  }
}
