import UIKit
import SwiftUI
import CoreText
import AVFAudio

/// A key takes the touches `KeyStack` gives it, including those that land just outside its cap.
private final class KeyButton: UIButton {
    override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.55 : 1 } }
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -60, dy: -12).contains(point)
    }
}

/// Sends every touch in the key area to the closest key: the nearest row first, then the nearest key in it.
private final class KeyStack: UIStackView {
    let keyRows = UIStackView()

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let spot = convert(point, to: keyRows)
        guard spot.y >= -keyRows.spacing / 2 else { return super.hitTest(point, with: event) }
        func gap(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat { max(low - value, value - high, 0) }
        let nearest = keyRows.arrangedSubviews.min {
            gap(spot.y, $0.frame.minY, $0.frame.maxY) < gap(spot.y, $1.frame.minY, $1.frame.maxY)
        }
        guard let row = nearest as? UIStackView else { return super.hitTest(point, with: event) }
        let x = spot.x - row.frame.minX
        return row.arrangedSubviews.filter { $0 is KeyButton }.min {
            gap(x, $0.frame.minX, $0.frame.maxX) < gap(x, $1.frame.minX, $1.frame.maxX)
        }
    }
}

/// Dictates in place when it can (`InlineDictation`). Otherwise it exchanges commands with the containing app, which records.
@MainActor
final class KeyboardViewController: UIInputViewController {
    private let detailLabel = UILabel()
    private var launchController: UIHostingController<KeyboardToolbar>?
    private let stack = KeyStack()
    private var keyRows: UIStackView { stack.keyRows }
    private var letterKeys: [(button: UIButton, letter: String)] = []
    private var shiftKey: UIButton?
    private var sideEdges: [NSLayoutConstraint] = []
    private var fittedSides: [CGFloat] = []
    /// Measured on a 466-point display. Narrower ones scale the margins; key widths follow from what is left.
    private let edge: CGFloat = 13.33, toolbarEdge: CGFloat = 19, keyGap: CGFloat = 5.7
    private var store: SessionExchangeStore?
    private var session: SessionEnvelope? {
        didSet {
            // Every session ends as expired, even an inserted one, so remember whether this one still held speech.
            guard session?.phase != .expired else { return }
            heldSpeech = [.recording, .processing, .ready].contains(session?.phase ?? .cancelled)
        }
    }
    private var heldSpeech = false
    private var timer: Timer?
    private enum Shift { case automatic, manual, locked }
    private let typing = KeyboardTyping()
    private var typedField: UUID?
    private var shift = Shift.automatic
    private var shiftTapped: ContinuousClock.Instant?
    private var uppercase = true
    private var numbers = false
    private var openingMessage: String?
    /// Stop and Insert share the microphone's spot, so a double tap's second tap must not start a session.
    private var primaryEnded: ContinuousClock.Instant?
    private lazy var inline = InlineDictation(view: view,
        makeSpeech: { [weak self] in self?.staysHere == true ? self?.makeSpeech() : nil },
        field: { [weak self] in self?.fieldID },
        insert: { [weak self] in self?.insertDictation($0) },
        changed: { [weak self] in self?.refresh() })
    private let openByHand = "Open Whisplet yourself and wait until it says “Whisplet is on”. Then come back here and speak."

    override func viewDidLoad() {
        super.viewDidLoad()
        if let font = Bundle.main.url(forResource: "Archivo-Regular", withExtension: "ttf") {
            CTFontManagerRegisterFontsForURL(font as CFURL, .process, nil)
        }
        buildInterface()
        refresh()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(hostLeft), name: .NSExtensionHostDidEnterBackground, object: nil)
        center.addObserver(self, selector: #selector(hostReturned), name: .NSExtensionHostWillEnterForeground, object: nil)
    }

