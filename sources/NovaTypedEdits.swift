import AppKit

// 读不到文字的应用（终端：selectedRange 一直是 0，开头也读不到字）里，不在组字时直通给应用的键怎样改上文。
// SquirrelInputController 把它们接在属性 nova_lm_typed 后面，nova-lm/nova_lm.cc（take_typed）按顺序增删上文：
// U+0008 是退格，删掉应用里显示的最后一个字；别的字符接在后面。
enum NovaTypedEdits {
  static let backspace = "\u{8}"
  // 合并后最多留这么多个退格和这么多个字（nova_lm 的上文只留 500 个字），整串不超过 rimeProperty 的 4096 字节。
  static let limit = 600

  // 直通键对应的操作；nil 表示跟不上（方向键、回车、Tab、Esc、Control/Option/Command 组合键、非 ASCII），
  // 下一句起手照旧清空上文。退格是 kVK_Delete（51）不带修饰键；可打印 ASCII（数字、字母、符号、空格）可以带 Shift。
  static func edit(keyCode: UInt16, characters: String?, modifiers: NSEvent.ModifierFlags) -> String? {
    let mods = modifiers.intersection([.shift, .control, .option, .command])
    if keyCode == 51 {
      return mods.isEmpty ? backspace : nil
    }
    guard mods.isSubset(of: [.shift]), let chars = characters, !chars.isEmpty,
          chars.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value <= 0x7e }) else { return nil }
    return chars
  }

  // 只增删末尾：任何操作序列都等于先删 k 个字再接一段文字。消掉相邻的「字 + 退格」再限长，
  // 免得终端里长时间打英文时属性越来越长。
  static func compact(_ ops: String) -> String {
    var deletes = 0
    var text = [Character]()
    for ch in ops {
      if String(ch) == backspace {
        if text.isEmpty { deletes += 1 } else { text.removeLast() }
      } else {
        text.append(ch)
      }
    }
    return String(repeating: backspace, count: min(deletes, limit)) + String(text.suffix(limit))
  }
}
