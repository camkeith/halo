import CoreAudio
import Darwin

/// One process that Core Audio knows, with its running input and output flags (add-meeting-capture D3, D12).
public struct AudioProcess: Sendable, Equatable {
    public var objectID: AudioObjectID
    public var pid: pid_t
    /// Never logged (D21).
    public var bundleID: String?
    public var runsInput: Bool
    public var runsOutput: Bool

    public init(objectID: AudioObjectID, pid: pid_t, bundleID: String?, runsInput: Bool, runsOutput: Bool) {
        self.objectID = objectID
        self.pid = pid
        self.bundleID = bundleID
        self.runsInput = runsInput
        self.runsOutput = runsOutput
    }
}

/// The processes using audio, Halo excluded. Tests pass a fake list.
public protocol AudioProcessList: Sendable {
    func processes() -> [AudioProcess]
}

extension AudioProcessList {
    /// Whether any process other than Halo is playing audio: the tap's stall watchdog only counts a stall then.
    public var othersRunOutput: Bool { processes().contains { $0.runsOutput } }
}

/// The live list from `kAudioHardwarePropertyProcessObjectList`, read on demand.
public struct CoreAudioProcessList: AudioProcessList {
    public init() {}

    public func processes() -> [AudioProcess] {
        let own = getpid()
        return Self.objectIDs().compactMap { object -> AudioProcess? in
            var pid: pid_t = -1
            guard Self.read(kAudioProcessPropertyPID, of: object, into: &pid), pid != own else { return nil }
            var input: UInt32 = 0
            var output: UInt32 = 0
            _ = Self.read(kAudioProcessPropertyIsRunningInput, of: object, into: &input)
            _ = Self.read(kAudioProcessPropertyIsRunningOutput, of: object, into: &output)
            return AudioProcess(
                objectID: object, pid: pid, bundleID: Self.bundleID(of: object), runsInput: input != 0,
                runsOutput: output != 0)
        }
    }

    /// Halo's own process object, which the tap excludes (D3).
    public static func ownProcessObject() -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var pid = getpid()
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }

    static func objectIDs() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    private static func bundleID(of object: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyBundleID, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr,
            let string = value?.takeRetainedValue() as String?, !string.isEmpty
        else { return nil }
        return string
    }

    private static func read<Value: BitwiseCopyable>(
        _ selector: AudioObjectPropertySelector, of object: AudioObjectID, into value: inout Value
    )
        -> Bool
    {
        var address = AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<Value>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr
    }
}
