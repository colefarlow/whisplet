import AVFoundation
import SwiftUI

/// Meeting colors for light and dark. Page, then card, then sunk: each step moves one way.
enum PhoneMeetingInk {
    static let canvas = color(0xF6F5F1, 0x12110F)
    static let card = color(0xFFFFFF, 0x1E1C1A)
    static let sunk = color(0xEAE9E2, 0x2B2825)
    static let ink = color(0x302F30, 0xF3F0EA)
    static let slate = color(0x777478, 0xA9A49C)
    static let record = color(0xC93A2B, 0xE8604F)
    /// Behind white text and glyphs, in both themes.
    static let recordFill = color(0xC93A2B, 0xC93A2B)
    /// The Mac app's speaker colors.
    private static let voices = [
        color(0xB0601C, 0xF0A867), color(0x2A7F4F, 0x6FCB93), color(0x8352BA, 0xC29BEB),
        color(0x2C68C6, 0x82AAF2), color(0xB23C6E, 0xEE8FB5), color(0x19736F, 0x6CC8C6),
    ]
    static func voice(_ index: Int) -> Color { voices[index % voices.count] }
    static func speaker(_ id: String, in record: MeetingRecord) -> Color {
        record.speakers.firstIndex(of: id).map(voice) ?? slate
    }
    private static func color(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
        })
    }
}

extension MeetingRecord {
    var isLive: Bool { status == .starting || status == .recording || status == .paused }
    var shownTitle: String { title.trimmingCharacters(in: .whitespaces).isEmpty ? "Untitled meeting" : title }
    /// Nil for the automatic "Meeting · date" title, which has nothing to abbreviate.
    var initials: String? {
        guard !title.hasPrefix("Meeting · ") else { return nil }
        let letters = title.split(separator: " ").compactMap(\.first).filter(\.isLetter).prefix(2)
        return letters.isEmpty ? nil : String(letters).uppercased()
    }
    var length: String {
        let seconds = duration.isFinite ? max(0, Int(duration)) : 0
        if seconds >= 3600 { return "\(seconds / 3600) hr \(seconds / 60 % 60) min" }
        return seconds >= 60 ? "\(seconds / 60) min" : "\(seconds) sec"
    }
}

/// Cancelling surfaces a raw system error; say what it means instead.
func phoneMeetingMessage(_ text: String) -> String {
    text.contains("CancellationError") || text == "cancelled" ? "Stopped. Anything already recorded is saved." : text
}

struct PhoneMeetingTabs<Tab: Hashable>: View {
    let tabs: [(Tab, String)]
    @Binding var selection: Tab
    var body: some View {
        HStack(spacing: 24) {
            ForEach(tabs, id: \.0) { tab, title in
                Button { selection = tab } label: {
                    Text(title).font(.custom(selection == tab ? "AvenirNext-DemiBold" : "AvenirNext-Medium", size: 16, relativeTo: .body))
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .foregroundStyle(selection == tab ? PhoneMeetingInk.ink : PhoneMeetingInk.slate)
                        .frame(minHeight: 44)
                        .overlay(alignment: .bottom) { Capsule().fill(selection == tab ? PhoneMeetingInk.ink : .clear).frame(height: 1.5) }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityAddTraits(selection == tab ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .overlay(alignment: .bottom) { Rectangle().fill(PhoneMeetingInk.sunk).frame(height: 1) }
    }
}

struct PhoneMeetingSearchField: View {
    let prompt: String
    @Binding var query: String
    let close: () -> Void
    @FocusState private var focused: Bool
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(PhoneMeetingInk.slate)
            TextField(prompt, text: $query).focused($focused).autocorrectionDisabled().submitLabel(.search)
            PhoneMeetingIcon(symbol: "xmark", label: "Close search") { query = ""; close() }
        }
        .padding(.leading, 14).background(PhoneMeetingInk.sunk, in: RoundedRectangle(cornerRadius: 14))
        .onAppear { focused = true }
    }
}

struct PhoneMeetingIcon: View {
    let symbol: String
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).foregroundStyle(PhoneMeetingInk.ink).frame(width: 44, height: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(label)
    }
}

struct PhoneMeetingPill: View {
    let title: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(PhoneMeetingInk.canvas)
                .padding(.horizontal, 18).frame(minHeight: 44).background(PhoneMeetingInk.ink, in: Capsule())
        }.buttonStyle(.plain)
    }
}

extension View {
    func meetingCard(_ padding: CGFloat = 16) -> some View {
        self.padding(padding).frame(maxWidth: .infinity, alignment: .leading)
            .background(PhoneMeetingInk.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// Plays a meeting's saved track on this iPhone. Never touches the microphone.
@MainActor
@Observable
final class PhoneMeetingPlayer {
    private(set) var active = false
    private(set) var playing = false
    private(set) var time = 0.0
    private(set) var length = 0.0
    private(set) var passageID: Int?
    private(set) var problem: String?
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var source: URL?
    @ObservationIgnored private var passages: [MeetingPassage] = []
    @ObservationIgnored private var clock: Task<Void, Never>?

    /// A recording or paused meeting, or a dictation microphone that is on. Playback would cut any of them off.
    private var microphoneHeld: Bool {
        PhoneMeetingRecorder.holdsMicrophone || MeetingActivity.isRecording()
            || (try? SessionExchangeStore.appGroup())?.canStartWithoutOpening() == true
    }

    /// Opens the file and claims the session every time, so nothing left from another meeting, a dictation or a call is reused.
    func play(_ url: URL, from start: Double, passages: [MeetingPassage]) {
        if url != source { close(releaseSession: false) }
        do {
            guard !microphoneHeld else { throw RuntimeError.failed("Whisplet's microphone is on. Stop the meeting or dictation, then try again.") }
            let next = try AVAudioPlayer(contentsOf: url)
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
            player?.pause()
            next.currentTime = min(max(0, start), max(0, next.duration - 0.1))
            guard next.play() else { throw RuntimeError.failed("iPhone audio did not start. Try again.") }
            player = next
            source = url
            self.passages = passages
            problem = nil
            active = true
            length = next.duration
            update()
            if clock == nil {
                clock = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(250))
                        self?.update()
                    }
                }
            }
        } catch {
            pause()
            if player == nil { release() }
            problem = "This recording could not be played. \(error.localizedDescription)"
        }
    }
    func seek(_ seconds: Double) {
        player?.currentTime = min(max(0, seconds), max(0, length - 0.1))
        update()
    }
    func toggle() {
        guard let player, let source else { return }
        if player.isPlaying { pause() } else { play(source, from: player.currentTime, passages: passages) }
    }
    func pause() { player?.pause(); update() }
    /// Leave the audio session alone when a recording has just taken it over.
    func close(releaseSession: Bool) {
        problem = nil
        guard active else { return }
        clock?.cancel(); clock = nil
        player?.stop(); player = nil; source = nil
        active = false; playing = false; passageID = nil
        if releaseSession { release() }
    }
    /// Gives back only playback's own session. Every recorder switches the category to record when it takes over.
    private func release() {
        let session = AVAudioSession.sharedInstance()
        guard session.category == .playback, !microphoneHeld else { return }
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
    }
    /// Polling also catches the end of the file and phone-call interruptions.
    private func update() {
        guard let player else { return }
        // A recorder took the session, so this would only run on in silence.
        if player.isPlaying, AVAudioSession.sharedInstance().category != .playback { player.pause() }
        time = player.currentTime
        if playing != player.isPlaying { playing = player.isPlaying }
        let current = passages.last { $0.start <= time + 0.05 }?.id
        if passageID != current { passageID = current }
    }
}
