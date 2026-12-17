//
//  NovaSkin.swift
//  Nova Squirrel
//
//  静态皮肤（L3 Skin）的 macOS 原生解码、750ms 空帧复用缓存与 CoreGraphics 绘制层。
//  几何计算 100% 委托给 nova-ui（nova_skin.h / skin_plan.cc），此处只负责：
//    1. 校验 manifest.yaml / theme.yaml / skin.yaml / PNG 的常规文件属性、大小预算与 SHA-256；
//    2. 后台队列 ImageIO 预解码（不阻塞首帧出字）；
//    3. 750ms 短暂空帧缓存复用（连续空帧不续期，换肤或超时立即释放）；
//    4. 物理像素对齐的九宫格切片与前后景装饰绘制。
//

import AppKit
import ImageIO

struct NovaSkinLayout {
  struct DrawCommand {
    let image: CGImage
    let srcRect: CGRect
    let dstRect: NSRect
    let opacity: CGFloat
    let isFramePatch: Bool
  }

  let extra: NSEdgeInsets
  let frameRect: NSRect
  let commands: [DrawCommand]

  // 在 isFlipped == true 的视图坐标系（已平移至 contentOrigin）中绘制。
  func draw(in ctx: CGContext, contentOrigin: NSPoint, backingScale: CGFloat) {
    let scale = max(backingScale, 1.0)
    func snap(_ v: CGFloat, origin: CGFloat) -> CGFloat {
      ((v + origin) * scale).rounded() / scale - origin
    }

    for cmd in commands {
      guard cmd.opacity > 0, cmd.dstRect.width > 0, cmd.dstRect.height > 0 else { continue }
      var dst = cmd.dstRect
      if cmd.isFramePatch {
        let minX = snap(dst.minX, origin: contentOrigin.x)
        let maxX = snap(dst.maxX, origin: contentOrigin.x)
        let minY = snap(dst.minY, origin: contentOrigin.y)
        let maxY = snap(dst.maxY, origin: contentOrigin.y)
        dst = NSRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        if dst.width <= 0 || dst.height <= 0 { continue }
      }

      let fullW = CGFloat(cmd.image.width)
      let fullH = CGFloat(cmd.image.height)
      let isFull = cmd.srcRect.origin.x <= 0.5 && cmd.srcRect.origin.y <= 0.5
        && abs(cmd.srcRect.width - fullW) <= 0.5 && abs(cmd.srcRect.height - fullH) <= 0.5
      let drawImage: CGImage
      if isFull {
        drawImage = cmd.image
      } else {
        guard let cropped = cmd.image.cropping(to: cmd.srcRect) else { continue }
        drawImage = cropped
      }

      ctx.saveGState()
      ctx.setAlpha(cmd.opacity)
      ctx.interpolationQuality = .default
      // NovaView.isFlipped == true，CGContext.draw 默认按正向 y 向上贴图，需局部翻转。
      ctx.translateBy(x: 0, y: dst.minY + dst.maxY)
      ctx.scaleBy(x: 1, y: -1)
      ctx.draw(drawImage, in: dst)
      ctx.restoreGState()
    }
  }
}

final class NovaSkinAsset {
  private let spec: OpaquePointer
  private let images: [CGImage]
  private let sizes: [NovaSkinImageSize]

  private static let maxManifestBytes = 65_536
  private static let maxThemeBytes = 65_536
  private static let maxSkinBytes = Int(NOVA_SKIN_MAX_BYTES)
  private static let maxPngBytes = 8 * 1024 * 1024
  private static let maxEdge = Int(NOVA_SKIN_MAX_EDGE)
  private static let maxPixels = Int(NOVA_SKIN_MAX_TOTAL_PIXELS)
  private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

  private init(spec: OpaquePointer, images: [CGImage], sizes: [NovaSkinImageSize]) {
    self.spec = spec
    self.images = images
    self.sizes = sizes
  }

  deinit {
    nova_skin_spec_free(spec)
  }

