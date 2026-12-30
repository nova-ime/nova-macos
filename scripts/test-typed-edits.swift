import AppKit
// NovaTypedEdits：终端里直通键怎样改 nova_lm 上文（sources/NovaTypedEdits.swift）。
var failures = 0
func check(_ name: String, _ got: String?, _ want: String?) {
  if got == want { print("PASS [\(name)]") } else { print("FAIL [\(name)]: got \(String(describing: got)) want \(String(describing: want))"); failures += 1 }
}
let bs = "\u{8}"
// 可打印 ASCII 照原样（数字、字母、符号、空格，可带 Shift、大写锁定、小键盘）。
check("digit", NovaTypedEdits.edit(keyCode: 23, characters: "5", modifiers: []), "5")
check("shift symbol", NovaTypedEdits.edit(keyCode: 23, characters: "%", modifiers: [.shift]), "%")
check("letter caps", NovaTypedEdits.edit(keyCode: 0, characters: "A", modifiers: [.capsLock]), "A")
check("space", NovaTypedEdits.edit(keyCode: 49, characters: " ", modifiers: []), " ")
check("keypad digit", NovaTypedEdits.edit(keyCode: 87, characters: "5", modifiers: [.numericPad]), "5")
// 退格不带修饰键。
check("backspace", NovaTypedEdits.edit(keyCode: 51, characters: "\u{7f}", modifiers: []), bs)
check("option backspace", NovaTypedEdits.edit(keyCode: 51, characters: "\u{7f}", modifiers: [.option]), nil)
check("shift backspace", NovaTypedEdits.edit(keyCode: 51, characters: "\u{7f}", modifiers: [.shift]), nil)
// 跟不上的键：方向键、回车、Tab、Esc、向前删除、Control/Option/Command 组合键、非 ASCII。
check("left arrow", NovaTypedEdits.edit(keyCode: 123, characters: "\u{f702}", modifiers: [.function, .numericPad]), nil)
check("return", NovaTypedEdits.edit(keyCode: 36, characters: "\r", modifiers: []), nil)
check("tab", NovaTypedEdits.edit(keyCode: 48, characters: "\t", modifiers: []), nil)
check("escape", NovaTypedEdits.edit(keyCode: 53, characters: "\u{1b}", modifiers: []), nil)
check("forward delete", NovaTypedEdits.edit(keyCode: 117, characters: "\u{f728}", modifiers: [.function]), nil)
check("control c", NovaTypedEdits.edit(keyCode: 8, characters: "\u{3}", modifiers: [.control]), nil)
check("control letter text", NovaTypedEdits.edit(keyCode: 8, characters: "c", modifiers: [.control]), nil)
check("option letter", NovaTypedEdits.edit(keyCode: 0, characters: "å", modifiers: [.option]), nil)
check("command v", NovaTypedEdits.edit(keyCode: 9, characters: "v", modifiers: [.command]), nil)
check("non ascii", NovaTypedEdits.edit(keyCode: 0, characters: "é", modifiers: []), nil)
check("no characters", NovaTypedEdits.edit(keyCode: 0, characters: nil, modifiers: []), nil)
// 合并：相邻的「字 + 退格」消掉，删到前面的退格留着，顺序是先删后接。
check("compact ma", NovaTypedEdits.compact("1" + bs + "5"), "5")
check("compact leading", NovaTypedEdits.compact(bs + bs + "ab" + bs + "c"), bs + bs + "ac")
check("compact over", NovaTypedEdits.compact("a" + bs + bs), bs)
check("compact empty", NovaTypedEdits.compact("ab" + bs + bs), "")
let long = String(repeating: "x", count: 2000)
let compacted = NovaTypedEdits.compact(String(repeating: bs, count: 700) + long)
check("compact limit", compacted, String(repeating: bs, count: 600) + String(repeating: "x", count: 600))
check("compact fits property", compacted.utf8.count < 4096 ? "ok" : "too long", "ok")
if failures > 0 { print("\(failures) failed"); exit(1) }
print("all passed")
