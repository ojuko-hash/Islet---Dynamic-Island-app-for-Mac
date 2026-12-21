import Foundation
import CoreAudio
import CoreMediaIO

/// Notices when any app starts or stops using a camera or the microphone.
///
/// Uses the public "is running somewhere" device properties with change listeners: no polling, no
/// permission, and Islet never opens the devices itself. macOS doesn't say publicly which app it is.
final class CaptureService {
    var onChange: ((_ camera: Bool, _ mic: Bool) -> Void)?
    /// True while Islet's own Mirror has the camera, which isn't worth announcing.
    var ownCameraInUse: () -> Bool = { false }

    private(set) var camera = false
    private(set) var mic = false
    private var running = false
    private var settle: DispatchWorkItem?

    private var cameras: [CMIOObjectID] = []
    private var cameraListener: CMIOObjectPropertyListenerBlock?
    private var camerasListener: CMIOObjectPropertyListenerBlock?
    private var input = AudioDeviceID(0)
    private var micListener: AudioObjectPropertyListenerBlock?
    private var inputListener: AudioObjectPropertyListenerBlock?

    private var cameraRunning = CMIOObjectPropertyAddress(
        mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
        mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
        mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    private var cameraList = CMIOObjectPropertyAddress(
        mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
        mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
        mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    private var micRunning = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    private var defaultInput = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultInputDevice,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)

    func start() {
        guard !running else { return }
        running = true
        cameraListener = { [weak self] _, _ in self?.changed() }
        camerasListener = { [weak self] _, _ in self?.attachCameras(); self?.changed() }
        micListener = { [weak self] _, _ in self?.changed() }
        inputListener = { [weak self] _, _ in self?.attachMic(); self?.changed() }
        CMIOObjectAddPropertyListenerBlock(CMIOObjectID(kCMIOObjectSystemObject), &cameraList, .main, camerasListener)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &defaultInput, .main, inputListener!)
        attachCameras()
        attachMic()
        camera = readCamera()   // whatever is already running isn't news
        mic = readMic()
    }

    func stop() {
        guard running else { return }
        running = false
        settle?.cancel()
        detachCameras()
        detachMic()
        CMIOObjectRemovePropertyListenerBlock(CMIOObjectID(kCMIOObjectSystemObject), &cameraList, .main, camerasListener)
        AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &defaultInput, .main, inputListener!)
        camera = false; mic = false
    }

    /// Calls turn on the camera and mic moments apart: wait briefly and announce them together.
    private func changed() {
        settle?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.running else { return }
            let newCamera = self.readCamera() && !self.ownCameraInUse(), newMic = self.readMic()
            guard newCamera != self.camera || newMic != self.mic else { return }
            self.camera = newCamera; self.mic = newMic
            self.onChange?(newCamera, newMic)
        }
        settle = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    // MARK: Cameras

    private func attachCameras() {
        detachCameras()
        var size = UInt32(0)
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        guard CMIOObjectGetPropertyDataSize(system, &cameraList, 0, nil, &size) == noErr, size > 0 else { return }
        var ids = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used = UInt32(0)
        guard CMIOObjectGetPropertyData(system, &cameraList, 0, nil, size, &used, &ids) == noErr else { return }
        cameras = ids
        for id in ids { CMIOObjectAddPropertyListenerBlock(id, &cameraRunning, .main, cameraListener) }
    }

    private func detachCameras() {
        for id in cameras { CMIOObjectRemovePropertyListenerBlock(id, &cameraRunning, .main, cameraListener) }
        cameras = []
    }

    private func readCamera() -> Bool {
        cameras.contains { id in
            var on = UInt32(0), used = UInt32(0)
            return CMIOObjectGetPropertyData(id, &cameraRunning, 0, nil, 4, &used, &on) == noErr && on != 0
        }
    }

    // MARK: Microphone

    private func attachMic() {
        detachMic()
        var id = AudioDeviceID(0), size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &defaultInput, 0, nil, &size, &id) == noErr,
              id != 0, !hasOutput(id) else { return }
        input = id
        AudioObjectAddPropertyListenerBlock(id, &micRunning, .main, micListener!)
    }

    private func detachMic() {
        if input != 0 { AudioObjectRemovePropertyListenerBlock(input, &micRunning, .main, micListener!) }
        input = 0
    }

    private func readMic() -> Bool {
        guard input != 0 else { return false }
        var on = UInt32(0), size = UInt32(4)
        return AudioObjectGetPropertyData(input, &micRunning, 0, nil, &size, &on) == noErr && on != 0
    }

    /// A combined headset device also "runs" while it only plays sound, so it can't tell us about the mic.
    private func hasOutput(_ id: AudioDeviceID) -> Bool {
        var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                 mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(0)
        return AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &size) == noErr && size > 0
    }
}