    @objc private func hostLeft() { inline.hide(); typing.reset() }
    @objc private func hostReturned() { if timer != nil { inline.show() } }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refresh()
        fieldChanged()
        inline.show()
        timer?.invalidate()
        timer = Timer.scheduledTimer(timeInterval: 0.4, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        timer?.invalidate()
        timer = nil
        inline.hide()
        typing.reset()
    }

    override func textWillChange(_ textInput: UITextInput?) {
        super.textWillChange(textInput)
        if isViewLoaded { inline.fieldChanged() }
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        guard isViewLoaded else { return }
        inline.fieldChanged()
        fieldChanged()
    }

    /// The keyboard's own typing arrives here too, so typing starts over only in a different field.
    private func fieldChanged() {
        let field = fieldID
        if field != typedField {
            typedField = field
            typing.reset()
            shift = .automatic
        }
        capitalize()
    }

    private func capitalize() {
        if shift == .automatic { uppercase = typing.shouldCapitalize(textDocumentProxy) }
        showCase()
    }

    private func insertDictation(_ text: String) { typing.insertDictation(text, into: textDocumentProxy) }

    private func typeKey(_ value: String) {
        typing.insert(value, into: textDocumentProxy)
        if shift == .manual { shift = .automatic }
        capitalize()
    }

    private func typeLetter(_ letter: String) {
        typing.insert(uppercase ? letter.uppercased() : letter, into: textDocumentProxy, automaticCapital: uppercase && shift == .automatic)
        guard shift != .locked else { return }
        shift = .automatic
        // The host may not report the new letter yet. `textDidChange` settles it.
        uppercase = textDocumentProxy.autocapitalizationType == .allCharacters
        showCase()
    }

    /// One tap changes the next letter. A quick second tap locks capitals until the next tap.
    private func tapShift() {
        let now = ContinuousClock.now
        if shift == .locked {
            shift = .manual
            uppercase = false
        } else if let shiftTapped, now - shiftTapped < .milliseconds(350) {
            shift = .locked
            uppercase = true
        } else {
            shift = .manual
            uppercase.toggle()
        }
        shiftTapped = now
        showCase()
    }

    /// Changes letters in place, so a finger already on the next key keeps it.
    private func showCase() {
        for (button, letter) in letterKeys { button.setTitle(uppercase ? letter.uppercased() : letter, for: .normal) }
        shiftKey?.setImage(symbol(shift == .locked ? "capslock.fill" : uppercase ? "shift.fill" : "shift"), for: .normal)
        shiftKey?.accessibilityValue = shift == .locked ? "Caps lock" : uppercase ? "On" : "Off"
    }

    /// The host may have no field, and Swift traps on a missing value here, so ask without assuming one.
    private var fieldID: UUID? {
        let proxy = textDocumentProxy, name = #selector(getter: UITextDocumentProxy.documentIdentifier)
        guard proxy.responds(to: name) else { return nil }
        return proxy.perform(name)?.takeUnretainedValue() as? UUID
    }

    private var staysHere: Bool {
        guard hasFullAccess, let store, #available(iOS 26, *) else { return false }
        let ready = InlineSpeech.enabled && AVAudioApplication.shared.recordPermission == .granted
        return InlineDictationState.staysHere(ready: ready, useApp: inline.state.useApp, session: session,
                                              appListening: store.canStartWithoutOpening())
    }

    private func makeSpeech() -> InlineTranscriber? {
        if #available(iOS 26, *) { return InlineSpeech() }
        return nil
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        fitSides()
    }