  func arrange(regions: NovaUIRegions) -> NovaSkinLayout? {
    var reg = regions
    let handle = sizes.withUnsafeBufferPointer { buf -> OpaquePointer? in
      guard let base = buf.baseAddress else { return nil }
      return nova_skin_arrange(spec, base, Int32(buf.count), &reg)
    }
    guard let handle, let plan = nova_skin_plan_view(handle)?.pointee else { return nil }
    defer { nova_skin_plan_free(handle) }

    var cmds = [NovaSkinLayout.DrawCommand]()
    cmds.reserveCapacity(Int(plan.cmd_count))
    for i in 0..<Int(plan.cmd_count) {
      let c = plan.cmds[i]
      let idx = Int(c.image_index)
      guard idx >= 0 && idx < images.count else { return nil }
      cmds.append(.init(
        image: images[idx],
        srcRect: CGRect(x: c.src_rect.x, y: c.src_rect.y, width: c.src_rect.width, height: c.src_rect.height),
        dstRect: NSRect(x: c.dst_rect.x, y: c.dst_rect.y, width: c.dst_rect.width, height: c.dst_rect.height),
        opacity: CGFloat(c.opacity),
        isFramePatch: c.is_frame_patch != 0
      ))
    }
    let extra = NSEdgeInsets(top: CGFloat(plan.extra.top), left: CGFloat(plan.extra.left),
                             bottom: CGFloat(plan.extra.bottom), right: CGFloat(plan.extra.right))
    let frame = NSRect(x: plan.frame_rect.x, y: plan.frame_rect.y,
                       width: plan.frame_rect.width, height: plan.frame_rect.height)
    return NovaSkinLayout(extra: extra, frameRect: frame, commands: cmds)
  }

  /// 检查 theme.yaml 同目录是否存在常规文件 skin.yaml（不跟随符号链接）。
  static func hasSkinFile(themePath: String) -> Bool {
    let url = URL(fileURLWithPath: themePath)
    guard url.lastPathComponent == "theme.yaml" else { return false }
    let skinPath = url.deletingLastPathComponent().appendingPathComponent("skin.yaml").path
    return isRegularNonSymlink(path: skinPath)
  }

  /// 在任意线程安全执行：校验 SHA-256、解析 skin.yaml 并在 CPU 端预解码全部 PNG。
  static func loadVerified(themePath: String) -> NovaSkinAsset? {
    let themeURL = URL(fileURLWithPath: themePath)
    guard themeURL.lastPathComponent == "theme.yaml" else { return nil }
    let dirURL = themeURL.deletingLastPathComponent()
    guard isDirectoryNonSymlink(path: dirURL.path) else { return nil }

    let manifestPath = dirURL.appendingPathComponent("manifest.yaml").path
    let skinPath = dirURL.appendingPathComponent("skin.yaml").path
    guard let manifestData = readRegularFile(path: manifestPath, limit: maxManifestBytes),
          let manifestText = String(data: manifestData, encoding: .utf8),
          let themeData = readRegularFile(path: themePath, limit: maxThemeBytes),
          String(data: themeData, encoding: .utf8) != nil,
          let skinData = readRegularFile(path: skinPath, limit: maxSkinBytes),
          let skinText = String(data: skinData, encoding: .utf8)
    else { return nil }

    let (manifest, parseErrors) = NovaManifest.parse(manifestText)
    guard parseErrors.isEmpty,
          manifest["type"] == "theme",
          let hashes = manifest.maps["files"],
          hashes["theme.yaml"]?.lowercased() == NovaSHA256.hex(themeData),
          hashes["skin.yaml"]?.lowercased() == NovaSHA256.hex(skinData)
    else { return nil }

    guard let spec = nova_skin_spec_parse(skinText, nil, 0) else { return nil }
    let imageCount = Int(nova_skin_spec_image_count(spec))
    guard imageCount > 0 else {
      nova_skin_spec_free(spec)
      return nil
    }

    var images = [CGImage]()
    var sizes = [NovaSkinImageSize]()
    images.reserveCapacity(imageCount)
    sizes.reserveCapacity(imageCount)
    var totalBytes = 0
    var totalPixels = 0

    for idx in 0..<imageCount {
      guard let cName = nova_skin_spec_image_name(spec, Int32(idx)) else {
        nova_skin_spec_free(spec)
        return nil
      }
      let name = String(cString: cName)
      guard let expectedHash = hashes[name]?.lowercased() else {
        nova_skin_spec_free(spec)
        return nil
      }
      let remainingBytes = maxPngBytes - totalBytes
      guard remainingBytes > 0,
            let pngData = readRegularFile(path: dirURL.appendingPathComponent(name).path, limit: remainingBytes),
            pngData.count >= 8,
            Array(pngData.prefix(8)) == pngSignature,
            NovaSHA256.hex(pngData) == expectedHash,
            let cgImage = decodePNG(pngData),
            cgImage.width > 0 && cgImage.height > 0,
            cgImage.width <= maxEdge && cgImage.height <= maxEdge
      else {
        nova_skin_spec_free(spec)
        return nil
      }
      totalBytes += pngData.count
      totalPixels += cgImage.width * cgImage.height
      if totalBytes > maxPngBytes || totalPixels > maxPixels {
        nova_skin_spec_free(spec)
        return nil
      }
      images.append(cgImage)
      sizes.append(NovaSkinImageSize(width: Int32(cgImage.width), height: Int32(cgImage.height)))
    }

    return NovaSkinAsset(spec: spec, images: images, sizes: sizes)
  }

