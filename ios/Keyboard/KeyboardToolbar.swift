import SwiftUI
#if KEYBOARD_RENDERING_TESTS
@testable import WhispletIOS
#endif

/// The three reference toolbar states, shared by dictation here and dictation in the app.
struct KeyboardToolbar: View {
    @Environment(\.openURL) private var openURL
    var phase: SessionPhase?
    var startedAt: Date?
    var enabled: Bool
    var stopping: Bool
    /// Nil when the app has not shared one.
    var style: String?
    var processingSeconds: Double? = nil
    var wordCount: Int? = nil
    var canUndo: Bool
    var canRedo: Bool
    var prepare: () -> URL?
    var completed: (Bool) -> Void
    var primary: () -> Void
    var cancel: () -> Void
    var undo: () -> Void
    var redo: () -> Void
    var sessionActive: Bool = false
    var endSession: () -> Void = {}
    /// The microphone is opening in this keyboard.
    var starting = false
    var staysHere = false
    private let ink = Color(red: 21/255, green: 21/255, blue: 21/255)
    /// Icons that sit directly on the keyboard.
    private let bareInk = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? .white : UIColor(red: 21/255, green: 21/255, blue: 21/255, alpha: 1)
    })
    /// Near black, lifted in dark mode so the button still stands out.
    private let microphoneFill = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 0.36, alpha: 1) : UIColor(red: 21/255, green: 21/255, blue: 21/255, alpha: 1)
    })
    private let blue = Color(red: 7/255, green: 89/255, blue: 218/255)

    var body: some View {
        HStack(spacing: 8) {
            if starting || phase == .recording || phase == .processing || phase == .ready {
                icon("xmark", label: "Cancel", action: cancel)
                HStack(spacing: 12) {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 13))
                        .frame(width: 30, height: 30)
                        .background(blue, in: Circle())
                    if phase == .recording {
                        Image(systemName: "waveform")
                            .font(.system(size: 26))
                            .foregroundStyle(blue)
                            .accessibilityLabel("Recording active")
                        Spacer(minLength: 0)
                        if let startedAt { Text(startedAt, style: .timer).monospacedDigit().font(.system(size: 11, design: .monospaced)) }
                    } else {
                        Text(starting ? "Starting…" : phase == .ready ? "Ready to insert" : "Processing…")
                            .font(.custom("Archivo-Regular", size: 13))
                        Spacer(minLength: 0)
                    }
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: 44)
                .background(ink, in: Capsule())
                Button(action: primary) {
                    Image(systemName: phase == .ready ? "arrow.down.to.line" : "checkmark")
                        .font(.system(size: 23))
                        .foregroundStyle(.white)
                        .frame(width: 46, height: 46)
                        .background(blue, in: Circle())
                }
                .disabled(starting || phase == .processing || stopping)
                .accessibilityLabel(phase == .ready ? "Insert" : "Stop dictation")
            } else {
                Menu {
                    Button("Undo", systemImage: "arrow.uturn.backward", action: undo).disabled(!canUndo)
                    Button("Redo", systemImage: "arrow.uturn.forward", action: redo).disabled(!canRedo)
                    Button("Add Word", systemImage: "plus") { open("dictionary") }
                    Button(styleTitle, systemImage: "textformat") { open("style") }
                    Button("Settings", systemImage: "gearshape") { open("settings") }
                    if sessionActive { Button("End microphone session", systemImage: "mic.slash", action: endSession) }
                } label: {
                    Image(systemName: "line.3.horizontal").font(.system(size: 21, weight: .medium))
                        // The reference draws it narrower, taller and a point further right than the symbol.
                        .scaleEffect(x: 59/63, y: 40/33).offset(x: 1)
                        .frame(width: 30, height: 30)
                        .overlay(alignment: .topTrailing) { if sessionActive { Circle().fill(.blue).frame(width: 6, height: 6) } }
                        .frame(width: 44, height: 46)
                        .contentShape(Rectangle())
                }.accessibilityLabel(sessionActive ? "Microphone session on. Settings and End session" : "Whisplet settings")
                .accessibilityHint("Undo, Redo, Add Word, \(styleTitle), Settings\(sessionActive ? ", End microphone session" : "")")
                if phase == .inserted {
                    ViewThatFits(in: .horizontal) {
                        receipt(insertedDetail)
                        receipt("Inserted")
                        receipt(nil)
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(insertedDetail == "Inserted" ? "Inserted" : "Inserted, \(insertedDetail)")
                } else {
                    Spacer(minLength: 0)
                }
                Button { start() } label: {
                    Image(systemName: phase == .claimed ? "doc.text.magnifyingglass" : "mic.fill")
                        .font(.system(size: 22, weight: .regular))
                        .foregroundStyle(.white)
                        .frame(width: 46, height: 46)
                        .background(microphoneFill, in: Circle())
                }
                .disabled(!enabled)
                .accessibilityLabel(phase == .claimed ? "Review saved text" : phase == .inserted ? "Start another dictation" : "Start")
                .accessibilityHint(staysHere ? "Turns on the microphone in this keyboard" : "Opens Whisplet to activate the microphone")
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(bareInk)
        .frame(height: 46)
        // Up to 7 points of space below, given up first on a short display. In 63 points the controls center at 28.
        .frame(minHeight: 46, maxHeight: 53, alignment: .top)
    }

    private var styleTitle: String { style.map { "Writing Style: \($0)" } ?? "Writing Style" }

    private var insertedDetail: String {
        guard let processingSeconds, let wordCount else { return "Inserted" }
        return String(format: "%.2fs · %d w", processingSeconds, wordCount)
    }

    private func start() {
        guard let url = prepare() else { return }
        openURL(url, completion: completed)
    }
    private func open(_ destination: String) {
        guard let url = URL(string: "whisplet-local://\(destination)") else { return }
        openURL(url, completion: completed)
    }
    private func icon(_ name: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 18, weight: .regular))
                .frame(width: 30, height: 44)
                .contentShape(Rectangle())
        }.accessibilityLabel(label)
    }
    private func receipt(_ text: String?) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            if let text { Text(text).monospacedDigit().lineLimit(1) }
        }
        .font(.system(size: 12))
        .foregroundStyle(Color(uiColor: .label))
    }
}
