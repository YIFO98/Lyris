import AppKit
import AVFoundation
import CoreAudio
import Darwin
import LyrisKit
import os

/// A short, user-initiated capture. The caller can stop sooner. Both the
/// audio callback and the delivery queue enforce the maximum independently.
@MainActor
final class PlayerAudioTap {
    private var capture: PlayerCapture?
    private var opening: Task<PlayerCapture, Error>?

    /// Called on a serial queue with owned mono PCM and the first frame's uptime.
    /// The receiver must not synchronously wait for the main thread.
    func start(
        pid: pid_t,
        receive: @escaping @Sendable (AVAudioPCMBuffer, TimeInterval) -> Void
    ) async throws {
        stop()
        try Task.checkCancellation()
        // Creating a tap or starting a device can wait for the user's
        // permission. Keep the UI and player poller responsive throughout.
        let open = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            guard #available(macOS 14.2, *), pid > 0,
                  let app = NSRunningApplication(processIdentifier: pid), app.processIdentifier == pid, !app.isTerminated,
                  let bundleID = app.bundleIdentifier,
                  bundleID == PlayerSource.appleMusic.bundleIdentifier || bundleID == PlayerSource.spotify.bundleIdentifier
            else { throw CaptureFailure.unavailable }
            let session = PlayerCapture()
            try session.begin(app: app, receive: receive)
            return session
        }
        opening = open
        defer { if opening == open { opening = nil } }
        let session = try await withTaskCancellationHandler {
            try await open.value
        } onCancel: {
            open.cancel()
        }
        guard opening == open, !Task.isCancelled, !open.isCancelled else {
            session.finishDelivery()
            throw CancellationError()
        }
        capture = session
    }

    func stop() {
        opening?.cancel()
        opening = nil
        capture?.finishDelivery()
        capture = nil
    }
}

private enum CaptureFailure: Error {
    case unavailable
}

/// Use the same monotonic clock as the device timestamps. Reject whole packets
/// crossing either boundary, even when timer callbacks are delayed.
private struct CaptureWindow: Sendable {
    static let limit: TimeInterval = 20
    let deadline: DispatchTime
    let start: UInt64
    let end: UInt64
    let frameLimit: Int
    private let ticksPerFrame: Double
    private let active = OSAllocatedUnfairLock(initialState: true)

    init(sampleRate: Double) {
        deadline = .now() + Self.limit
        start = mach_absolute_time()
        end = start + AVAudioTime.hostTime(forSeconds: Self.limit)
        frameLimit = Int(sampleRate * Self.limit)
        ticksPerFrame = Double(AVAudioTime.hostTime(forSeconds: 1)) / sampleRate
    }

    func accepts(first: UInt64, frames: Int) -> Bool {
        guard frames > 0, first >= start, first < end, mach_absolute_time() < end,
              (Double(frames) * ticksPerFrame).rounded(.up) <= Double(end - first) else { return false }
        return active.withLockIfAvailable { $0 } == true
    }

    func cancel() { active.withLock { $0 = false } }
}

private struct PlayerAudioResources: Sendable {
    var tap = AudioObjectID(kAudioObjectUnknown)
    var device = AudioObjectID(kAudioObjectUnknown)
    var io: AudioDeviceIOProcID?

    func release() {
        if let io {
            AudioDeviceStop(device, io)
            AudioDeviceDestroyIOProcID(device, io)
        }
        if device != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(device) }
        if #available(macOS 14.2, *), tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
    }
}

// Created and initialized by one setup task, then exclusively owned by
// PlayerAudioTap on the main actor. Audio queues capture only their resources.
private final class PlayerCapture: @unchecked Sendable {
    private var window: CaptureWindow?
    private var fifo: PlayerAudioFIFO?
    private var cutoff: DispatchSourceTimer?
    private let delivery = DispatchQueue(label: "Lyris lyric audio", qos: .userInitiated)
    private var timer: DispatchSourceTimer?

    @available(macOS 14.2, *)
    func begin(app: NSRunningApplication, receive: @escaping @Sendable (AVAudioPCMBuffer, TimeInterval) -> Void) throws {
        let pid = app.processIdentifier
        guard pid > 0 else { throw CaptureFailure.unavailable }
        var target = pid
        var process = AudioObjectID(kAudioObjectUnknown)
        try read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyTranslatePIDToProcessObject,
                 into: &process, pid: &target)
        guard process != kAudioObjectUnknown else { throw CaptureFailure.unavailable }
        var owner = pid_t()
        var running = UInt32()
        try read(process, kAudioProcessPropertyPID, into: &owner)
        try read(process, kAudioProcessPropertyIsRunningOutput, into: &running)
        guard owner == pid, running != 0, !app.isTerminated else { throw CaptureFailure.unavailable }

