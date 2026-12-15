//
//  NovaLogExport.swift
//  Squirrel
//
//  设置 → 高级 →「导出日志」：把最近 7 天的 Rime 日志和一份 info.txt 打成一个 zip 放在桌面，
//  用户附在 GitHub issue 里发给我们。命令行也能用：NovaSquirrel --export-logs [目录]。
//
//  隐私：不碰用户目录（~/Library/NovaSquirrel），所以用户词库、nova_picked.txt、nova_pairs.txt、
//  userdb 都不会进 zip。日志里少数几种行会带用户的词，导出时删掉，规则见 redact(line:)，
//  删了多少写进 info.txt。Windows 版在 WeaselDeployer/NovaLogExport.cpp，规则两边保持一致。
//

import AppKit
import Carbon

enum NovaLogExport {
  static let days = 7
  // 单个日志文件最多带 5 MB，超了只留结尾。
  private static let maxFileBytes = 5 * 1024 * 1024

  struct Result {
    let zip: URL
    let files: [String]
  }

  enum ExportError: LocalizedError {
    case zipFailed(String)
    var errorDescription: String? {
      switch self {
      case .zipFailed(let message): return "打包失败：\(message)"
      }
    }
  }

  /// 打包到 `directory`（默认桌面），返回 zip 的位置。
  static func export(to directory: URL? = nil, now: Date = Date()) throws -> Result {
    let fileManager = FileManager.default
    let stamp = format(now, "yyyyMMdd-HHmm")
    let name = "Nova-日志-\(stamp)"
    let destination = directory ?? fileManager.urls(for: .desktopDirectory, in: .userDomainMask).first!
    let staging = fileManager.temporaryDirectory.appending(component: "nova-log-export-\(UUID().uuidString)", directoryHint: .isDirectory)
    // zip 里的文件夹名用 ASCII：Windows 自带的解压对非 ASCII 文件名支持不稳。
    let folder = staging.appending(component: "Nova-logs-\(stamp)", directoryHint: .isDirectory)
    try fileManager.createDirectory(at: folder.appending(component: "logs", directoryHint: .isDirectory), withIntermediateDirectories: true)
    defer { try? fileManager.removeItem(at: staging) }

    var redactor = Redactor()
    var included: [String] = []
    let cutoff = now.addingTimeInterval(-Double(days) * 86400)
    for log in logFiles(since: cutoff) {
      guard var data = try? Data(contentsOf: log) else { continue }
      if data.count > maxFileBytes { data = data.suffix(maxFileBytes) }
      let text = String(decoding: data, as: UTF8.self)
      let cleaned = text.split(separator: "\n", omittingEmptySubsequences: false)
        .map { redactor.redact(line: String($0)) }
        .joined(separator: "\n")
      let outName = "logs/" + anonymizedName(log.lastPathComponent)
      try Data(cleaned.utf8).write(to: folder.appending(path: outName))
      included.append(outName)
    }

    let info = infoText(now: now, included: included, redactor: redactor)
    try Data(info.utf8).write(to: folder.appending(component: "info.txt"))

    var zip = destination.appending(component: name + ".zip")
    var suffix = 2
    while fileManager.fileExists(atPath: zip.path) {
      zip = destination.appending(component: "\(name)-\(suffix).zip")
      suffix += 1
    }
    // 不带资源分叉和扩展属性，免得 zip 里多出 __MACOSX/ 文件夹。
    let ditto = Process()
    ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    ditto.arguments = ["-c", "-k", "--norsrc", "--noextattr", "--noqtn", "--noacl", "--keepParent", folder.path, zip.path]
    let errorPipe = Pipe()
    ditto.standardError = errorPipe
    try ditto.run()
    ditto.waitUntilExit()
    guard ditto.terminationStatus == 0 else {
      let message = String(decoding: errorPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
      throw ExportError.zipFailed(message.isEmpty ? "ditto 退出码 \(ditto.terminationStatus)" : message)
    }
    return Result(zip: zip, files: ["info.txt"] + included)
  }

  // MARK: - 日志文件

  /// 日志目录里最近修改过的 glog 文件。rime.squirrel.INFO 这类是指向最新文件的符号链接，跳过。
  static func logFiles(since cutoff: Date) -> [URL] {
    let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]
    guard let entries = try? FileManager.default.contentsOfDirectory(at: SquirrelApp.logDir, includingPropertiesForKeys: keys) else {
      return []
    }
    return entries.filter { url in
      guard url.pathExtension == "log",
            let values = try? url.resourceValues(forKeys: Set(keys)),
            values.isRegularFile == true, values.isSymbolicLink != true,
            let modified = values.contentModificationDate else { return false }
      return modified >= cutoff
    }.sorted { $0.lastPathComponent < $1.lastPathComponent }
  }

