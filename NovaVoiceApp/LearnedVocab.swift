// Read-only loader for ~/Library/NovaSquirrel/nova_learned.txt.
// Extracts up to 256 most recently learned active words (2..6 CJK chars) for
// dynamic draft pinyin retrieval inside NovaVoiceEngine.
import Foundation

enum LearnedVocab {
  static func load(userDir: URL, limit: Int = 256) -> String {
    let url = userDir.appendingPathComponent("nova_learned.txt")
    guard let content = try? String(contentsOf: url, encoding: .utf8) else { return "" }
    var words = [String]()
    var seen = Set<String>()
    // Entries are oldest->newest; walk backwards to prioritize recent user words.
    for line in content.split(separator: "\n", omittingEmptySubsequences: true).reversed() {
      let cols = line.split(separator: "\t", omittingEmptySubsequences: false)
      guard cols.count >= 2 else { continue }
      if cols.count >= 4 && cols[3] == "1" { continue }  // rejected
      let word = String(cols[1])
      guard (2...6).contains(word.count), !seen.contains(word) else { continue }
      if word.unicodeScalars.allSatisfy({ (0x4E00...0x9FFF).contains($0.value) }) {
        seen.insert(word)
        words.append(word)
        if words.count >= limit { break }
      }
    }
    return words.joined(separator: " ")
  }
}
