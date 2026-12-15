import Foundation
// 模糊音插件 → 内置开关的迁移单测（NovaPluginMigration.builtinFuzzyPairs）。
let ids = ["z-zh", "c-ch", "s-sh", "an-ang", "en-eng", "in-ing", "ian-iang", "uan-uang", "n-l", "f-h", "r-l"]
func pairs(_ rules: String) -> [String]? { NovaPluginMigration.builtinFuzzyPairs(rules: rules, pairs: ids) }
// 市场原来三个模糊音插件的 rules.tsv（1.0.6.3 起模糊音改成内置开关，市场只给 1.0.6.2 及以前列出它们；老用户装着的照这个迁）。
let legacy: [String: String] = [
  "fuzzy-mandarin": "# 普通话常见模糊音规则（双向生效）\ninitial\tzh\tz\ninitial\tch\tc\ninitial\tsh\ts\ninitial\tn\tl\n"
    + "final\tan\tang\nfinal\ten\teng\nfinal\tin\ting\nfinal\tian\tiang\nfinal\tuan\tuang\n",
  "fuzzy-south": "initial\tzh\tz\ninitial\tch\tc\ninitial\tsh\ts\n"
    + "final\tan\tang\nfinal\ten\teng\nfinal\tin\ting\nfinal\tian\tiang\nfinal\tuan\tuang\n",
  "fuzzy-chuan": "initial\tn\tl\ninitial\tf\th\ninitial\tzh\tz\ninitial\tch\tc\ninitial\tsh\ts\n"
    + "final\tan\tang\nfinal\ten\teng\nfinal\tin\ting\nfinal\tian\tiang\nfinal\tuan\tuang\n",
]
func rules(_ id: String) -> String { legacy[id]! }
let common = ["z-zh", "c-ch", "s-sh", "an-ang", "en-eng", "in-ing", "ian-iang", "uan-uang"]
precondition(Set(pairs(rules("fuzzy-mandarin"))!) == Set(common + ["n-l"]), "mandarin")
precondition(Set(pairs(rules("fuzzy-south"))!) == Set(common), "south")
precondition(Set(pairs(rules("fuzzy-chuan"))!) == Set(common + ["n-l", "f-h"]), "chuan")
// 两边写反、带罚分列、CRLF、注释都认。
precondition(pairs("# x\r\ninitial\tz\tzh\t1\r\nfinal\tang\tan\r\n") == ["z-zh", "an-ang"], "order/cost 1/crlf")
// 罚分不是 1：用户调过轻重，迁成内置开关会变，整个不迁。
precondition(pairs("initial\tz\tzh\t2\n") == nil, "custom cost keeps plugin")
precondition(pairs("initial\tz\tzh\tx\n") == nil, "bad cost keeps plugin")
// r 和 l 跟 n 和 l 不混。
precondition(pairs("initial\tr\tl\n") == ["r-l"] && pairs("initial\tl\tn\n") == ["n-l"], "r-l vs n-l")
// 有一条不是内置的就整个不迁：音节规则、内置之外的声母、声母韵母写错类也算不认。
precondition(pairs("initial\tzh\tz\nsyllable\tfa\thua\n") == nil, "syllable rule keeps plugin")
precondition(pairs("initial\tzh\tz\ninitial\tk\tg\n") == nil, "unknown pair keeps plugin")
precondition(pairs("initial\tzh\n") == nil, "short line keeps plugin")
precondition(pairs("# only comments\n\n") == nil, "empty keeps plugin")
print("PASS builtinFuzzyPairs")
