import AppKit
import SwiftUI

/// A compact history row. Its actions have their own space, beside a short
/// transcript or under the time of a longer one, so they never cover words.
struct DictationHistoryRow: View {
    let record: DictationRecord
    let audioAvailable: Bool
    let isPlaying: Bool
    let busy: Bool
    let play: () -> Void
    let undoEdit: () -> Void
    let retry: () -> Void
    let delete: () -> Void
    let extract: () -> Void

    @State private var hovered = false
    @State private var expanded = false
    @State private var showingWarnings = false
    @State private var copied = false
    @State private var confirmingDelete = false
    @FocusState private var focusedAction: Action?
    private enum Action: Hashable { case play, copy, more }
    private var showActions: Bool { hovered || isPlaying || copied || focusedAction != nil }
    /// Past eight lines even at the widest layout, so "Show more" always reveals something
    /// and shorter text is never cut.
    private var isLong: Bool {
        record.bestText.count > 1000 || record.bestText.reduce(0) { $1.isNewline ? $0 + 1 : $0 } >= 8
    }

    /// Short and plain enough that it may fit on one line with the actions beside it.
    private var mayFitOneLine: Bool {
        record.bestText.count <= 160 && !record.bestText.contains(where: \.isNewline)
            && (record.reviewWarnings ?? []).isEmpty && (record.recoveredPassages ?? []).isEmpty
    }

    // macOS Menu extracts the NSImage and drops SwiftUI rotation modifiers.
    private static let moreIcon: NSImage = {
        let source = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)!
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { _ in
            NSGraphicsContext.saveGraphicsState()
            let transform = NSAffineTransform()
            transform.translateX(by: 8, yBy: 8)
            transform.rotate(byDegrees: 90)
            transform.concat()
            let height = 16 * source.size.height / source.size.width
            source.draw(in: NSRect(x: -8, y: -height / 2, width: 16, height: height))
            NSGraphicsContext.restoreGraphicsState()
            return true
        }
        image.isTemplate = true
        return image
    }()

    var body: some View {
        Group {
            if mayFitOneLine {
                ViewThatFits(in: .horizontal) { oneLine; stacked }
            } else { stacked }
        }
        .padding(.horizontal, 18).padding(.vertical, 17)
        .frame(maxWidth: .infinity, minHeight: 53, alignment: .leading)
        .background(hovered || isPlaying ? W.mist : Color.clear)
        .contentShape(Rectangle()).onHover { hovered = $0 }
        .alert("Delete this transcript?", isPresented: $confirmingDelete) {
            Button("Cancel", role: .cancel) {}
            Button("Delete transcript", role: .destructive, action: delete)
        } message: { Text("This deletes the transcript and its saved recording from this Mac.") }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = false }
        }
    }

    private var time: some View {
        Text(record.startedAt.formatted(.dateTime.hour().minute()).lowercased())
            .font(WFont.home(12)).foregroundStyle(W.slate)
            .frame(width: 98, alignment: .leading).padding(.top, 2)
    }

    private var transcript: some View {
        Text(record.bestText.isEmpty ? "No transcript available" : record.bestText)
            .font(WFont.home(14)).foregroundStyle(record.bestText.isEmpty ? W.slate : W.ink)
            .lineSpacing(1).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var oneLine: some View {
        HStack(spacing: 0) {
            time
            transcript.lineLimit(1)
            // Negative padding lines the icons up with the row's edge without making it taller.
            actions.padding(.leading, 12).padding(.trailing, -7).padding(.vertical, -6)
        }
    }

    private var stacked: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                time
                actions.padding(.leading, -7).padding(.bottom, -8)
            }
            VStack(alignment: .leading, spacing: 8) {
                transcript.lineLimit(isLong && !expanded ? 8 : nil)
                if let warnings = record.reviewWarnings, !warnings.isEmpty {
                    Button { showingWarnings.toggle() } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.bubble")
                            Text("This transcript may need a review")
                            Text(showingWarnings ? "Hide details" : "Details").underline()
                        }
                        .font(WFont.home(12)).foregroundStyle(W.slate).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help(warnings.joined(separator: "\n"))
                    .accessibilityHint(showingWarnings ? "Hides the full warning" : "Shows the full warning")
                    if showingWarnings {
                        Text(warnings.joined(separator: "\n")).font(WFont.home(12)).foregroundStyle(W.slate)
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let recovered = record.recoveredPassages {
                    ForEach(Array(recovered.enumerated()), id: \.offset) { _, passage in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("Recovered audio · \(Int(passage.start))–\(Int(passage.end))s · review for overlap")
                                    .font(WFont.home(11)).foregroundStyle(W.slate)
                                Button("Copy passage") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(passage.text, forType: .string)
                                }.buttonStyle(.plain).font(WFont.home(11))
                            }
                            Text(passage.text).font(WFont.home(13)).foregroundStyle(W.ink).textSelection(.enabled)
                        }.padding(10).background(W.mist, in: RoundedRectangle(cornerRadius: 8))
                    }
                }
                if isLong {
                    Button(expanded ? "Show less" : "Show more") { expanded.toggle() }
                        .buttonStyle(.plain).font(WFont.home(12)).foregroundStyle(W.slate)
                }
            }
        }
    }

    /// Always laid out and only faded in, so nothing moves on hover.
    private var actions: some View {
        HStack(spacing: 2) {
            Button(action: play) {
                Image(systemName: isPlaying ? "stop" : "play").frame(width: 28, height: 28)
            }
            .disabled(!audioAvailable || busy)
            .help(audioAvailable ? (isPlaying ? "Stop audio" : "Play audio") : "Audio is no longer available")
            .accessibilityLabel(isPlaying ? "Stop audio" : "Play audio")
            .focused($focusedAction, equals: .play)

            Button {
                NSPasteboard.general.clearContents()
                copied = NSPasteboard.general.setString(record.bestText, forType: .string)
            } label: {
                Image(systemName: copied ? "checkmark" : "square.on.square").frame(width: 28, height: 28)
            }
            .foregroundStyle(copied ? W.success : W.ink)
            .disabled(record.bestText.isEmpty)
            .help(copied ? "Copied" : "Copy transcript")
            .accessibilityLabel(copied ? "Copied" : "Copy transcript")
            .focused($focusedAction, equals: .copy)

            Menu {
                Button("Undo AI edit", systemImage: "arrow.uturn.backward", action: undoEdit)
                    .disabled(record.cleanedText == nil || busy)
                Button("Retry transcript", systemImage: "arrow.clockwise", action: retry)
                    .disabled(!audioAvailable || busy)
                Button("Delete transcript", systemImage: "trash", role: .destructive) { confirmingDelete = true }
                    .disabled(busy)
                Button("Extract audio", systemImage: "doc.badge.arrow.up", action: extract)
                    .disabled(!audioAvailable)
            } label: {
                Image(nsImage: Self.moreIcon).frame(width: 28, height: 28)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().frame(width: 28, height: 28)
            .help("More options").accessibilityLabel("More options")
            .focused($focusedAction, equals: .more)
        }
        .font(.system(size: 14, weight: .regular))
        .foregroundStyle(W.ink).buttonStyle(.plain)
        .opacity(showActions ? 1 : 0).allowsHitTesting(showActions)
        .accessibilityHidden(false)
    }
}
