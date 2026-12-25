// NovaVoice.app: standalone offline voice dictation helper for Nova IME.
// Communicates with Squirrel strictly via local DistributedNotificationCenter.
import AppKit
import AVFoundation
import Foundation

@main
final class NovaVoiceMain: NSObject, NSApplicationDelegate {
  static let startNotification = Notification.Name("NovaSquirrelVoiceStart")
  static let stopNotification = Notification.Name("NovaSquirrelVoiceStop")
  static let cancelNotification = Notification.Name("NovaSquirrelVoiceCancel")
  static let commitNotification = Notification.Name("NovaSquirrelVoiceCommit")

  private var paths: VoicePaths!
  private var engine: VoiceEngineClient!
  private let mic = MicCapture()
  private let queue = DispatchQueue(label: "im.nova.voice.worker", qos: .userInitiated)
  private var hud: VoiceHUD!

  private var recording = false
  private var cancelled = false
  private var splitter = PhraseSplitter()
  private var preencoded = 0
  private var pending: (raw: String, alt: String?, left: String, routed: Bool)?
  private var context = ""
  private var chosenParts = [String]()
  private var hasRouted = false
  private var currentCustom = ""
  private var currentPolish = true
  private var currentUltra = false
  private var idleTimer: Timer?

  static func main() {
    signal(SIGPIPE, SIG_IGN)
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = NovaVoiceMain()
    app.delegate = delegate
    app.run()
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    let args = CommandLine.arguments
    func arg(_ flag: String) -> String? {
      guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
      return args[i + 1]
    }
    let home = FileManager.default.homeDirectoryForCurrentUser
    let userDir = URL(fileURLWithPath: arg("--user-dir") ?? home.appendingPathComponent("Library/NovaSquirrel").path)
    let helperURL = Bundle.main.bundleURL
    let squirrelContents = helperURL.deletingLastPathComponent().deletingLastPathComponent()
    let sharedSupport = URL(fileURLWithPath: arg("--shared-support") ?? squirrelContents.appendingPathComponent("SharedSupport").path)
    let frameworksDir = squirrelContents.appendingPathComponent("Frameworks")
    let engineBinary = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("NovaVoiceEngine")

    paths = VoicePaths(userDir: userDir, sharedSupport: sharedSupport, frameworksDir: frameworksDir, engineBinary: engineBinary)
    engine = VoiceEngineClient(paths: paths)
    Task { @MainActor in self.hud = VoiceHUD() }

    let dnc = DistributedNotificationCenter.default()
    dnc.addObserver(self, selector: #selector(handleStart(_:)), name: Self.startNotification, object: nil, suspensionBehavior: .deliverImmediately)
    dnc.addObserver(self, selector: #selector(handleStop(_:)), name: Self.stopNotification, object: nil, suspensionBehavior: .deliverImmediately)
    dnc.addObserver(self, selector: #selector(handleCancel(_:)), name: Self.cancelNotification, object: nil, suspensionBehavior: .deliverImmediately)
  }

  func applicationWillTerminate(_ notification: Notification) {
    mic.stop()
    engine.stop()
  }

  @objc private func handleStart(_ note: Notification) {
    idleTimer?.invalidate()
    let info = note.userInfo ?? [:]
    let useLearned = (info["useLearned"] as? Bool) ?? true
    let polish = (info["polish"] as? Bool) ?? true
    let ultra = (info["ultra"] as? Bool) ?? false

    guard paths.hasVoiceModels else {
      Task { @MainActor in
        self.hud.state.isError = true
        self.hud.state.isProcessing = false
        self.hud.state.status = "未安装语音模型包"
        self.hud.state.preview = "请在星语设置 → 插件中心安装语音模型"
        self.hud.show()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { self.hud.hide() }
      }
      return
    }

    switch AVCaptureDevice.authorizationStatus(for: .audio) {
    case .notDetermined:
      AVCaptureDevice.requestAccess(for: .audio) { _ in }
      return
    case .denied, .restricted:
      Task { @MainActor in
        self.hud.state.isError = true
        self.hud.state.status = "未授予麦克风权限"
        self.hud.state.preview = "请在系统设置 → 隐私与安全性 → 麦克风允许星语语音输入"
        self.hud.show()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { self.hud.hide() }
      }
      return
    case .authorized:
      break
    @unknown default:
      break
    }

    queue.async { [weak self] in
      guard let self, !self.recording else { return }
      self.recording = true
      self.cancelled = false
      self.splitter = PhraseSplitter()
      self.preencoded = 0
      self.pending = nil
      self.context = ""
      self.chosenParts = []
      self.hasRouted = false
      self.currentPolish = polish
      self.currentUltra = ultra
      self.currentCustom = useLearned ? LearnedVocab.load(userDir: self.paths.userDir) : ""

      Task { @MainActor in
        self.hud.state.isError = false
        self.hud.state.isProcessing = false
        self.hud.state.status = "正在听写…（松开上屏，Esc 取消）"
        self.hud.state.preview = ""
        self.hud.show()
      }

      do {
        try self.mic.start { [weak self] clip, rms in
          Task { @MainActor in self?.hud.state.level = CGFloat(rms) }
          self?.queue.async { self?.onAudio(clip) }
        }
      } catch {
        self.recording = false
        Task { @MainActor in
          self.hud.state.isError = true
          self.hud.state.status = error.localizedDescription
          DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { self.hud.hide() }
        }
      }
    }
  }

  private func onAudio(_ clip: AudioClip) {
    guard recording, !cancelled else { return }
    let ready = splitter.push(clip)
    if !ready.isEmpty {
      for (i, phrase) in ready.enumerated() {
        let canStream = (i == 0 && preencoded > 0 && splitter.sampleRate == 16000)
        preencoded = 0
        processSegment(phrase.pcm16k(), isTail: false, useStream: canStream)
      }
    }
    if hasRouted && splitter.sampleRate == 16000 {
      let delta = splitter.pendingSlice(from: preencoded)
      if delta.count >= 4800 {
        engine.preencode(delta, reset: preencoded == 0)
        preencoded += delta.count
      }
    }
  }

  private func resolvePending(right: String, precomputed: VoiceEngineClient.Selection?) {
    guard let item = pending else { return }
    pending = nil
    var chosen = item.raw
    if let alt = item.alt ?? (!currentCustom.isEmpty ? item.raw : nil) {
      if let sel = precomputed ?? (try? engine.select(raw: item.raw, alt: alt, left: item.left, right: right, ultra: currentUltra, custom: currentCustom)),
         sel.useAlt {
        chosen = sel.text ?? alt
      }
    }
    chosenParts.append(chosen)
  }

  private func processSegment(_ pcm: [Float], isTail: Bool, useStream: Bool) {
    guard !cancelled, pcm.count >= 2400 else { return }
    let pendArg = pending.flatMap { p -> (String, String, String)? in
      guard let alt = p.alt else { return nil }
      return (p.raw, alt, p.left)
    }
    guard let tr = try? engine.recognize(pcm, tail: isTail, streamX: useStream, ultra: currentUltra, custom: currentCustom, pending: pendArg) else {
      return
    }
    if tr.routed == true { hasRouted = true }
    resolvePending(right: String(tr.raw.prefix(16)), precomputed: tr.prevSelection)
    pending = (tr.raw, tr.alternate, context, tr.routed == true)
    context = String((context + tr.raw).suffix(32))
    let preview = (chosenParts + [tr.raw]).joined()
    Task { @MainActor in self.hud.state.preview = preview }
  }

  @objc private func handleStop(_ note: Notification) {
    queue.async { [weak self] in
      guard let self, self.recording else { return }
      self.recording = false
      self.mic.stop()
      guard !self.cancelled else {
        Task { @MainActor in self.hud.hide() }
        return
      }
      Task { @MainActor in
        self.hud.state.isProcessing = true
        self.hud.state.status = "整理中…"
      }
      let canStream = (self.preencoded > 0 && self.splitter.sampleRate == 16000)
      self.preencoded = 0
      if let tail = self.splitter.flush() {
        self.processSegment(tail.pcm16k(), isTail: true, useStream: canStream)
      }
      self.resolvePending(right: "", precomputed: nil)
      let finalText: String
      if self.chosenParts.isEmpty {
        finalText = ""
      } else if self.currentPolish {
        finalText = self.engine.polish(self.chosenParts, final: true)
      } else {
        finalText = self.chosenParts.joined()
      }
      Task { @MainActor in
        self.hud.hide()
        if !finalText.isEmpty {
          DistributedNotificationCenter.default().postNotificationName(
            Self.commitNotification,
            object: nil,
            userInfo: ["text": finalText],
            deliverImmediately: true
          )
        }
        // Release engine memory after 5 minutes of inactivity.
        self.idleTimer?.invalidate()
        self.idleTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: false) { [weak self] _ in
          self?.engine.stop()
        }
      }
    }
  }

  @objc private func handleCancel(_ note: Notification) {
    queue.async { [weak self] in
      guard let self else { return }
      self.cancelled = true
      self.recording = false
      self.mic.stop()
      self.splitter = PhraseSplitter()
      self.pending = nil
      self.chosenParts = []
      Task { @MainActor in self.hud.hide() }
    }
  }
}
