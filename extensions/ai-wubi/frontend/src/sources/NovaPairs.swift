import Foundation

struct NovaPair {
  let open: String
  let close: String
}

// Remember only pairs created by this input controller. Verify both ends
// against the host document before skipping an existing closing symbol.
struct NovaPairs {
  private var stack: [(openAt: Int, pair: NovaPair)] = []
  mutating func reset() { stack.removeAll() }

  mutating func remember(_ pair: NovaPair, at: Int) {
    stack.removeAll { $0.openAt >= at }
    stack.append((at,pair))
  }

  static func pair(_ key: String, ascii: Bool) -> NovaPair? {
    let sets = ascii ? ["()", "[]", "{}", "<>", "\"\"", "''"] : ["（）", "【】", "｛｝", "《》", "“”", "‘’", "〈〉"]
    for (i, keys) in ["()", "[]", "{}", "<>", "\"\"", "''", "〈〉"].enumerated() where i < sets.count {
      if keys.contains(key) && key.count == 1 {
        return NovaPair(open: String(sets[i].first!), close: String(sets[i].last!))
      }
    }
    return nil
  }

  mutating func handle(key: String, ascii: Bool, caret: () -> NSRange,
                       read: (NSRange) -> String?, insert: (String) -> Void,
                       move: (Int, Int) -> Bool) -> Bool {
    guard let pair = Self.pair(key, ascii: ascii) else { return false }
    let selection = caret()
    guard selection.location != NSNotFound, selection.length == 0, selection.location >= 0 else {
      reset(); return false
    }
    let at = selection.location
    let closeKey = [")", "]", "}", ">", "〉", "\"", "'"].contains(key)
    if closeKey, let last = stack.last, last.pair.close == pair.close, last.openAt < at,
       read(NSRange(location: last.openAt,length: 1)) == last.pair.open,
       read(NSRange(location: at,length: 1)) == pair.close {
      guard move(at, at + 1) else { return false }
      stack.removeLast()
      return true
    }
    if closeKey && key != "\"" && key != "'" { return false }
    if ascii && key == "'" && at > 0,
       let prev = read(NSRange(location: at-1,length: 1))?.last, prev.isLetter || prev.isNumber {
      return false
    }
    insert(pair.open + pair.close)
    if move(at + 2, at + 1) {
      remember(pair, at: at)
    }
    return true
  }
}
