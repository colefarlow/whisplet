import SwiftUI

/// Compact live indicator. Text that was not pasted stays a pill that says why
/// and where it went; only a failure expands to a card. The panel stays
/// non-activating so it never steals an editor's focus.
struct HUDView: View {
    @Bindable var coordinator: SessionCoordinator
    var onShowRecovery: () -> Void = {}
    var onCopyText: (String) -> Void = { _ in }
    var onClose: () -> Void = {}
    var onHoverChanged: (Bool) -> Void = { _ in }
    var onSizeChanged: (CGSize) -> Void = { _ in }
    @State private var copied = false

    private static let pill = Color(rgb: 0x151515)
    private static let dim = Color(rgb: 0x9C9995)
    private static let readout = Color(rgb: 0xCFCCC8)

    var body: some View {
        Group {
            switch coordinator.phase {
            case .needsAttention(let recovery) where recovery.isTranscriptionReady: savedPill(recovery)
            case .needsAttention(let recovery): resultCard(recovery)
            case .delivered(let message):
                HStack(spacing: 10) {
                    Image(systemName: "checkmark").foregroundStyle(W.success)
                    Text(message).wUI(12).foregroundStyle(Self.readout)
                }
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(Capsule().fill(Self.pill))
            case .idle, .listening, .transcribing, .cleaning: activityPill
            }
        }
        .fixedSize()
        .background(GeometryReader { proxy in
            Color.clear.preference(key: HUDSizePreference.self, value: proxy.size)
        })
        .onPreferenceChange(HUDSizePreference.self, perform: onSizeChanged)
        .onHover(perform: onHoverChanged)
        .onChange(of: coordinator.phase) { _, _ in copied = false }
    }

    private var activityPill: some View {
        Group {
            if coordinator.phase == .transcribing || coordinator.phase == .cleaning {
                ProgressView().controlSize(.mini).tint(Self.readout)
                    .frame(width: 54, height: 14)
            } else {
                WaveformBars(level: coordinator.level, phase: coordinator.phase)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(Capsule().fill(Self.pill))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(activityDescription)
    }

    private func savedPill(_ recovery: Recovery) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "doc.text").foregroundStyle(Self.dim)
            Text(recovery.detail).wUI(12).foregroundStyle(Self.readout)
                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                .frame(width: 270, alignment: .leading)
            Button("View details", action: onShowRecovery)
                .buttonStyle(.plain).font(WFont.ui(12, .medium)).foregroundStyle(.white)
            closeButton
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 18).fill(Self.pill))
    }

    private var closeButton: some View {
        Button(action: onClose) {
            Image(systemName: "xmark").font(.system(size: 10))
                .frame(width: 22, height: 22)
                .overlay(Circle().stroke(Self.dim.opacity(0.5)))
        }
        .buttonStyle(.plain).foregroundStyle(Self.readout)
        .accessibilityLabel("Dismiss result")
    }

    private func resultCard(_ recovery: Recovery) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "waveform").font(.system(size: 13)).foregroundStyle(.white)
                Spacer(minLength: 4)
                Text(recovery.headline).wUI(11).foregroundStyle(Self.dim).lineLimit(1)
                closeButton
            }
            Text(recovery.text.isEmpty ? recovery.detail : recovery.text)
                .wUI(14).foregroundStyle(Self.readout)
                .lineLimit(4).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                Button("View details", action: onShowRecovery)
                    .buttonStyle(.plain).font(WFont.ui(12)).foregroundStyle(Self.dim)
                Spacer()
                if !recovery.text.isEmpty {
                    Button {
                        onCopyText(recovery.text)
                        copied = true
                    } label: {
                        HStack(spacing: 5) {
                            if copied { Image(systemName: "checkmark") }
                            Text(copied ? "Copied" : "Copy")
                        }
                        .font(WFont.ui(12, .medium))
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color(rgb: 0x555550)))
                    }
                    .buttonStyle(.plain).foregroundStyle(.white)
                }
            }
        }
        .padding(14)
        .frame(width: 360)
        .background(RoundedRectangle(cornerRadius: 18).fill(Self.pill))
    }

    private var activityDescription: String {
        switch coordinator.phase {
        case .listening(let elapsed): return "Recording \(Self.clock(elapsed))"
        case .transcribing: return "Transcribing on this Mac"
        case .cleaning: return "Cleaning up"
        default: return "Ready"
        }
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let whole = Int(seconds)
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }
}

private struct HUDSizePreference: PreferenceKey {
    static var defaultValue = CGSize.zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) { value = nextValue() }
}

/// Fourteen bars. Height follows the real input level while listening, and sits
/// flat otherwise — it is a level meter, not decoration.
private struct WaveformBars: View {
    let level: Float
    let phase: SessionPhase

    private static let count = 14

    var body: some View {
        HStack(alignment: .center, spacing: 3) {
            ForEach(0..<Self.count, id: \.self) { index in
                Capsule()
                    .fill(colour)
                    .frame(width: 2, height: height(index))
            }
        }
        .frame(height: 14)
        .animation(.easeOut(duration: 0.08), value: level)
    }

    private var colour: Color {
        switch phase {
        case .listening: return W.accent
        case .transcribing, .cleaning: return Color(rgb: 0x9C9995)
        case .delivered: return W.success
        default: return Color(rgb: 0x4A4845)
        }
    }

    private func height(_ index: Int) -> CGFloat {
        guard case .listening = phase else { return 2 }
        // A fixed envelope across the bars so the middle reads loudest, scaled
        // by the measured level.
        let centre = Double(Self.count - 1) / 2
        let distance = abs(Double(index) - centre) / centre
        let envelope = 1 - (distance * 0.55)
        return max(2, CGFloat(Double(level) * envelope) * 12)
    }
}
