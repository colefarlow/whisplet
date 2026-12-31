import Foundation
import Observation

/// Whether Whisplet may use the microphone, as macOS last told us.
enum MicrophoneAuthorization: Equatable {
    case notDetermined, denied, restricted, authorized
}

/// What the operating system said about permissions the last time we asked.
///
/// This is a *snapshot*, deliberately. Reading the OS inside a computed
/// property looks convenient but nothing observes it, so a view never redraws
/// when a permission changes: that is exactly the bug where the Allow
/// microphone button stayed put after the grant.
struct PermissionSnapshot: Equatable {
    var microphone: MicrophoneAuthorization = .notDetermined
    var accessibility: Bool = false

    var canRecord: Bool { microphone == .authorized }
    var canType: Bool { accessibility }

    /// True once the user has answered the microphone prompt either way, so the
    /// UI can tell "not asked yet" from "asked and refused".
    var microphoneWasAnswered: Bool { microphone != .notDetermined }

    enum MicrophoneRequest: Equatable { case prompt, openSystemSettings, alreadyAllowed }

    /// macOS shows its prompt once. After a refusal, only System Settings can
    /// change the answer.
    var microphoneRequest: MicrophoneRequest {
        switch microphone {
        case .notDetermined: return .prompt
        case .denied, .restricted: return .openSystemSettings
        case .authorized: return .alreadyAllowed
        }
    }
}

/// Reads permission state without ever prompting. Behind a protocol so the
/// refresh behaviour can be tested with no real permissions involved.
protocol PermissionReading: AnyObject {
    func read() -> PermissionSnapshot
}

/// The observable holder the interface reads.
///
/// Only this is cached. The recorder, the insertion service and the shortcut
/// monitor each still ask the operating system directly at the moment they act,
/// so a stale snapshot can never let Whisplet record or type without
/// permission. The cache exists to make the UI update, not to make decisions.
@MainActor
@Observable
final class PermissionState {
    private(set) var snapshot: PermissionSnapshot
    private let reader: PermissionReading

    init(reader: PermissionReading) {
        self.reader = reader
        self.snapshot = reader.read()
    }

    /// Re-reads and publishes. Assigning a stored property is what tells
    /// SwiftUI to redraw; the equality check keeps an unchanged read from
    /// churning the interface.
    @discardableResult
    func refresh() -> PermissionSnapshot {
        let latest = reader.read()
        if latest != snapshot { snapshot = latest }
        return latest
    }

    var canRecord: Bool { snapshot.canRecord }
    var canType: Bool { snapshot.canType }
}
