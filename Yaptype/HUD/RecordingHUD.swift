import AppKit
import SwiftUI

@MainActor
final class HUDController {
    static let shared = HUDController()

    private var panel: NSPanel?
    private var host: NSHostingView<RecordingHUD>?
    private var model = HUDModel()
    private let hudSize = NSSize(width: 244, height: 44)

    func show(phase: DictationPhase, level: Float, elapsedSeconds: Int = 0) {
        if phase == .recording, model.phase == .recording, panel?.isVisible == true {
            model.level = level
            return
        }
        model.phase = phase
        model.level = level
        model.elapsedSeconds = elapsedSeconds
        model.onTap = { DictationPipeline.shared.cancel() }
        if panel == nil {
            makePanel()
        }
        position()
        panel?.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
        model.phase = .idle
        model.level = 0
        model.elapsedSeconds = 0
    }

    private func makePanel() {
        let view = NSHostingView(rootView: RecordingHUD(model: model))
        view.frame = NSRect(origin: .zero, size: hudSize)
        host = view

        let panel = NSPanel(
            contentRect: view.frame,
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.contentView = view
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.ignoresMouseEvents = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isReleasedWhenClosed = false
        self.panel = panel
    }

    private func position() {
        guard let panel, let screen = NSScreen.main else { return }
        let size = hudSize
        panel.setContentSize(size)
        let x = screen.visibleFrame.midX - size.width / 2
        let y = screen.visibleFrame.minY + 22
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
    }
}

@MainActor
final class HUDModel: ObservableObject {
    @Published var phase: DictationPhase = .idle
    @Published var level: Float = 0
    @Published var elapsedSeconds: Int = 0
    var onTap: (() -> Void)?
}

struct RecordingHUD: View {
    @ObservedObject var model: HUDModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 4) {
            Button {
                if model.phase == .recording { DictationPipeline.shared.finishRecording() }
                else if case .error = model.phase { model.onTap?() }
            } label: {
                HStack(spacing: 8) {
                    statusGlyph
                    Text(title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(YaptypeTheme.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                    if model.phase == .recording {
                        Image(systemName: "stop.fill").foregroundStyle(YaptypeTheme.ink)
                    }
                }
                .frame(height: 40)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(model.phase == .recording ? "Finish dictation" : title)
            .help(helpText)
            Button { model.onTap?() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(YaptypeTheme.muted)
                    .frame(width: 30, height: 36)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Cancel dictation")
            .help("Cancel (Esc)")
        }
        .buttonStyle(.plain)
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .frame(width: 244, height: 44)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 1).allowsHitTesting(false))
    }

    private var title: String {
        switch model.phase {
        case .recording: "Listening"
        case .preparing: "Preparing"
        case .transcribing: "Transcribing"
        case .rewriting: "Cleaning"
        case .inserting: "Inserting"
        case .error(let message): message
        case .idle: "Ready"
        }
    }

    private var helpText: String {
        switch model.phase {
        case .recording: "Click to finish dictation. Press Esc to cancel."
        case .rewriting: "Cleaning grammar. Click to cancel."
        case .error(let message): message
        default: "Click or press Esc to dismiss."
        }
    }

    private var statusGlyph: some View {
        ZStack {
            Circle()
                .fill(indicatorColor.opacity(0.16))
                .frame(width: 24, height: 24)
            switch model.phase {
            case .recording:
                HStack(spacing: 1.5) {
                    ForEach(0..<5) { index in
                        let gain = CGFloat(12 - abs(index - 2) * 4)
                        Capsule().fill(YaptypeTheme.green)
                            .frame(width: 2, height: 4 + gain * (reduceMotion ? 0.6 : CGFloat(model.level)))
                    }
                }
                .animation(reduceMotion ? nil : .linear(duration: 0.06), value: model.level)
            case .rewriting:
                Image(systemName: "sparkles")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(YaptypeTheme.orange)
            case .transcribing:
                Image(systemName: "waveform")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(YaptypeTheme.ink)
            case .preparing:
                Image(systemName: "hourglass")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(YaptypeTheme.ink)
            case .inserting:
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(YaptypeTheme.green)
            case .error:
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.orange)
            case .idle:
                Circle()
                    .fill(YaptypeTheme.muted)
                    .frame(width: 8, height: 8)
            }
        }
        .frame(width: 24, height: 24)
    }

    private var indicatorColor: Color {
        switch model.phase {
        case .recording, .inserting: YaptypeTheme.green
        case .rewriting: YaptypeTheme.orange
        case .error: .orange
        default: YaptypeTheme.ink
        }
    }
}
