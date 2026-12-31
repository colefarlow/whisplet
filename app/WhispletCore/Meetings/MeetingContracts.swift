import Foundation

protocol MeetingCapturing: AnyObject {
    var onFailure: ((String) -> Void)? { get set }
    var duration: Double { get }
    /// Why capture ended on its own, from the moment it does. Nil while it is healthy.
    var failure: String? { get }
    func start(mode: MeetingMode, directory: URL, deviceID: String?) async throws
    func pause()
    func resume()
    func stop() async -> String?
}

struct MeetingTranscription {
    var passages: [MeetingPassage]
    var loadSeconds: Double
    var operationSeconds: Double
}

protocol MeetingProcessing: AnyObject {
    /// `moreSpeakers` adds the slower pass that tells more than four voices apart. It needs its own local models.
    func transcribeMeeting(files: [URL], speakerModel: URL, moreSpeakers: Bool,
                           progress: @escaping @Sendable (String) async -> Void) async throws -> MeetingTranscription
    /// What this device lacks for summaries, so a transcript is finished without one. Nil when they can run.
    func summaryGap() async -> MeetingSummaryGap?
    func summarizeMeeting(_ passages: [MeetingPassage]) async throws -> [MeetingClaim]
}

extension MeetingProcessing {
    func summaryGap() async -> MeetingSummaryGap? { nil }
}