  /// glog 的文件名带机器名和用户名：rime.squirrel.<机器>.<用户>.log.INFO.<时间>.<pid>.log，去掉这两段。
  static func anonymizedName(_ name: String) -> String {
    let pattern = #"^(rime\.[A-Za-z_-]+)\..+\.log\.(INFO|WARNING|ERROR|FATAL)\.(.+)$"#
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return name }
    let range = NSRange(name.startIndex..., in: name)
    return regex.stringByReplacingMatches(in: name, range: range, withTemplate: "$1.$2.$3")
  }

  // MARK: - 删去用户的字

  /// 逐行处理日志。librime 和 Nova 的 Lua 在发布版里只有下面几种行会带用户的词或打的字：
  /// - nova_tree_keys「取不到辅助码，词没写进用户词库：<编码> <词>」
  /// - librime 用户词库相关（memory.cc 删词、user_dictionary.cc、user_db.cc）和
  ///   词库编译（entry_collector.cc、table.cc）报的词条
  /// 另外把家目录换成 ~，删去机器名和 installation id。
  struct Redactor {
    private(set) var counts: [String: Int] = [:]
    static let mark = "[已删去]"
    private static let home = NSHomeDirectory()
    private static let userWordSources = try! NSRegularExpression(
      pattern: #" (memory|user_dictionary|user_db|entry_collector|table)\.cc:\d+\] "#)
    private static let quoted = try! NSRegularExpression(pattern: #"'[^']*'"#)
    private static let bracketed = try! NSRegularExpression(pattern: #"\[[^\]]*\]"#)
    private static let nonASCII = try! NSRegularExpression(pattern: #"[^\x00-\x7F]+"#)
    private static let treeKeys = try! NSRegularExpression(pattern: #"(词没写进用户词库：).*$"#)
    private static let installationID = try! NSRegularExpression(pattern: #"(installation id: ).*$"#)
    private static let machine = try! NSRegularExpression(pattern: #"^(Running on machine: ).*$"#)

    mutating func redact(line input: String) -> String {
      var line = input
      if line.contains(Self.home) {
        line = line.replacingOccurrences(of: Self.home, with: "~")
        counts["家目录路径换成 ~", default: 0] += 1
      }
      replace(&line, Self.treeKeys, "$1" + Self.mark, "nova_tree_keys 没存进词库的词")
      replace(&line, Self.installationID, "$1" + Self.mark, "installation id")
      replace(&line, Self.machine, "$1" + Self.mark, "机器名")
      if matches(line, Self.userWordSources) {
        // 词在引号里，编码在方括号里，其余非 ASCII 也删。先换成 ASCII 占位符，最后再换成标记，
        // 免得删非 ASCII 时把标记本身也删了。
        let placeholder = "\u{1}"
        var changed = replace(&line, Self.quoted, "'" + placeholder + "'", nil)
        changed = replace(&line, Self.bracketed, placeholder, nil) || changed
        changed = replace(&line, Self.nonASCII, placeholder, nil) || changed
        line = line.replacingOccurrences(of: placeholder, with: Self.mark)
        if changed { counts["librime 用户词库/词库编译日志里的词条", default: 0] += 1 }
      }
      return line
    }

    private func matches(_ line: String, _ regex: NSRegularExpression) -> Bool {
      regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
    }

    @discardableResult
    private mutating func replace(_ line: inout String, _ regex: NSRegularExpression, _ template: String, _ label: String?) -> Bool {
      let range = NSRange(line.startIndex..., in: line)
      guard regex.firstMatch(in: line, range: range) != nil else { return false }
      line = regex.stringByReplacingMatches(in: line, range: range, withTemplate: template)
      if let label { counts[label, default: 0] += 1 }
      return true
    }
  }

  // MARK: - info.txt

  static func infoText(now: Date, included: [String], redactor: Redactor) -> String {
    var out: [String] = []
    func add(_ key: String, _ value: Any) { out.append("\(key): \(value)") }
    let bundle = Bundle.main
    out.append("Nova 星语 诊断信息")
    add("导出时间", format(now, "yyyy-MM-dd HH:mm:ss ZZZZZ"))
    let pre = bundle.object(forInfoDictionaryKey: "NovaPrerelease") as? String ?? ""
    let core = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
    add("Nova 版本", pre.isEmpty ? core : "\(core)-\(pre)（测试版）")
    add("程序位置", bundle.bundlePath.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
    add("macOS", ProcessInfo.processInfo.operatingSystemVersionString)
    add("CPU", "\(machine())\(isTranslated() ? "（Rosetta 转译）" : "")")
    add("内存", "\(ProcessInfo.processInfo.physicalMemory / 1024 / 1024 / 1024) GB")
    let screens = NSScreen.screens
    add("显示器数量", screens.count)
    for (index, screen) in screens.enumerated() {
      let frame = screen.frame
      add("  显示器 \(index + 1)", "\(Int(frame.width))x\(Int(frame.height)) 点, 缩放 \(screen.backingScaleFactor)x\(screen == NSScreen.main ? ", 主屏" : "")")
    }
    let style = UserDefaults.standard.string(forKey: "AppleInterfaceStyle") ?? "Light"
    add("外观", style == "Dark" ? "深色" : "浅色")
    add("双拼方案", NovaOptions.layout + (NovaOptions.layoutChosen ? "" : "（没选过，用默认）"))
    for toggle in NovaOptions.toggles {
      add("  选项 \(toggle.id)", NovaOptions.toggle(toggle.id) ? "开" : "关")
    }
    let fuzzy = NovaOptions.fuzzyProperty
    add("  模糊音", fuzzy.isEmpty ? "全关" : fuzzy)

    out.append("")
    out.append("[UserDefaults 里 Nova 开头的设置]")
    let defaults = UserDefaults.standard.persistentDomain(forName: bundle.bundleIdentifier ?? "im.nova.inputmethod.NovaSquirrel") ?? [:]
    for key in defaults.keys.filter({ $0.hasPrefix("Nova") }).sorted() {
      add(key, describe(defaults[key]!))
    }

    out.append("")
    out.append("[输入法]")
    add("当前输入法", currentInputSource())
    for source in novaInputSources() { out.append("  \(source)") }

    out.append("")
    out.append("[zip 里的日志（最近 \(days) 天）]")
    if included.isEmpty { out.append("（日志目录里没有最近的日志）") }
    out.append(contentsOf: included)
    out.append("")
    out.append("[隐私]")
    out.append("没有带：用户词库、userdb、nova_picked.txt、nova_pairs.txt、设置文件夹里的任何文件、打过的字。")
    out.append("日志里删去的内容（行数）：")
    if redactor.counts.isEmpty { out.append("  无") }
    for (label, count) in redactor.counts.sorted(by: { $0.key < $1.key }) {
      out.append("  \(label): \(count)")
    }
    return out.joined(separator: "\n") + "\n"
  }

  private static func describe(_ value: Any) -> String {
    switch value {
    case let string as String:
      let text = string.replacingOccurrences(of: NSHomeDirectory(), with: "~")
      return text.count > 200 ? String(text.prefix(200)) + "…（\(text.count) 字）" : text
    case let data as Data:
      return "<\(data.count) 字节>"
    case let array as [Any]:
      return "[" + array.map(describe).joined(separator: ", ") + "]"
    case let dict as [String: Any]:
      return "{" + dict.keys.sorted().map { "\($0)=\(describe(dict[$0]!))" }.joined(separator: ", ") + "}"
    default:
      return "\(value)"
    }
  }

  private static func machine() -> String {
    var info = utsname()
    uname(&info)
    return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
  }

  private static func isTranslated() -> Bool {
    var value: Int32 = 0
    var size = MemoryLayout<Int32>.size
    return sysctlbyname("sysctl.proc_translated", &value, &size, nil, 0) == 0 && value == 1
  }

  private static func sourceID(_ source: TISInputSource) -> String {
    guard let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return "?" }
    return Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
  }

  private static func boolProperty(_ source: TISInputSource, _ key: CFString) -> Bool {
    guard let pointer = TISGetInputSourceProperty(source, key) else { return false }
    return CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(pointer).takeUnretainedValue())
  }

  private static func currentInputSource() -> String {
    sourceID(TISCopyCurrentKeyboardInputSource().takeRetainedValue())
  }

  /// Nova 注册的输入源和它们的启用/选中状态。
  private static func novaInputSources() -> [String] {
    let bundleID = Bundle.main.bundleIdentifier ?? "im.nova.inputmethod.NovaSquirrel"
    let filter = [kTISPropertyBundleID as String: bundleID] as CFDictionary
    guard let list = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource] else { return [] }
    return list.map { source in
      "\(sourceID(source)) 启用=\(boolProperty(source, kTISPropertyInputSourceIsEnabled) ? 1 : 0) 选中=\(boolProperty(source, kTISPropertyInputSourceIsSelected) ? 1 : 0)"
    }
  }

  private static func format(_ date: Date, _ pattern: String) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = pattern
    return formatter.string(from: date)
  }
}
