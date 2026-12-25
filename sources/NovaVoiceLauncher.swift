//
//  NovaVoiceLauncher.swift
//  Squirrel
//
//  独立语音伴侣应用（Squirrel.app/Contents/Helpers/NovaVoice.app）的启动与本机分布式通知联络。
//  输入法宿主进程零音频采集、零 ONNX 推理、零网络请求；仅负责热键触发与接收最终文本上屏。
//

import AppKit

enum NovaVoiceLauncher {
  static let bundleID = "im.nova.inputmethod.NovaSquirrel.Voice"
  static let startNotification = Notification.Name("NovaSquirrelVoiceStart")
  static let stopNotification = Notification.Name("NovaSquirrelVoiceStop")
  static let cancelNotification = Notification.Name("NovaSquirrelVoiceCancel")
  static let commitNotification = Notification.Name("NovaSquirrelVoiceCommit")

  static var appURL: URL { SquirrelApp.appDir.appending(components: "Contents", "Helpers", "NovaVoice.app") }
  static var executable: URL { appURL.appending(components: "Contents", "MacOS", "NovaVoice") }
  static var isInstalled: Bool { FileManager.default.isExecutableFile(atPath: executable.path) }
  static var isRunning: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty }

  static var modelsDir: URL {
    if let env = ProcessInfo.processInfo.environment["NOVA_VOICE_MODELS_DIR"], !env.isEmpty {
      return URL(fileURLWithPath: env)
    }
    return SquirrelApp.userDir.appendingPathComponent("plugins/nova-voice-pack")
  }

  static var hasVoiceModels: Bool {
    let fm = FileManager.default
    return fm.fileExists(atPath: modelsDir.appendingPathComponent("model.int8.onnx").path) &&
           fm.fileExists(atPath: modelsDir.appendingPathComponent("tokens.txt").path) &&
           fm.fileExists(atPath: modelsDir.appendingPathComponent("silero_vad.onnx").path)
  }

  private(set) static var isRecording = false
  static var onCommit: ((String) -> Void)?

  private final class ObserverBridge: NSObject {
    @objc func handleCommit(_ note: Notification) {
      guard let text = note.userInfo?["text"] as? String, !text.isEmpty else { return }
      DispatchQueue.main.async {
        NovaVoiceLauncher.isRecording = false
        NovaVoiceLauncher.onCommit?(text)
      }
    }
  }

  private static let bridge = ObserverBridge()
  private static var observing = false

  static func observe() {
    guard !observing else { return }
    observing = true
    DistributedNotificationCenter.default().addObserver(
      bridge,
      selector: #selector(ObserverBridge.handleCommit(_:)),
      name: commitNotification,
      object: nil,
      suspensionBehavior: .deliverImmediately
    )
  }

  private static func ensureLaunched(then action: @escaping () -> Void) {
    guard isInstalled else { return }
    if isRunning {
      action()
      return
    }
    var args = [String]()
    if let sharedPath = Bundle.main.sharedSupportPath {
      args += ["--shared-support", sharedPath]
    }
    args += ["--user-dir", SquirrelApp.userDir.path]
    let cfg = NSWorkspace.OpenConfiguration()
    cfg.arguments = args
    cfg.activates = false
    NSWorkspace.shared.openApplication(at: appURL, configuration: cfg) { _, error in
      guard error == nil else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { action() }
    }
  }

  static func startRecording() {
    guard isInstalled, !isRecording else { return }
    isRecording = true
    let info: [String: Any] = [
      "useLearned": NovaOptions.voiceUseLearned,
      "polish": NovaOptions.voicePolish,
      "ultra": false,
    ]
    ensureLaunched {
      guard isRecording else { return }
      DistributedNotificationCenter.default().postNotificationName(
        startNotification, object: nil, userInfo: info, deliverImmediately: true)
    }
  }

  static func stopRecording() {
    guard isRecording else { return }
    isRecording = false
    DistributedNotificationCenter.default().postNotificationName(
      stopNotification, object: nil, userInfo: nil, deliverImmediately: true)
  }

  static func cancelRecording() {
    guard isRecording else { return }
    isRecording = false
    DistributedNotificationCenter.default().postNotificationName(
      cancelNotification, object: nil, userInfo: nil, deliverImmediately: true)
  }
}
