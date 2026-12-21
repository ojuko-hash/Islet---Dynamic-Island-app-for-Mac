import AppKit
import CoreAudio
import AudioToolbox
import IOKit.ps
import IOBluetooth

// MARK: - Battery

final class BatteryService: ObservableObject {
    @Published private(set) var level = 100
    @Published private(set) var isCharging = false
    @Published private(set) var isPluggedIn = false
    @Published private(set) var hasBattery = false

    var onEvent: ((HUDKind) -> Void)?
    private var source: CFRunLoopSource?
    private var warnedAt = 101

    func start() {
        read(initial: true)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        guard let src = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            Unmanaged<BatteryService>.fromOpaque(ctx).takeUnretainedValue().read(initial: false)
        }, ctx)?.takeRetainedValue() else { return }
        source = src
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
    }

    /// After sleep: catch up without announcing what happened meanwhile.
    func refresh() { read(initial: true) }

    private func read(initial: Bool) {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return }
        for ps in list {
            guard let desc = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any],
                  (desc[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
            let cur = desc[kIOPSCurrentCapacityKey] as? Int ?? 0
            let max = desc[kIOPSMaxCapacityKey] as? Int ?? 100
            let newLevel = max > 0 ? Int((Double(cur) / Double(max) * 100).rounded()) : cur
            let plugged = (desc[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            let charging = desc[kIOPSIsChargingKey] as? Bool ?? false

            let pluggedChanged = plugged != isPluggedIn
            hasBattery = true
            level = newLevel
            isCharging = charging
            isPluggedIn = plugged

            guard !initial else { warnedAt = plugged ? 101 : newLevel; return }
            if pluggedChanged {
                warnedAt = 101
                onEvent?(.power(level: newLevel, pluggedIn: plugged))
            } else if !plugged {
                for threshold in [20, 10, 5] where newLevel <= threshold && warnedAt > threshold {
                    warnedAt = newLevel
                    onEvent?(.lowBattery(level: newLevel))
                    break
                }
            }
            return
        }
    }
}

// MARK: - Volume

final class VolumeService: ObservableObject {
    @Published private(set) var volume: Float = 0.5
    @Published private(set) var muted = false
    var onChange: (() -> Void)?

    private var device = AudioDeviceID(0)
    private var listener: AudioObjectPropertyListenerBlock?
    private var volumeAddr = AudioObjectPropertyAddress(
        mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
        mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    private var muteAddr = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyMute,
        mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    private var defaultAddr = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)

    func start() {
        listener = { [weak self] _, _ in self?.refresh(notify: true) }
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &defaultAddr, .main) { [weak self] _, _ in
            self?.attach()
        }
        attach()
    }

    private func attach() {
        guard let listener else { return }
        if device != 0 {
            AudioObjectRemovePropertyListenerBlock(device, &volumeAddr, .main, listener)
            AudioObjectRemovePropertyListenerBlock(device, &muteAddr, .main, listener)
        }
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &defaultAddr, 0, nil, &size, &id)
        device = id
        guard id != 0 else { return }
        AudioObjectAddPropertyListenerBlock(id, &volumeAddr, .main, listener)
        AudioObjectAddPropertyListenerBlock(id, &muteAddr, .main, listener)
        refresh(notify: false)
    }

    private func refresh(notify: Bool) {
        var v = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        let hasVolume = AudioObjectGetPropertyData(device, &volumeAddr, 0, nil, &size, &v) == noErr
        var m = UInt32(0)
        size = UInt32(MemoryLayout<UInt32>.size)
        let hasMute = AudioObjectGetPropertyData(device, &muteAddr, 0, nil, &size, &m) == noErr
        let newVolume = hasVolume ? v : volume
        let newMuted = hasMute ? m != 0 : false
        let changed = abs(newVolume - volume) > 0.001 || newMuted != muted
        volume = newVolume
        muted = newMuted
        if notify && changed { onChange?() }
    }

    func set(volume newValue: Float) {
        var v = Float32(min(max(newValue, 0), 1))
        AudioObjectSetPropertyData(device, &volumeAddr, 0, nil, UInt32(MemoryLayout<Float32>.size), &v)
        if muted && v > 0 { setMuted(false) }
    }

    func setMuted(_ value: Bool) {
        var m = UInt32(value ? 1 : 0)
        AudioObjectSetPropertyData(device, &muteAddr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &m)
    }
}

// MARK: - Bluetooth

final class BluetoothService: NSObject {
    var onEvent: ((HUDKind) -> Void)?
    private var connectNote: IOBluetoothUserNotification?
    private var startedAt = Date()

    private var starting = false

    func start() {
        guard connectNote == nil, !starting else { return }
        starting = true
        startedAt = Date()
        // IOBluetooth's first registration blocks while CoreBluetooth spins up (and while
        // the permission prompt is pending), and it needs the main queue to finish doing so.
        // Register from a background queue so the main thread stays free.
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let note = IOBluetoothDevice.register(forConnectNotifications: self,
                                                  selector: #selector(self.deviceConnected(_:device:)))
            DispatchQueue.main.async { self.connectNote = note; self.starting = false }
        }
    }

    @objc private func deviceConnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        device.register(forDisconnectNotification: self, selector: #selector(deviceDisconnected(_:device:)))
        let event = HUDKind.bluetooth(name: device.name ?? "Device", connected: true, symbol: Self.symbol(for: device))
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            // Already-connected devices are reported at launch; don't flash a HUD for those.
            guard Date().timeIntervalSince(self.startedAt) > 4 else { return }
            self.onEvent?(event)
        }
    }

    @objc private func deviceDisconnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        note.unregister()
        let event = HUDKind.bluetooth(name: device.name ?? "Device", connected: false, symbol: Self.symbol(for: device))
        DispatchQueue.main.async { [weak self] in self?.onEvent?(event) }
    }

    static func symbol(for device: IOBluetoothDevice) -> String {
        let name = (device.name ?? "").lowercased()
        if name.contains("airpods max") { return "airpodsmax" }
        if name.contains("airpods pro") { return "airpodspro" }
        if name.contains("airpods") { return "airpods" }
        if name.contains("beats") { return "beats.headphones" }
        if name.contains("keyboard") { return "keyboard" }
        if name.contains("trackpad") { return "rectangle.and.hand.point.up.left" }
        if name.contains("mouse") { return "magicmouse" }
        if name.contains("controller") || name.contains("dualsense") || name.contains("xbox") { return "gamecontroller.fill" }
        switch device.deviceClassMajor {
        case 0x04: return "headphones"          // audio / video
        case 0x05: return "keyboard"            // peripheral
        case 0x02: return "iphone"              // phone
        default: return "dot.radiowaves.left.and.right"
        }
    }
}