  private static func decodePNG(_ data: Data) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    let options: [CFString: Any] = [
      kCGImageSourceShouldCache: true,
      kCGImageSourceShouldCacheImmediately: true
    ]
    return CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
  }

  private static func isRegularNonSymlink(path: String) -> Bool {
    var st = stat()
    return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG
  }

  private static func isDirectoryNonSymlink(path: String) -> Bool {
    var st = stat()
    return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
  }

  private static func readRegularFile(path: String, limit: Int) -> Data? {
    var st = stat()
    guard lstat(path, &st) == 0,
          (st.st_mode & S_IFMT) == S_IFREG,
          st.st_size > 0,
          st.st_size <= limit
    else { return nil }
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: [.mappedIfSafe]),
          data.count == Int(st.st_size)
    else { return nil }
    return data
  }
}

/// 面板级静态皮肤生命周期控制器：异步后台解码 + 750ms 短暂空白缓存复用。
final class NovaSkinController {
  private struct Stamp: Equatable {
    let theme: TimeInterval
    let manifest: TimeInterval
    let skin: TimeInterval
  }

  private static let decodeQueue = DispatchQueue(label: "im.nova.squirrel.skin-decode", qos: .userInitiated)
  private static let blankRetentionSeconds: TimeInterval = 0.75
  private static let stampPollInterval: TimeInterval = 1.0

  private var activePath: String?
  private var activeStamp: Stamp?
  private var lastStampCheck: TimeInterval = 0
  private var loaded: NovaSkinAsset?
  private var revision: UInt64 = 0
  private var retentionTimer: Timer?

  deinit {
    retentionTimer?.invalidate()
  }

  /// 获取当前主题已就绪的静态皮肤；若尚未解码则返回 nil（首帧用基础主题）并后台排队解码。
  func asset(for themePath: String?, onReady: @escaping () -> Void) -> NovaSkinAsset? {
    cancelRetentionTimer()
    guard let themePath else {
      release()
      return nil
    }
    let now = ProcessInfo.processInfo.systemUptime
    if themePath == activePath {
      if now - lastStampCheck < Self.stampPollInterval {
        return loaded
      }
      lastStampCheck = now
      let stamp = Self.readStamp(themePath: themePath)
      if stamp == activeStamp {
        return loaded
      }
      activeStamp = stamp
    } else {
      activePath = themePath
      activeStamp = Self.readStamp(themePath: themePath)
      lastStampCheck = now
    }

    // 路径或时间戳变更：立即丢弃旧皮肤并启动新修订后台解码。
    loaded = nil
    revision &+= 1
    let currentRevision = revision
    Self.decodeQueue.async { [weak self] in
      let asset = NovaSkinAsset.loadVerified(themePath: themePath)
      DispatchQueue.main.async {
        guard let self, self.revision == currentRevision else { return }
        self.loaded = asset
        if asset != nil {
          onReady()
        }
      }
    }
    return nil
  }

  /// 连续输入期间候选短暂为空时保留当前皮肤最多 750ms；连续空帧不续期。
  func scheduleBlankRetention() {
    guard retentionTimer == nil, loaded != nil || activePath != nil else { return }
    retentionTimer = Timer.scheduledTimer(withTimeInterval: Self.blankRetentionSeconds, repeats: false) { [weak self] _ in
      self?.release()
    }
  }

  /// 换肤、超时或销毁窗口时立即释放全部位图与挂起修订。
  func release() {
    cancelRetentionTimer()
    revision &+= 1
    loaded = nil
    activePath = nil
    activeStamp = nil
    lastStampCheck = 0
  }

  private func cancelRetentionTimer() {
    retentionTimer?.invalidate()
    retentionTimer = nil
  }

  private static func readStamp(themePath: String) -> Stamp {
    let dir = URL(fileURLWithPath: themePath).deletingLastPathComponent()
    func mtime(_ path: String) -> TimeInterval {
      var st = stat()
      guard lstat(path, &st) == 0 else { return 0 }
      return TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) * 1e-9
    }
    return Stamp(
      theme: mtime(themePath),
      manifest: mtime(dir.appendingPathComponent("manifest.yaml").path),
      skin: mtime(dir.appendingPathComponent("skin.yaml").path)
    )
  }
}
