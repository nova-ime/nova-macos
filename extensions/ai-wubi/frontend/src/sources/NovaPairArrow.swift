import AppKit
import ApplicationServices

enum NovaPairArrow {
  static let tag: Int64 = 0x4E6F766150616972

  private static var prompted = false

  static func requestAccess() {
    prompted = true
    let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
    _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
  }

  static func events(left: Bool) -> [CGEvent]? {
    let code: CGKeyCode = left ? 123 : 124
    guard let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
          let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false) else { return nil }
    for event in [down, up] {
      // Shift may still be down from typing the opening bracket.
      event.flags = []
      event.setIntegerValueField(.eventSourceUserData, value: tag)
    }
    return [down, up]
  }

  static func post(left: Bool, target: pid_t?, bundle: String?, active: @escaping () -> Bool, report: @escaping (String) -> Void) -> Bool {
    guard AXIsProcessTrusted() else {
      if !prompted { requestAccess() }
      report("本次未投递：Nova 未获得辅助功能授权")
      return false
    }
    guard let app = NSWorkspace.shared.frontmostApplication,
          app.processIdentifier == target || (bundle != nil && app.bundleIdentifier == bundle) else {
      report("本次未投递：输入框与前台应用不匹配")
      return false
    }
    guard let events = events(left: left) else {
      report("本次未投递：系统未创建方向键")
      return false
    }
    let pid = app.processIdentifier
    DispatchQueue.main.async {
      guard active(), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
        report("焦点或输入已改变，已取消")
        return
      }
      for event in events { event.post(tap: .cgSessionEventTap) }
      report(left ? "已投递左方向键" : "已投递右方向键")
    }
    return true
  }
}