        let description = CATapDescription(monoMixdownOfProcesses: [process])
        description.uuid = UUID()
        description.isPrivate = true
        description.isExclusive = false
        description.muteBehavior = .unmuted
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) { description.isProcessRestoreEnabled = false }
        #endif
        var resources = PlayerAudioResources()
        // On success the cutoff's cancellation handler owns teardown.
        defer {
            if cutoff == nil, resources.tap != kAudioObjectUnknown {
                self.window?.cancel()
                DispatchQueue.global(qos: .userInitiated).async { [resources] in resources.release() }
            }
        }
        var tapID = AudioObjectID(kAudioObjectUnknown)
        guard AudioHardwareCreateProcessTap(description, &tapID) == noErr,
              tapID != kAudioObjectUnknown else { throw CaptureFailure.unavailable }
        resources.tap = tapID
        try Task.checkCancellation()

        // This private device has just one tap and no physical inputs or outputs.
        // Auto-start would block AudioDeviceStart until the player emits audio.
        let config: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Lyris",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: false,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString]]
        ]
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        guard AudioHardwareCreateAggregateDevice(config as CFDictionary, &deviceID) == noErr,
              deviceID != kAudioObjectUnknown else { throw CaptureFailure.unavailable }
        resources.device = deviceID

        var stream = AudioStreamBasicDescription()
        try read(tapID, kAudioTapPropertyFormat, into: &stream)
        guard stream.mFormatID == kAudioFormatLinearPCM, stream.mChannelsPerFrame == 1,
              stream.mFormatFlags & (kAudioFormatFlagIsFloat | kAudioFormatFlagIsBigEndian) == kAudioFormatFlagIsFloat,
              stream.mBytesPerFrame == 4, stream.mBitsPerChannel == 32,
              (8_000...384_000).contains(stream.mSampleRate),
              let format = AVAudioFormat(standardFormatWithSampleRate: stream.mSampleRate, channels: 1)
        else { throw CaptureFailure.unavailable }

        let fifo = PlayerAudioFIFO()
        self.fifo = fifo
        let window = CaptureWindow(sampleRate: stream.mSampleRate)
        self.window = window
        var registration: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&registration, deviceID, nil) { _, input, stamp, _, _ in
            guard input.pointee.mNumberBuffers == 1, stamp.pointee.mFlags.contains(.hostTimeValid) else { return }
            fifo.push(input.pointee.mBuffers, hostTime: stamp.pointee.mHostTime, window: window)
        }
        guard status == noErr, let registration else { throw CaptureFailure.unavailable }
        resources.io = registration
        guard mach_absolute_time() < window.end, AudioDeviceStart(deviceID, registration) == noErr
        else { throw CaptureFailure.unavailable }

        // A permission prompt may have outlived either the task or the player.
        try Task.checkCancellation()
        guard !app.isTerminated, mach_absolute_time() < window.end else { throw CaptureFailure.unavailable }
        startDelivery(fifo: fifo, format: format, window: window, resources: resources, receive: receive)
    }

    private func startDelivery(
        fifo: PlayerAudioFIFO, format: AVAudioFormat, window: CaptureWindow, resources: PlayerAudioResources,
        receive: @escaping @Sendable (AVAudioPCMBuffer, TimeInterval) -> Void
    ) {
        let offset = ProcessInfo.processInfo.systemUptime - AVAudioTime.seconds(forHostTime: mach_absolute_time())
        let source = DispatchSource.makeTimerSource(queue: delivery)
        source.setEventHandler { [weak source] in
            while source?.isCancelled == false, mach_absolute_time() < window.end,
                  let (buffer, time) = fifo.pop(format: format, before: window.end) {
                defer {
                    let list = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
                    for idx in 0..<list.count {
                        let bytes = Int(list[idx].mDataByteSize)
                        if let ptr = list[idx].mData, bytes > 0 {
                            _ = memset_s(ptr, bytes, 0, bytes)
                        }
                    }
                    buffer.frameLength = 0
                }
                guard source?.isCancelled == false, mach_absolute_time() < window.end else { return }
                receive(buffer, offset + AVAudioTime.seconds(forHostTime: time))
            }
        }
        source.schedule(deadline: .now(), repeating: .milliseconds(20))
        // Independent of the UI and the recognizer. A DispatchSource invokes
        // its cancellation handler once, even if stop and the deadline race.
        let cutoff = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        cutoff.setEventHandler { [weak cutoff] in cutoff?.cancel() }
        cutoff.setCancelHandler { [weak source] in
            window.cancel()
            source?.cancel()
            resources.release()
            fifo.clear()
        }
        cutoff.schedule(deadline: window.deadline)
        self.cutoff = cutoff
        timer = source
        source.activate()
        cutoff.activate()
    }

    private func cancel() {
        window?.cancel()
        timer?.cancel()
        cutoff?.cancel()
        fifo?.clear()
    }

    func finishDelivery() {
        cancel()
        // Drain any receiver already in progress before the caller ends Speech.
        delivery.sync {}
        fifo?.clear()
    }

    deinit { cancel() }

    private func read<T>(
        _ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
        into value: UnsafeMutablePointer<T>, pid: UnsafePointer<pid_t>? = nil
    ) throws {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<T>.size)
        let qualifierSize = pid == nil ? 0 : UInt32(MemoryLayout<pid_t>.size)
        guard AudioObjectGetPropertyData(object, &address, qualifierSize, pid, &size, value) == noErr,
              size == MemoryLayout<T>.size else { throw CaptureFailure.unavailable }
    }
}

