// Low-latency microphone capture, 16 kHz resampling, and pause/quiet-frame segmentation.
import AVFoundation
import Foundation

struct AudioClip {
  let samples: [Float]
  let rate: Double

  func pcm16k() -> [Float] {
    guard !samples.isEmpty else { return [] }
    if rate == 16000 { return samples }
    guard let srcFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
          let dstFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false),
          let conv = AVAudioConverter(from: srcFmt, to: dstFmt),
          let inBuf = AVAudioPCMBuffer(pcmFormat: srcFmt, frameCapacity: AVAudioFrameCount(samples.count)) else {
      return samples
    }
    inBuf.frameLength = AVAudioFrameCount(samples.count)
    samples.withUnsafeBufferPointer { src in
      inBuf.floatChannelData![0].update(from: src.baseAddress!, count: samples.count)
    }
    let outCap = AVAudioFrameCount(ceil(Double(samples.count) * 16000.0 / rate)) + 64
    guard let outBuf = AVAudioPCMBuffer(pcmFormat: dstFmt, frameCapacity: outCap) else { return samples }
    var consumed = false
    var err: NSError?
    conv.convert(to: outBuf, error: &err) { _, status in
      if consumed { status.pointee = .endOfStream; return nil }
      consumed = true
      status.pointee = .haveData
      return inBuf
    }
    guard err == nil, outBuf.frameLength > 0 else { return samples }
    let ptr = outBuf.floatChannelData![0]
    return Array(UnsafeBufferPointer(start: ptr, count: Int(outBuf.frameLength)))
  }
}

struct PhraseSplitter {
  private var pending = [Float]()
  private var rate: Double?
  private var cursor = 0
  private var quiet = 0
  private var minimum: Float = .infinity
  private var boundary = 0

  var sampleRate: Double? { rate }
  func pendingSlice(from offset: Int) -> [Float] {
    guard offset < pending.count else { return [] }
    return Array(pending[offset...])
  }

  mutating func push(_ clip: AudioClip) -> [AudioClip] {
    guard (8000...192000).contains(clip.rate), rate == nil || rate == clip.rate else { return [] }
    rate = clip.rate
    pending.append(contentsOf: clip.samples)
    let frame = Int(clip.rate / 50)
    var ready = [AudioClip]()
    while cursor + frame <= pending.count {
      let end = cursor + frame
      var sum: Float = 0
      for i in cursor..<end { sum += pending[i] * pending[i] }
      let energy = sum / Float(frame)
      quiet = energy < 0.000016 ? quiet + 1 : 0
      cursor = end
      if cursor >= 400 * frame && energy <= minimum {
        minimum = energy
        boundary = cursor - frame / 2
      }
      let paused = cursor >= 150 * frame && quiet >= 20
      guard paused || cursor >= 500 * frame else { continue }
      let cut = paused ? cursor - 10 * frame : min(boundary, cursor - 10 * frame)
      ready.append(AudioClip(samples: Array(pending.prefix(cut)), rate: clip.rate))
      pending.removeFirst(cut)
      cursor = 0; quiet = 0; minimum = .infinity; boundary = 0
    }
    return ready
  }

  mutating func flush() -> AudioClip? {
    guard let rate, !pending.isEmpty else { return nil }
    defer { self = PhraseSplitter() }
    return AudioClip(samples: pending, rate: rate)
  }
}

final class MicCapture {
  private let engine = AVAudioEngine()
  private let lock = NSLock()
  private var running = false
  private var onChunk: ((AudioClip, Float) -> Void)?

  func start(onChunk: @escaping (AudioClip, Float) -> Void) throws {
    lock.lock()
    defer { lock.unlock() }
    if running { return }
    self.onChunk = onChunk
    let input = engine.inputNode
    let fmt = input.outputFormat(forBus: 0)
    guard fmt.sampleRate > 0, fmt.channelCount > 0 else {
      throw NSError(domain: "NovaVoice", code: 1, userInfo: [NSLocalizedDescriptionKey: "没有可用麦克风"])
    }
    let monoFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: fmt.sampleRate, channels: 1, interleaved: false)!
    input.removeTap(onBus: 0)
    input.installTap(onBus: 0, bufferSize: 1600, format: monoFmt) { [weak self] buf, _ in
      guard let self, let ch = buf.floatChannelData?[0] else { return }
      let n = Int(buf.frameLength)
      guard n > 0 else { return }
      let arr = Array(UnsafeBufferPointer(start: ch, count: n))
      var sum: Float = 0
      for v in arr { sum += v * v }
      let rms = sqrt(sum / Float(n))
      self.onChunk?(AudioClip(samples: arr, rate: fmt.sampleRate), rms)
    }
    engine.prepare()
    try engine.start()
    running = true
  }

  func stop() {
    lock.lock()
    defer { lock.unlock() }
    guard running else { return }
    engine.inputNode.removeTap(onBus: 0)
    engine.stop()
    running = false
    onChunk = nil
  }
}
