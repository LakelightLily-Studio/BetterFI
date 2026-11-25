import CoreAudio
import Foundation

/// 从目标进程的播放输出取音。私有聚合设备的创建和释放在同一个后台串行队列上执行。
@available(macOS 14.2, *)
actor AutoStoryProcessTap {
    private struct Failure: LocalizedError {
        let operation: String
        let status: OSStatus

        var errorDescription: String? { "\(operation)失败（Core Audio \(status)）" }
    }

    private let queue = DispatchSerialQueue(label: "BetterFI.AutoStory.ProcessTap", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var callback: AudioDeviceIOProcID?
    private var started = false

    /// 只混合原神进程，保留游戏原来的音频输出。
    func start(processID: pid_t, output: AutoStoryAudioOutput) throws {
        try Task.checkCancellation()
        do {
            var pid = processID
            var process = AudioObjectID(kAudioObjectUnknown)
            var address = property(kAudioHardwarePropertyTranslatePIDToProcessObject)
            var size = UInt32(MemoryLayout<AudioObjectID>.size)
            try check(AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                                 UInt32(MemoryLayout<pid_t>.size), &pid, &size, &process), "查找原神音频进程")
            guard process != kAudioObjectUnknown else { throw PlayCoverGame.failure("等待原神开始播放音频。") }
            let description = CATapDescription(monoMixdownOfProcesses: [process])
            description.name = "BetterFI 原神音频"
            description.isPrivate = true
            description.muteBehavior = .unmuted
            try check(AudioHardwareCreateProcessTap(description, &tap), "创建原神音频采集")

            address = property(kAudioTapPropertyFormat)
            var basic = AudioStreamBasicDescription()
            size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            try check(AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &basic), "读取原神音频格式")
            guard let format = AutoStoryPCM.Format(basic) else { throw PlayCoverGame.failure("原神音频格式不受支持。") }

            address = property(kAudioTapPropertyUID)
            var tapUID: Unmanaged<CFString>?
            size = UInt32(MemoryLayout.size(ofValue: tapUID))
            try check(AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &tapUID), "读取音频采集标识")
            guard let uid = tapUID?.takeRetainedValue() else { throw PlayCoverGame.failure("找不到本次游戏音频采集。") }

            let properties: [String: Any] = [
                kAudioAggregateDeviceNameKey: "BetterFI 原神音频",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceTapListKey: [[
                    kAudioSubTapUIDKey: uid,
                    kAudioSubTapDriftCompensationKey: true
                ]]
            ]
            try check(AudioHardwareCreateAggregateDevice(properties as CFDictionary, &device), "创建语音采集设备")
            try check(AudioDeviceCreateIOProcIDWithBlock(&callback, device, output.queue) { @Sendable _, input, _, _, _ in
                output.receive(input, format: format)
            }, "注册游戏音频回调")
            try Task.checkCancellation()
            try check(AudioDeviceStart(device, callback), "开始获取游戏音频")
            started = true
        } catch {
            close()
            throw error
        }
    }

    /// 按回调、设备、采集对象的依赖顺序释放。
    func close() {
        if let callback {
            if started { AudioDeviceStop(device, callback) }
            AudioDeviceDestroyIOProcID(device, callback)
        }
        if device != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(device) }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        callback = nil
        started = false
        device = AudioObjectID(kAudioObjectUnknown)
        tap = AudioObjectID(kAudioObjectUnknown)
    }

    private func property(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private func check(_ status: OSStatus, _ operation: String) throws {
        guard status == noErr else { throw Failure(operation: operation, status: status) }
    }
}
