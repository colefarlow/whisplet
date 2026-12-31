import SwiftUI

/// This screen only says the microphone is ready after the runtime acknowledges startup.
struct KeyboardHandoffView: View {
    @Bindable var model: AppModel
    let dismiss: () -> Void

    var body: some View {
        // The swipe instruction must be visible without scrolling, so shrink the drawing first.
        ViewThatFits(in: .vertical) {
            content(illustration: 300)
            content(illustration: 140)
            ScrollView { content(illustration: nil) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(uiColor: .systemBackground))
        .safeAreaInset(edge: .bottom) {
            if model.phase == .recording {
                HStack {
                    Text("Swipe here")
                    Image(systemName: "arrow.right")
                    Spacer()
                    Image(systemName: "hand.draw")
                }
                .font(.headline)
                .foregroundStyle(.blue)
                .padding(20)
                .background(Color.blue.opacity(0.08))
                .accessibilityLabel("Swipe right across the bottom edge to return to your previous app")
            }
        }
        .interactiveDismissDisabled()
    }

    private func content(illustration: CGFloat?) -> some View {
        let roomy = illustration == 300
        return VStack(spacing: roomy ? 24 : 12) {
            Text(title)
                .font(.system(size: 42, weight: .medium, design: .serif))
                .multilineTextAlignment(.center)
            Text(detail)
                .font(.title3)
                .foregroundStyle(WhispletTheme.muted)
                .multilineTextAlignment(.center)
            if model.phase == .starting || model.phase == .processing || waiting {
                ProgressView()
            }
            if model.phase == .recording {
                if let illustration { SwipeBackIllustration().frame(height: illustration) }
                (Text(roomy ? "Swipe right across the\n" : "Swipe right across the ") + Text("bottom edge").foregroundColor(.blue) + Text(roomy ? "\nto continue" : " to continue"))
                    .font(.system(size: roomy ? 32 : 24, weight: .regular, design: .serif))
                    .multilineTextAlignment(.center)
                Button("Stop dictation") { Task { await model.stop() } }
                    .buttonStyle(.bordered)
            }
            if model.phase == .idle && !waiting && model.lastResult.isEmpty {
                if model.modelsReady {
                    Button(model.errorMessage == nil ? "Start dictation" : "Try again") { Task { await model.start(forKeyboard: true) } }
                        .buttonStyle(.borderedProminent)
                }
                Button("Back to Whisplet", action: dismiss)
                    .buttonStyle(.bordered)
            } else if model.phase == .idle && !model.lastResult.isEmpty {
                Button("Done", action: dismiss)
                    .buttonStyle(.bordered)
            } else {
                Button("Cancel") { Task { await model.cancel(); dismiss() } }
                    .foregroundStyle(WhispletTheme.muted)
            }
        }
        .padding(.horizontal, 32)
        .padding(.top, roomy ? 60 : 24)
        .padding(.bottom, roomy ? 24 : 12)
        .frame(maxWidth: 600)
        .frame(maxWidth: .infinity)
    }

    private var waiting: Bool { model.phase == .idle && model.errorMessage == nil && model.keyboardStartPending }
    private var title: String {
        if model.errorMessage != nil { return "Dictation needs attention" }
        switch model.phase {
        case .recording: return "Whisplet is on"
        case .processing: return "Preparing your text"
        case .idle where !model.lastResult.isEmpty: return "Your text is ready"
        case .idle where !waiting: return "Ready to dictate"
        default: return "Preparing dictation"
        }
    }
    private var detail: String {
        if let error = model.errorMessage { return error }
        switch model.phase {
        case .recording: return "You can start dictating now. The microphone stays on for more dictations until you end the session or leave it idle for five minutes."
        case .processing: return "Processing privately on your iPhone."
        case .idle where !model.lastResult.isEmpty: return "Return to your text field and tap Insert in the Whisplet keyboard."
        case .idle where !waiting: return "The microphone is off. Start here, then swipe back to your text field."
        default: return "Stay here while the speech engine gets ready. The first start can take longer. We’ll tell you when to swipe back."
        }
    }
}

/// Native drawing of the system gesture; no proprietary Flow artwork is copied.
private struct SwipeBackIllustration: View {
    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 38)
                    .fill(Color(uiColor: .secondarySystemBackground))
                RoundedRectangle(cornerRadius: 38)
                    .strokeBorder(Color.primary, lineWidth: 9)
                Image(systemName: "waveform")
                    .font(.system(size: 44))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Capsule()
                    .fill(Color.primary)
                    .frame(width: geometry.size.width * 0.42, height: 5)
                    .padding(.bottom, 15)
                HStack(spacing: 12) {
                    Circle()
                        .fill(Color.blue.opacity(0.18))
                        .overlay(Circle().stroke(Color.blue, lineWidth: 2))
                        .frame(width: 48, height: 48)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 36, weight: .medium))
                        .foregroundStyle(.blue)
                }
                .padding(.bottom, 1)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Place your finger on the bottom edge of the screen and swipe right")
    }
}
