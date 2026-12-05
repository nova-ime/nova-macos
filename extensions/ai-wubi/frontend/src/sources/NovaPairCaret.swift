import AppKit
import ApplicationServices

// Limit AX edits to the focused control in the application receiving this keystroke.
struct NovaPairCaret {
  let element: AXUIElement
  let pid: pid_t

  init?(bundle: String?) {
    guard AXIsProcessTrusted(), let bundle,
          let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == bundle else { return nil }
    pid = app.processIdentifier
    let application = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(application, 0.12)
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(application, kAXFocusedUIElementAttribute as CFString, &value) == .success,
          let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    element = (value as! AXUIElement)
    AXUIElementSetMessagingTimeout(element, 0.12)
  }

  var selection: NSRange? {
    var value: CFTypeRef?
    var range = CFRange()
    guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
          let value, CFGetTypeID(value) == AXValueGetTypeID(),
          AXValueGetValue(value as! AXValue, .cfRange, &range), range.location >= 0, range.length >= 0 else { return nil }
    return NSRange(location: range.location, length: range.length)
  }

  func move(from: Int, to: Int) -> Bool {
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
          selection == NSRange(location: from, length: 0) else { return false }
    var focused: CFTypeRef?
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.12)
    guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
          let focused, CFEqual(focused, element) else { return false }
    var range = CFRange(location: to, length: 0)
    guard let value = AXValueCreate(.cfRange, &range) else { return false }
    return AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value) == .success
  }
}
