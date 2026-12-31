import AVFoundation
import CoreAudio
import Foundation

/// Lists the input devices the user can choose between, and points the engine at
/// one. Reading the device list needs no permission.
enum AudioDevices {
    struct Device: Identifiable, Hashable {
        var id: String
        var name: String
    }

    static func inputs() -> [Device] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio,
            position: .unspecified
        ).devices.map { Device(id: $0.uniqueID, name: $0.localizedName) }
    }

    static func name(for id: String?) -> String? {
        guard let id else { return nil }
        return inputs().first { $0.id == id }?.name
    }

    /// Points the engine's input at a specific device. Throws if it has gone.
    static func select(_ uniqueID: String, on engine: AVAudioEngine) throws {
        guard let device = AVCaptureDevice(uniqueID: uniqueID) else {
            throw AudioRecorder.RecorderError.noInputDevice
        }
        guard let audioUnit = engine.inputNode.audioUnit else { return }
        var deviceID = coreAudioID(for: device.uniqueID)
        guard deviceID != kAudioObjectUnknown else { return }
        AudioUnitSetProperty(audioUnit,
                             kAudioOutputUnitProperty_CurrentDevice,
                             kAudioUnitScope_Global,
                             0,
                             &deviceID,
                             UInt32(MemoryLayout<AudioDeviceID>.size))
    }

    private static func coreAudioID(for uniqueID: String) -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr
        else { return kAudioObjectUnknown }

        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr
        else { return kAudioObjectUnknown }

        for id in ids {
            var uidAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceUID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain)
            var uidSize = UInt32(MemoryLayout<CFString?>.size)
            var uid: CFString?
            let status = withUnsafeMutablePointer(to: &uid) { pointer in
                AudioObjectGetPropertyData(id, &uidAddress, 0, nil, &uidSize, pointer)
            }
            if status == noErr, (uid as String?) == uniqueID { return id }
        }
        return kAudioObjectUnknown
    }
}