    /// Newer systems already hold the keyboard off the screen edges. Keys add only the margin that is missing,
    /// and the toolbar keeps its own.
    private func fitSides() {
        let screen = view.window?.screen.bounds.width ?? view.bounds.width
        let scale = min(1, screen / 466), margin = edge * scale, outside = max(0, (screen - view.bounds.width) / 2)
        let system = [view.safeAreaInsets.left, view.safeAreaInsets.right].map { $0 + outside }
        let padding = system.map { max(0, margin - $0) }
        let toolbar = system.map { max(0, toolbarEdge * scale - max(margin, $0)) }
        guard fittedSides != padding + toolbar else { return }
        fittedSides = padding + toolbar
        zip(sideEdges, padding).forEach { $0.constant = $1 }
        launchController?.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: toolbar[0], bottom: 0, right: toolbar[1])
    }

    private func buildInterface() {
        // The system draws the keyboard's background. A fully clear view would lose touches between keys.
        view.backgroundColor = UIColor(white: 0.5, alpha: 0.004)
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        sideEdges = [stack.leftAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leftAnchor, constant: edge),
                     view.safeAreaLayoutGuide.rightAnchor.constraint(equalTo: stack.rightAnchor, constant: edge)]
        // The view has no width until the system places it.
        sideEdges.forEach { prefer($0) }
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.topAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -4)
        ])
        // It yields to the toolbar and key heights, so a message makes the keyboard taller.
        prefer(view.heightAnchor.constraint(equalToConstant: 280), 996)

        detailLabel.font = .preferredFont(forTextStyle: .caption1)
        detailLabel.adjustsFontForContentSizeCategory = true
        // The system's secondary color is too faint on a light keyboard.
        detailLabel.textColor = UIColor { $0.userInterfaceStyle == .dark ? .secondaryLabel : UIColor(red: 104/255, green: 101/255, blue: 106/255, alpha: 1) }
        detailLabel.numberOfLines = 3
        detailLabel.textAlignment = .center
        detailLabel.isHidden = true
        detailLabel.setContentCompressionResistancePriority(UILayoutPriority(999), for: .vertical)

        let launcher = UIHostingController(rootView: toolbar(enabled: false))
        addChild(launcher)
        launcher.view.backgroundColor = .clear
        launcher.safeAreaRegions = .container // `fitSides` insets it.
        launcher.view.heightAnchor.constraint(greaterThanOrEqualToConstant: 46).isActive = true
        prefer(launcher.view.heightAnchor.constraint(equalToConstant: 63), 997)
        stack.addArrangedSubview(launcher.view)
        launcher.didMove(toParent: self)
        launchController = launcher
        stack.addArrangedSubview(detailLabel)
        stack.setCustomSpacing(4, after: detailLabel)
        keyRows.axis = .vertical
        keyRows.spacing = 11
        keyRows.distribution = .fillEqually
        stack.addArrangedSubview(keyRows)
        buildKeys()
    }

    private func key(_ title: String, symbol name: String? = nil, label: String? = nil, action: (() -> Void)? = nil) -> UIButton {
        let button = KeyButton()
        if let name { button.setImage(symbol(name), for: .normal) } else { button.setTitle(title, for: .normal) }
        button.setTitleColor(.label, for: .normal)
        button.tintColor = .label
        button.titleLabel?.font = .systemFont(ofSize: title.count == 1 ? 23 : 16)
        button.titleLabel?.adjustsFontSizeToFitWidth = true
        button.titleLabel?.minimumScaleFactor = 0.7
        button.accessibilityLabel = label
        button.backgroundColor = UIColor {
            $0.userInterfaceStyle == .dark ? UIColor(white: 0.36, alpha: 1) : UIColor(red: 251/255, green: 252/255, blue: 253/255, alpha: 1)
        }
        button.layer.cornerRadius = 9
        button.layer.cornerCurve = .continuous
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
        prefer(button.heightAnchor.constraint(greaterThanOrEqualToConstant: 45), 998)
        if let action { button.addAction(UIAction { _ in action() }, for: .touchUpInside) }
        return button
    }

    private func symbol(_ name: String) -> UIImage? {
        let size: CGFloat = name == "return" ? 20 : name == "globe" ? 16 : 19
        return UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .regular))
    }

    /// The designed size, given up before keys overlap or leave a narrow or short display. Key height goes first.
    private func prefer(_ constraint: NSLayoutConstraint, _ priority: Float = 999) {
        constraint.priority = UILayoutPriority(priority)
        constraint.isActive = true
    }

    /// Every width comes from one top-row key, so the grid scales with the keyboard. Removing the rows removes these.
    private func size(_ key: UIView, from unit: UIView, _ multiplier: CGFloat = 1) {
        prefer(key.widthAnchor.constraint(equalTo: unit.widthAnchor, multiplier: multiplier))
    }

    private func buildKeys() {
        keyRows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let rows = numbers ? ["1234567890", "-/:;()$&@", ".,?!'\""] : ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
        var unit = UIView()
        letterKeys = []
        shiftKey = nil
        for (index, characters) in rows.enumerated() {
            let row = UIStackView()
            row.distribution = index == 0 ? .fillEqually : .fill
            row.spacing = keyGap
            if index == 1 { row.addArrangedSubview(UIView()) }
            if index == 2 {
                if numbers {
                    row.addArrangedSubview(key("ABC") { [weak self] in self?.togglePage() })
                } else {
                    let shift = key("", symbol: "shift", label: "Shift") { [weak self] in self?.tapShift() }
                    shiftKey = shift
                    row.addArrangedSubview(shift)
                }
            }
            let keys = characters.map { character -> UIButton in
                let value = String(character), isLetter = !numbers
                let button = key(value) { [weak self] in
                    if isLetter { self?.typeLetter(value) } else { self?.typeKey(value) }
                }
                if isLetter {
                    // Raises the letter 7 pixels at 3x inside its cap. The key and its touches stay put.
                    button.titleEdgeInsets = UIEdgeInsets(top: -7 / 3, left: 0, bottom: 7 / 3, right: 0)
                    letterKeys.append((button, value))
                }
                return button
            }
            keys.forEach { row.addArrangedSubview($0) }
            if index == 1 { row.addArrangedSubview(UIView()) }
            if index == 2 {
                row.addArrangedSubview(key("", symbol: "delete.left", label: "Delete") { [weak self] in
                    guard let self else { return }
                    typing.backspace(in: textDocumentProxy)
                    capitalize()
                })
            }
            keyRows.addArrangedSubview(row)
            let ends = [row.arrangedSubviews[0], row.arrangedSubviews[row.arrangedSubviews.count - 1]]
            switch index {
            case 0: unit = keys[0]
            case 1:
                // Equal ends center the row.
                keys.forEach { size($0, from: unit, 1.01) }
                size(ends[1], from: ends[0])
            default:
                // Letters, or fewer symbols, share what Shift, Delete and the wide gaps beside them leave.
                let wideGap = keyGap * 2.35
                ends.forEach { size($0, from: unit, 1.247) }
                keys.dropFirst().forEach { size($0, from: keys[0]) }
                row.setCustomSpacing(wideGap, after: ends[0])
                row.setCustomSpacing(wideGap, after: keys[keys.count - 1])
            }
        }
        let bottom = UIStackView()
        bottom.distribution = .fill
        bottom.spacing = 6
        let numberKey = key(numbers ? "ABC" : "123") { [weak self] in self?.togglePage() }
        let globe = key("", symbol: "globe", label: "Next keyboard")
        globe.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        let space = key("Whisplet", label: "space") { [weak self] in self?.typeKey(" ") }
        let returnKey = key("", symbol: "return", label: "return") { [weak self] in self?.typeKey("\n") }
        [numberKey, globe, space, returnKey].forEach { bottom.addArrangedSubview($0) }
        keyRows.addArrangedSubview(bottom)
        // Space takes the rest.
        [numberKey, returnKey].forEach { size($0, from: unit, 2.5) }
        size(globe, from: unit)
        showCase()
    }

    private func togglePage() {
        numbers.toggle()
        buildKeys()
    }

    @objc private func refresh() {
        guard hasFullAccess else {
            if inline.state.isBusy { inline.cancel() }
            store = nil
            session = nil
            detailLabel.isHidden = false
            detailLabel.text = "Enable Full Access in Settings → General → Keyboard → Keyboards → Whisplet for local app sharing."
            updateLauncher(enabled: false)
            return
        }
        do {
            if store == nil { store = try SessionExchangeStore.appGroup() }
            session = try store?.snapshot()
            render()
        } catch {
            detailLabel.isHidden = false
            detailLabel.text = error.localizedDescription
            updateLauncher(enabled: false)
        }
    }

    @objc private func tick() {
        refresh()
        let appActive = session?.phase.isTerminal == false || store?.canStartWithoutOpening() == true
        inline.tick(appActive: appActive)
    }

    /// The app signs in several times a second while it records. If it goes quiet, nobody is listening.
    private var listeningLost: Bool { session?.phase == .recording && store?.canStartWithoutOpening() != true }

    /// iOS can suspend the app mid-transcription. It continues once Whisplet is open.
    private var processingIsSlow: Bool {
        guard let session, session.phase == .processing else { return false }
        return Date().timeIntervalSince(session.updatedAt) > 20
    }

    private func render() {
        updateLauncher(enabled: true)
        if inline.state.phase != nil {
            detailLabel.text = inline.state.message
            detailLabel.isHidden = inline.state.message == nil
            return
        }
        let detail: String
        // Set when the time limit ended the recording.
        let ending = session?.message.map { $0 + " " } ?? ""
        switch session?.phase {
        case .requested where session?.isStaleRequest() == true:
            detail = "That request timed out. Tap the microphone to start again."
        case .requested:
            detail = "Wait for the microphone to be ready, then swipe back to this app."
        case .recording where listeningLost:
            detail = "Whisplet stopped listening. Open Whisplet; anything it captured is kept there."
        case .recording:
            detail = session?.command == .stop ? "Stop requested. Open Whisplet if it does not respond." : "Audio is recorded by the app. Tap Stop when finished."
        case .processing where processingIsSlow:
            detail = "This is taking a while. Open Whisplet to finish, then come back and tap Insert."
        case .processing:
            detail = ending + "Your words are being processed privately on your iPhone."
        case .ready:
            detail = ending + (ending.isEmpty ? "" : "Your words are ready here. ") + "Check that this is the field you want, then tap Insert."
        case .claimed:
            detail = "Insertion may have happened. Review your field; open Whisplet to recover text without automatic retry."
        case .inserted:
            detail = "Review the inserted text before sending."
        case .failed:
            detail = session?.message ?? "Open Whisplet to review the error, or start again."
        case .expired:
            detail = "That dictation timed out. Open Whisplet to find your words."
        case .cancelled, nil:
            detail = "Tap Start, then follow the swipe-back instruction in Whisplet."
        }
        let staleRequest = session?.isStaleRequest() == true
        if session?.phase != .requested || staleRequest { openingMessage = nil }
        // iOS may accept the link and still not open the app, so do not wait on it silently.
        else if let session, Date().timeIntervalSince(session.createdAt) > 4 { openingMessage = openByHand }
        // Say it once as it happens. An old expired session is just an idle keyboard.
        let justExpired = session.map { $0.phase == .expired && heldSpeech && Date().timeIntervalSince($0.updatedAt) < 8 } ?? false
        let endedByLimit = !ending.isEmpty && [.processing, .ready].contains(session?.phase)
        let needsDetail = openingMessage != nil || endedByLimit || listeningLost || staleRequest || processingIsSlow || justExpired || [.failed, .claimed].contains(session?.phase ?? .cancelled)
        detailLabel.isHidden = !needsDetail
        detailLabel.text = openingMessage ?? detail
    }

    @objc private func primaryAction() {
        defer { primaryEnded = ContinuousClock.now }
        if inline.state.phase == .recording { return inline.finish() }
        if inline.state.phase == .ready { return inline.insertReady() }
        guard let store else { return }
        do {
            openingMessage = nil
            switch session?.phase {
            case .requested, .claimed: return
            case .recording:
                if let id = session?.id { try store.requestStop(sessionID: id) }
            case .ready:
                guard let id = session?.id else { return }
                let text = try store.claimResult(sessionID: id)
                insertDictation(text)
                try store.markInserted(sessionID: id)
            case .processing: return
            default: return
            }
            refresh()
        } catch {
            refresh()
            detailLabel.isHidden = false
            detailLabel.text = error.localizedDescription
        }
    }

    @objc private func cancelSession() {
        if inline.state.isBusy { return inline.cancel() }
        guard let id = session?.id else { return }
        do {
            try store?.cancel(sessionID: id)
            openingMessage = nil
            refresh()
        } catch { detailLabel.text = error.localizedDescription }
    }

    private func toolbar(enabled: Bool) -> KeyboardToolbar {
        let here = inline.state, isHere = here.phase != nil
        return KeyboardToolbar(
            phase: isHere ? here.phase : listeningLost ? .failed : session?.phase,
            startedAt: isHere ? here.startedAt : session?.phase == .recording ? session?.updatedAt : nil,
            enabled: enabled, stopping: !isHere && session?.command == .stop,
            style: UserDefaults(suiteName: SessionExchangeStore.appGroupIdentifier)?.string(forKey: "keyboard.style"),
            processingSeconds: isHere ? here.processingSeconds : session?.processingSeconds, wordCount: isHere ? here.wordCount : session?.resultWordCount,
            canUndo: undoManager?.canUndo == true, canRedo: undoManager?.canRedo == true,
            prepare: { [weak self] in self?.prepareLaunch() },
            completed: { [weak self] accepted in self?.launchCompleted(accepted) },
            primary: { [weak self] in self?.primaryAction() },
            cancel: { [weak self] in self?.cancelSession() },
            undo: { [weak self] in self?.undoManager?.undo(); self?.typing.reset() },
            redo: { [weak self] in self?.undoManager?.redo(); self?.typing.reset() },
            sessionActive: store?.canStartWithoutOpening() == true,
            endSession: { [weak self] in try? self?.store?.requestEndSession(); self?.refresh() },
            starting: here.phase == .requested, staysHere: staysHere
        )
    }

    private func updateLauncher(enabled: Bool) {
        launchController?.rootView = toolbar(enabled: enabled)
    }

    private func prepareLaunch() -> URL? {
        if let primaryEnded, ContinuousClock.now - primaryEnded < .milliseconds(300) { return nil }
        guard hasFullAccess, let store else { return nil }
        do {
            // Re-read before acting: the app may have changed the mailbox since the last poll.
            session = try store.snapshot()
            if let old = session, old.isStaleRequest() {
                try store.cancel(sessionID: old.id)
                session = try store.snapshot()
            }
            // A request already waiting is answered by the app, and saved text can still be opened.
            if session?.phase.isTerminal != false, inline.waitsForMeeting() { return nil }
            if staysHere, inline.start() { refresh(); return nil }
            inline.cancel() // The app records from here on.
            if session == nil || session!.phase.isTerminal || session!.isStaleRequest() {
                session = try store.requestStart()
            }
            guard let session, [.requested, .claimed].contains(session.phase) || listeningLost else { refresh(); return nil }
            if session.phase == .requested && store.canStartWithoutOpening() {
                openingMessage = nil
                render()
                return nil
            }
            openingMessage = "Opening Whisplet…"
            render()
            if session.phase == .claimed { return URL(string: "whisplet-local://history") }
            return URL(string: "whisplet-local://session?id=\(session.id.uuidString)")
        } catch {
            detailLabel.isHidden = false
            detailLabel.text = error.localizedDescription
            return nil
        }
    }

    private func launchCompleted(_ accepted: Bool) {
        // Acceptance is not microphone readiness. Only the app's recording acknowledgment is ready.
        if !accepted {
            openingMessage = openByHand
            render()
        }
    }
}
