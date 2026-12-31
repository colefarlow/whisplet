#if DEBUG
import AVFoundation
import CoreML
import Foundation
import os

extension IOSRuntime {
    /// Developer-only inference probe. Generates a tone; never activates a microphone,
    /// reads a recovery recording, stores a transcript, or changes downloaded models.
    func runSyntheticSpeechCheck() async {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let report = directory.appendingPathComponent("synthetic-speech-check.json")
        let suppliedFixture = directory.appendingPathComponent("synthetic-speech-fixture.caf")
        let usesSpeechFixture = FileManager.default.fileExists(atPath: suppliedFixture.path)
        let fixture = usesSpeechFixture ? suppliedFixture : FileManager.default.temporaryDirectory.appendingPathComponent("synthetic-coreml-probe.caf")
        var results: [[String: String]] = []
        func save() {
            if let data = try? JSONSerialization.data(withJSONObject: results, options: [.sortedKeys]) {
                try? data.write(to: report, options: .atomic)
            }
        }
        defer { if !usesSpeechFixture { try? FileManager.default.removeItem(at: fixture) } }
        if usesSpeechFixture, #available(iOS 26, *) {
            results.append(["mode": "inline", "state": "running"])
            save()
            // First answer wins, so a stuck download or model cannot hold up the checks below.
            let (answers, answer) = AsyncStream.makeStream(of: [[String: String]].self)
            let check = Task { answer.yield(await Self.checkInline(fixture)) }
            let limit = Task { try? await Task.sleep(for: .seconds(120)); answer.yield([["mode": "inline", "state": "timed-out"]]) }
            for await rows in answers { results = rows; break }
            check.cancel(); limit.cancel()
            save()
        }
        do {
            guard modelsReady else { throw IOSRuntimeError.message("Speech model is not installed") }
            if !usesSpeechFixture {
                let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
                let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000)!
                buffer.frameLength = 48000
                for i in 0..<48000 {
                    let envelope = sin(.pi * Double(i) / 48000)
                    buffer.floatChannelData![0][i] = Float(0.15 * envelope * sin(2 * .pi * 220 * Double(i) / 16000))
                }
                do {
                    let file = try AVAudioFile(forWriting: fixture, settings: format.settings)
                    try file.write(from: buffer)
                }
            }
            let sampler = FootprintSampler()
            // Written by a DEBUG keyboard the last time it opened.
            let keyboard = UserDefaults(suiteName: SessionExchangeStore.appGroupIdentifier)?.object(forKey: "inline.debug.keyboardAvailableMB") as? Double
            for (label, units) in [("cpu-only", MLComputeUnits.cpuOnly), ("cpu-ane", .cpuAndNeuralEngine)] {
                results.append(["mode": label, "state": "running"])
                save()
                // Changes are from this engine's own start; memory kept by the one before can hide a little.
                let baseline = FootprintSampler.read().footprint
                _ = sampler.takePeak()
                let began = Date()
                do {
                    let engine = LocalSpeech(computeUnits: units, allowsCPURecovery: false)
                    let text = try await engine.transcribe(fixture, modelDirectory: installer.directory("speech"))
                    let seconds = Date().timeIntervalSince(began)
                    let matched = !usesSpeechFixture || text.lowercased().contains("dictation")
                    // The first pass loads the model and predicts; the second only predicts.
                    let first = (FootprintSampler.read().footprint - baseline, sampler.takePeak() - baseline)
                    _ = try await engine.transcribe(fixture, modelDirectory: installer.directory("speech"))
                    let after = FootprintSampler.read()
                    let memory = ["baselineMB": baseline, "loadAndPredictDeltaMB": first.0, "loadAndPredictPeakDeltaMB": first.1,
                        "predictAgainDeltaMB": after.footprint - baseline, "predictAgainPeakDeltaMB": sampler.takePeak() - baseline,
                        "neuralUnchargedMB": after.neuralUncharged, "appAvailableMB": Double(os_proc_available_memory()) / 1_048_576]
                        .mapValues { String(format: "%.1f", $0) }
                    results[results.count - 1] = ["mode": label, "state": matched ? "passed" : "unexpected-output", "fixture": usesSpeechFixture ? "synthetic-speech" : "tone", "seconds": String(seconds), "keyboardAvailableMB": keyboard.map { String(format: "%.1f", $0) } ?? "not-measured"].merging(memory) { $1 }
                } catch {
                    let value = error as NSError
                    results[results.count - 1] = ["mode": label, "state": "failed", "error": String(describing: error), "domain": value.domain, "code": String(value.code)]
                }
                save()
            }
        } catch {
            results.append(["state": "setup-failed", "error": error.localizedDescription])
            save()
        }
    }

    /// Runs the keyboard's engine on the staged speech twice, each time with a new analyzer.
    /// iOS may unload the model between runs, so the repeat can also be a cold load.
    /// Records timings and whether the known word was heard, never the transcript.
    @available(iOS 26, *)
    private static func checkInline(_ fixture: URL) async -> [[String: String]] {
        var rows: [[String: String]] = []
        for mode in ["inline-cold", "inline-repeat"] {
            do {
                guard await InlineSpeechSetup.install() else { throw InlineSpeechError.notReady }
                let file = try AVAudioFile(forReading: fixture)
                guard let audio = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
                      let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true) else { throw InlineSpeechError.audio }
                try file.read(into: audio)
                let pcm = try InlineSpeech.convert(audio, to: format).reduce(into: Data()) { data, chunk in
                    if let samples = chunk.int16ChannelData?[0] { data.append(Data(bytes: samples, count: Int(chunk.frameLength) * 2)) }
                }
                let engine = InlineSpeech()
                let began = Date()
                try await engine.prepare()
                let prepared = Date()
                let matched = try await engine.transcribe(pcm).lowercased().contains("dictation")
                rows.append(["mode": mode, "state": matched ? "passed" : "unexpected-output", "fixture": "synthetic-speech", "prepareSeconds": String(prepared.timeIntervalSince(began)), "transcribeSeconds": String(Date().timeIntervalSince(prepared))])
            } catch {
                let value = error as NSError
                rows.append(["mode": mode, "state": "failed", "error": String(describing: error), "domain": value.domain, "code": String(value.code)])
            }
        }
        return rows
    }
}

/// Samples the memory figure iOS uses for its limits every 5 ms, to catch peaks inside a step.
private final class FootprintSampler: @unchecked Sendable {
    private let lock = NSLock()
    private var peak = 0.0
    private let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "whisplet.footprint", qos: .userInteractive))

    init() {
        timer.schedule(deadline: .now(), repeating: .milliseconds(5))
        timer.setEventHandler { [weak self] in self?.sample() }
        timer.resume()
    }
    deinit { timer.cancel() }

    private func sample() {
        let now = Self.read().footprint
        lock.lock(); peak = max(peak, now); lock.unlock()
    }

    /// The highest value since the last call.
    func takePeak() -> Double {
        sample()
        lock.lock(); defer { peak = 0; lock.unlock() }
        return peak
    }

    /// Megabytes. `neuralUncharged` is Neural Engine memory iOS leaves out of the footprint.
    static func read() -> (footprint: Double, neuralUncharged: Double) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        guard result == KERN_SUCCESS else { return (.nan, .nan) }
        return (Double(info.phys_footprint) / 1_048_576, Double(info.ledger_tag_neural_nofootprint_total) / 1_048_576)
    }
}
#endif
