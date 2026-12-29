import AppKit
import CoreAudio
import CoreMediaIO
import Foundation

/// Whether the Mac looks like it's on a call: another app is recording from a microphone, or a
/// camera is on. Core Audio and CoreMediaIO report both as they change (property listeners), so
/// nothing polls, and reading them needs no microphone or camera permission.
///
/// The microphone is checked per process (Core Audio's process objects, macOS 14 and later): one with
/// an input stream running, other than Claude Buddy. A device's own "running somewhere" flag would
/// also be set by sound playing on a headset that is both speaker and microphone. Siri and Dictation
/// don't count (`isSystemSpeech`).
@MainActor
final class CallMonitor {
    private(set) var onCall = false
    var onChange: ((Bool) -> Void)?
    private var started = false
    private var processes: Set<AudioObjectID> = []
    private var cameras: Set<CMIOObjectID> = []
    private let ownPID = getpid()

    func start() {
        guard !started else { return }
        started = true
        var processList = Self.audioAddress(kAudioHardwarePropertyProcessObjectList)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &processList, .main) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.watchProcesses() }
        }
        var deviceList = Self.cameraAddress(CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices))
        CMIOObjectAddPropertyListenerBlock(CMIOObjectID(kCMIOObjectSystemObject), &deviceList, .main) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.watchCameras() }
        }
        watchProcesses()
        watchCameras()
    }

    /// Listens to each new audio client's input; the listeners go away with their processes.
    private func watchProcesses() {
        let current = Set(Self.audioObjects(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList))
        for process in current.subtracting(processes) {
            var address = Self.audioAddress(kAudioProcessPropertyIsRunningInput)
            AudioObjectAddPropertyListenerBlock(process, &address, .main) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.update() }
            }
        }
        processes = current
        update()
    }

    private func watchCameras() {
        let current = Set(Self.cameraDevices())
        for camera in current.subtracting(cameras) {
            var address = Self.cameraAddress(CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere))
            CMIOObjectAddPropertyListenerBlock(camera, &address, .main) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.update() }
            }
        }
        cameras = current
        update()
    }

    private func update() {
        let microphone = !recordingPIDs().isEmpty
        let camera = cameraOn
        let onCall = microphone || camera
        guard onCall != self.onCall else { return }
        self.onCall = onCall
        if onCall {
            let apps = microphoneApps.joined(separator: ", ")
            Log.look.info("call started: microphone [\(apps, privacy: .public)], camera \(camera ? "on" : "off", privacy: .public)")
        } else {
            Log.look.info("call ended")
        }
        onChange?(onCall)
    }

    /// The apps recording from a microphone now, by name: helpers (a browser's audio service, WebKit's
    /// GPU process) are named after the app responsible for them.
    var microphoneApps: [String] {
        let names = recordingPIDs().map { pid -> String in
            let owner = Self.responsiblePID(pid) ?? pid
            let app = NSRunningApplication(processIdentifier: owner) ?? NSRunningApplication(processIdentifier: pid)
            return app?.localizedName ?? app?.bundleIdentifier ?? Self.processName(pid) ?? "Process \(pid)"
        }
        return Array(Set(names)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Whether any camera is running (CoreMediaIO doesn't say for which app).
    var cameraOn: Bool { cameras.contains { Self.cameraIsRunning($0) } }

    /// Processes with a microphone input running, other than Claude Buddy and macOS's own speech
    /// services (`isSystemSpeech`).
    private func recordingPIDs() -> [pid_t] {
        processes.compactMap { process in
            guard Self.audioUInt32(process, kAudioProcessPropertyIsRunningInput) == 1,
                  let pid = Self.audioUInt32(process, kAudioProcessPropertyPID).map({ pid_t(bitPattern: $0) }),
                  pid != ownPID,
                  !Self.isSystemSpeech(bundleID: Self.audioBundleID(process)) else { return nil }
            return pid
        }
    }

    /// macOS's speech services: Siri, "Hey Siri", Dictation and Voice Control. They switch the
    /// microphone on in bursts whenever you talk to the Mac, which isn't a call.
    nonisolated static func isSystemSpeech(bundleID: String?) -> Bool {
        guard let id = bundleID?.lowercased() else { return false }
        // Siri's services are all named com.apple.siri… (SiriNCService, siriknowledged, …).
        return id.hasPrefix("com.apple.siri") || systemSpeechPrefixes.contains { id == $0 || id.hasPrefix($0 + ".") }
    }

    private nonisolated static let systemSpeechPrefixes = [
        "com.apple.corespeech", "com.apple.assistantd", "com.apple.speech",
        "com.apple.speechrecognitioncore", "com.apple.dictation", "com.apple.voicecontrol",
    ]

    /// The executable's name, for processes that aren't apps.
    private static func processName(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    /// The app macOS holds responsible for a process (what privacy prompts name), from libsystem's
    /// `responsibility_get_pid_responsible_for_pid`, which has no header; nil if it's unavailable.
    private static let responsibleFor: (@convention(c) (pid_t) -> pid_t)? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (pid_t) -> pid_t).self)
    }()

    private static func responsiblePID(_ pid: pid_t) -> pid_t? {
        guard let owner = responsibleFor?(pid), owner > 0 else { return nil }
        return owner
    }

    // MARK: Core Audio

    private nonisolated static func audioAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private nonisolated static func audioObjects(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        var address = audioAddress(selector)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &objects) == noErr else { return [] }
        return Array(objects.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private nonisolated static func audioBundleID(_ object: AudioObjectID) -> String? {
        var address = audioAddress(kAudioProcessPropertyBundleID)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr,
              let id = value?.takeRetainedValue() as String?, !id.isEmpty else { return nil }
        return id
    }

    private nonisolated static func audioUInt32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = audioAddress(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    // MARK: CoreMediaIO

    private nonisolated static func cameraAddress(_ selector: CMIOObjectPropertySelector) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: selector, mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                  mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }

    private nonisolated static func cameraDevices() -> [CMIOObjectID] {
        var address = cameraAddress(CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices))
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var devices = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(system, &address, 0, nil, size, &used, &devices) == noErr else { return [] }
        return Array(devices.prefix(Int(used) / MemoryLayout<CMIOObjectID>.size))
    }

    private nonisolated static func cameraIsRunning(_ device: CMIOObjectID) -> Bool {
        var address = cameraAddress(CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere))
        var value: UInt32 = 0
        var used: UInt32 = 0
        return CMIOObjectGetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &value) == noErr
            && value != 0
    }
}
