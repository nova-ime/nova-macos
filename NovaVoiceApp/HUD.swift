// Non-activating floating dictation HUD pill shown while speaking or finalizing.
// Minimal native macOS capsule with live 5-bar waveform (no mic icon).
import AppKit
import SwiftUI

@MainActor
final class VoiceHUDState: ObservableObject {
  @Published var status = "正在听写…"
  @Published var preview = ""
  @Published var level: CGFloat = 0
  @Published var isProcessing = false
  @Published var isError = false
}

private struct WaveformBars: View {
  let level: CGFloat
  let isProcessing: Bool
  private let weights: [CGFloat] = [0.45, 0.85, 1.0, 0.75, 0.5]
  private let tint = Color(red: 0.04, green: 0.53, blue: 0.49)

  var body: some View {
    HStack(spacing: 3) {
      ForEach(0..<weights.count, id: \.self) { idx in
        let amp = isProcessing ? 0.35 : min(1.0, max(0.18, level * 4.2 * weights[idx]))
        Capsule()
          .fill(tint.opacity(isProcessing ? 0.55 : 0.92))
          .frame(width: 3, height: 5 + amp * 15)
          .animation(.easeOut(duration: 0.09), value: amp)
      }
    }
    .frame(width: 28, height: 22)
  }
}

private struct VoiceHUDView: View {
  @ObservedObject var state: VoiceHUDState

  var body: some View {
    HStack(spacing: 11) {
      if state.isError {
        Circle()
          .fill(Color.orange)
          .frame(width: 8, height: 8)
          .padding(.horizontal, 6)
      } else {
        WaveformBars(level: state.level, isProcessing: state.isProcessing)
      }
      VStack(alignment: .leading, spacing: 2) {
        Text(state.status)
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(.secondary)
        if !state.preview.isEmpty {
          Text(state.preview)
            .font(.system(size: 14))
            .lineLimit(2)
            .truncationMode(.head)
        }
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
    .frame(minWidth: 220, maxWidth: 420)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
  }
}

@MainActor
final class VoiceHUD {
  let state = VoiceHUDState()
  private var panel: NSPanel?

  func show() {
    if panel == nil {
      let p = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 320, height: 54),
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered,
        defer: false
      )
      p.isFloatingPanel = true
      p.level = .statusBar
      p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
      p.backgroundColor = .clear
      p.isOpaque = false
      p.hasShadow = true
      p.ignoresMouseEvents = true
      p.contentView = NSHostingView(rootView: VoiceHUDView(state: state))
      panel = p
    }
    reposition()
    panel?.orderFrontRegardless()
  }

  func hide() {
    panel?.orderOut(nil)
  }

  private func reposition() {
    guard let p = panel, let screen = NSScreen.main ?? NSScreen.screens.first else { return }
    let vis = screen.visibleFrame
    let w: CGFloat = 340
    let h: CGFloat = state.preview.isEmpty ? 46 : 66
    p.setFrame(NSRect(x: vis.midX - w / 2, y: vis.minY + 48, width: w, height: h), display: true)
  }
}
