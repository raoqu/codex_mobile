import Foundation

// Exercise the same Foundation parser as Prose without a live conversation.
let report = MessageBlock.parse(
  """
  ## 四、版本改造
  第一行
  第二行

  ### P0 — 首次提审前完成

  | 改造 | 建议 | 进度 |
  |---|:---|---:|
  | 产品更名 | **独立品牌** 和 `名称` | 1 |
  | 隐私清单 | | [说明](测试 文件.txt) |
  | 文案 | 甲\\|乙<br>丙 | 3 |

  | 资料 | 地址 |
  |---|---|
  | 图片 | ![预览](成品 图.png) |
  """)

precondition(report.count == 5)
guard case .heading(2, let title) = report[0].content,
  case .paragraph(let lines) = report[1].content,
  case .heading(3, _) = report[2].content,
  case .table(let first) = report[3].content, case .table(let second) = report[4].content
else { fatalError("消息块顺序有误") }
precondition(String(title.characters) == "四、版本改造")
precondition(String(lines.characters) == "第一行\n第二行")
precondition(first.columns.count == 3 && first.columns[2].alignment == .right)
precondition(first.rows.count == 4 && first.rows[0].index == 0)
let mixed = first.rows[1].cells[1]!
precondition(String(mixed.characters) == "独立品牌 和 名称")
precondition(mixed.runs.first?.inlinePresentationIntent == .stronglyEmphasized)
precondition(mixed.runs.last?.inlinePresentationIntent == .code)
precondition(first.rows[2].cells[1] == nil)
precondition(first.rows[2].cells[2]?.link?.path == "测试 文件.txt")
precondition(String(first.rows[3].cells[1]!.characters) == "甲|乙\n丙")
precondition(second.rows[1].cells[1]?.imageURL?.path == "成品 图.png")

let sample = MessageBlock.parse(
  """
  3. 顺序
     - 子项
  4. 下一项

  > 引用

  ---

  `[原文](示例 文件.txt)`

  ```md
  ## 代码
  [原文](示例 文件.txt)
  """)
precondition(sample.map(\.marker) == ["3.", "•", "4.", nil, nil, nil, nil])
precondition(sample[1].listDepth == 2 && sample[3].quote)
guard case .rule = sample[4].content, case .paragraph(let literal) = sample[5].content,
  case .code(let code) = sample[6].content
else { fatalError("代码块和分隔线识别失败") }
precondition(String(literal.characters) == "[原文](示例 文件.txt)" && literal.link == nil)
precondition(code == "## 代码\n[原文](示例 文件.txt)")
print("Markdown 标题、表格、列表、代码与附件检查通过")