/// One Core Audio producer and one serial consumer, each with its own cursor.
/// A bounded FIFO keeps allocation, speech recognition and waiting off the I/O
/// thread. Never let Core Audio's borrowed mData escape the current cycle, and
/// explicitly wipe every slot in place with `memset_s` on pop, clear, and deinit.
private final class PlayerAudioFIFO: @unchecked Sendable {
    private static let slotCapacity = 8192

    private final class SlotStorage {
        let pointer: UnsafeMutablePointer<Float>
        var frames: UInt32 = 0
        var hostTime: UInt64 = 0

        init() {
            pointer = UnsafeMutablePointer<Float>.allocate(capacity: PlayerAudioFIFO.slotCapacity)
            pointer.initialize(repeating: 0, count: PlayerAudioFIFO.slotCapacity)
        }

        func wipe(frames count: Int = PlayerAudioFIFO.slotCapacity) {
            let clamped = min(max(0, count), PlayerAudioFIFO.slotCapacity)
            if clamped > 0 {
                let bytes = clamped * MemoryLayout<Float>.stride
                _ = memset_s(pointer, bytes, 0, bytes)
            }
            frames = 0
            hostTime = 0
        }

        deinit {
            wipe()
            pointer.deallocate()
        }
    }

    private let slots = (0..<32).map { _ in OSAllocatedUnfairLock(uncheckedState: SlotStorage()) }
    // Bound total PCM as well, even if the device repeats a timestamp.
    private var copiedFrames = 0
    private var writeIndex = 0
    private var readIndex = 0

    func push(_ input: AudioBuffer, hostTime: UInt64, window: CaptureWindow) {
        let bytes = Int(input.mDataByteSize)
        guard let data = input.mData, input.mNumberChannels == 1,
              bytes > 0, bytes.isMultiple(of: 4), hostTime > 0 else { return }
        let count = bytes / 4
        slots[writeIndex].withLockIfAvailableUnchecked { slot in
            guard slot.frames == 0, count <= Self.slotCapacity, copiedFrames + count <= window.frameLimit,
                  window.accepts(first: hostTime, frames: count) else { return }
            memcpy(slot.pointer, data, bytes)
            copiedFrames += count
            slot.frames = UInt32(count)
            slot.hostTime = hostTime
            writeIndex = (writeIndex + 1) % slots.count
        }
    }

    func pop(format: AVAudioFormat, before deadline: UInt64) -> (AVAudioPCMBuffer, UInt64)? {
        slots[readIndex].withLockUnchecked { slot in
            guard slot.frames > 0,
                  let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: slot.frames),
                  let channel = pcm.floatChannelData?[0], mach_absolute_time() < deadline else { return nil }
            let count = Int(slot.frames)
            let stamp = slot.hostTime
            pcm.frameLength = slot.frames
            channel.update(from: slot.pointer, count: count)
            slot.wipe(frames: count)
            readIndex = (readIndex + 1) % slots.count
            return (pcm, stamp)
        }
    }

    func clear() {
        for slotLock in slots {
            slotLock.withLockUnchecked { slot in
                slot.wipe()
            }
        }
    }
}
