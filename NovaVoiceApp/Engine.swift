// Persistent native C++ NovaVoiceEngine bridge + streaming dictation session.
import Foundation

struct VoicePaths {
  let userDir: URL
  let sharedSupport: URL
  let frameworksDir: URL
  let engineBinary: URL

  var modelsDir: URL {
    if let env = ProcessInfo.processInfo.environment["NOVA_VOICE_MODELS_DIR"], !env.isEmpty {
      return URL(fileURLWithPath: env)
    }
    return userDir.appendingPathComponent("plugins/nova-voice-pack")
  }

  var hasVoiceModels: Bool {
    let fm = FileManager.default
    return fm.fileExists(atPath: modelsDir.appendingPathComponent("model.int8.onnx").path) &&
           fm.fileExists(atPath: modelsDir.appendingPathComponent("tokens.txt").path) &&
           fm.fileExists(atPath: modelsDir.appendingPathComponent("silero_vad.onnx").path)
  }

  var lmLargePath: String {
    let p = userDir.appendingPathComponent("plugins/nova-1-large/model.gguf").path
    if FileManager.default.fileExists(atPath: p) { return p }
    return modelsDir.appendingPathComponent("large.gguf").path
  }

  var lmUltraPath: String {
    let p = userDir.appendingPathComponent("plugins/nova-1-ultra/model.gguf").path
    if FileManager.default.fileExists(atPath: p) { return p }
    return modelsDir.appendingPathComponent("ultra.gguf").path
  }

  var charmapPath: String {
    sharedSupport.appendingPathComponent("nova_lm/charmap.tsv").path
  }

  var ggmlBackendsPath: String {
    frameworksDir.appendingPathComponent("rime-plugins/nova-lm").path
  }
}

final class VoiceEngineClient {
  struct Selection: Decodable {
    let useAlt: Bool
    let reason: String
    let peak: Double?
    let text: String?
  }
  struct Transcript: Decodable {
    let raw: String
    let alternate: String?
    let routed: Bool?
    let prevSelection: Selection?
    let error: String?
  }
  struct Polished: Decodable {
    let text: String
    let ms: Double
  }

  private let paths: VoicePaths
  private var process: Process?
  private let lock = NSLock()

  init(paths: VoicePaths) { self.paths = paths }

  func stop() {
    lock.lock()
    let old = process
    process = nil
    lock.unlock()
    if let old, old.isRunning { old.terminate() }
  }

  private func ensureRunning() throws -> Process {
    lock.lock()
    defer { lock.unlock() }
    if let p = process, p.isRunning { return p }
    guard paths.hasVoiceModels else {
      throw NSError(domain: "NovaVoice", code: 2, userInfo: [NSLocalizedDescriptionKey: "未安装语音模型包"])
    }
    let p = Process()
    p.executableURL = paths.engineBinary
    p.arguments = [
      "--models-dir", paths.modelsDir.path,
      "--ggml-backends", paths.ggmlBackendsPath,
      "--charmap", paths.charmapPath,
      "--lm-large", paths.lmLargePath,
      "--lm-ultra", paths.lmUltraPath,
    ]
    p.standardInput = Pipe()
    p.standardOutput = Pipe()
    p.standardError = FileHandle.nullDevice
    try p.run()
    let out = p.standardOutput as! Pipe
    let readyData = try readLine(out)
    struct Ready: Decodable { let ready: Bool }
    guard (try? JSONDecoder().decode(Ready.self, from: readyData).ready) == true else {
      p.terminate()
      throw NSError(domain: "NovaVoice", code: 3, userInfo: [NSLocalizedDescriptionKey: "语音引擎启动失败"])
    }
    process = p
    return p
  }

  private func readLine(_ pipe: Pipe) throws -> Data {
    var data = Data()
    while data.count < 4 * 1024 * 1024 {
      let chunk = pipe.fileHandleForReading.availableData
      if chunk.isEmpty { break }
      data.append(chunk)
      if data.last == 10 { return data }
    }
    throw NSError(domain: "NovaVoice", code: 4, userInfo: [NSLocalizedDescriptionKey: "引擎连接中断"])
  }

  func preencode(_ samples: [Float], reset: Bool) {
    guard samples.count <= 480_000, let p = try? ensureRunning(),
          let inp = p.standardInput as? Pipe, let out = p.standardOutput as? Pipe else { return }
    guard var bytes = try? JSONEncoder().encode(["preencode": samples.count, "reset": reset ? 1 : 0]) else { return }
    bytes.append(10)
    samples.withUnsafeBytes { bytes.append(contentsOf: $0) }
    try? inp.fileHandleForWriting.write(contentsOf: bytes)
    _ = try? readLine(out)
  }

  func recognize(_ samples: [Float], tail: Bool, streamX: Bool, ultra: Bool, custom: String,
                 pending: (raw: String, alt: String, left: String)?) throws -> Transcript {
    let p = try ensureRunning()
    guard let inp = p.standardInput as? Pipe, let out = p.standardOutput as? Pipe else {
      throw NSError(domain: "NovaVoice", code: 5, userInfo: nil)
    }
    struct Req: Encodable {
      let samples: Int
      let vad = true
      let adaptive = true
      let ultra: Bool
      let tail: Bool
      let streamX: Bool
      let custom: String
      let pendingRaw: String?
      let pendingAlt: String?
      let pendingLeft: String?
    }
    let req = Req(samples: samples.count, ultra: ultra, tail: tail, streamX: streamX, custom: custom,
                  pendingRaw: pending?.raw, pendingAlt: pending?.alt, pendingLeft: pending?.left)
    var bytes = try JSONEncoder().encode(req)
    bytes.append(10)
    samples.withUnsafeBytes { bytes.append(contentsOf: $0) }
    try inp.fileHandleForWriting.write(contentsOf: bytes)
    let resp = try readLine(out)
    struct Err: Decodable { let error: String }
    if let e = try? JSONDecoder().decode(Err.self, from: resp) {
      throw NSError(domain: "NovaVoice", code: 10, userInfo: [NSLocalizedDescriptionKey: e.error])
    }
    return try JSONDecoder().decode(Transcript.self, from: resp)
  }

  func select(raw: String, alt: String, left: String, right: String, ultra: Bool, custom: String) throws -> Selection {
    let p = try ensureRunning()
    guard let inp = p.standardInput as? Pipe, let out = p.standardOutput as? Pipe else {
      throw NSError(domain: "NovaVoice", code: 5, userInfo: nil)
    }
    struct Pair: Encodable { let raw, alt, left, right, custom: String; let ultra: Bool }
    var bytes = try JSONEncoder().encode(["semantic": Pair(raw: raw, alt: alt, left: left, right: right, custom: custom, ultra: ultra)])
    bytes.append(10)
    try inp.fileHandleForWriting.write(contentsOf: bytes)
    return try JSONDecoder().decode(Selection.self, from: try readLine(out))
  }

  func polish(_ parts: [String], final: Bool) -> String {
    guard let p = try? ensureRunning(),
          let inp = p.standardInput as? Pipe, let out = p.standardOutput as? Pipe else {
      return parts.joined()
    }
    struct Req: Encodable { let parts: [String]; let final: Bool }
    guard var bytes = try? JSONEncoder().encode(["polish": Req(parts: parts, final: final)]) else {
      return parts.joined()
    }
    bytes.append(10)
    try? inp.fileHandleForWriting.write(contentsOf: bytes)
    guard let data = try? readLine(out),
          let res = try? JSONDecoder().decode(Polished.self, from: data) else {
      return parts.joined()
    }
    return res.text
  }
}
