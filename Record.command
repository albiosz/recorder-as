#!/usr/bin/env bash
# Record.command – record a meeting: microphone + the sound of the Mac (Zoom, Teams, Slack ...).
# Start it (double-click, Spotlight ...): recording begins immediately. Stop it with the
# red REC item in the menu bar. Result: one .m4a in ~/Recordings,
# which you can transcribe directly with Transcribe.command.
#
# No BlackHole needed: the sound of the Mac is captured directly with Core Audio,
# and so is the microphone (always the built-in one). It keeps running
# when the screen turns off or the Mac is locked.
# For this a small Swift program is embedded, which is compiled on first start
# (needs the Xcode Command Line Tools: xcode-select --install).
# The first time, macOS asks for "System Audio Recording" and "Microphone" for
# Terminal. Allow both (System Settings > Privacy & Security).
# Important: tell the other participants that you are recording.

export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
HERE="$(cd "$(dirname "$0")" && pwd)"
MY_TTY="$(tty)"

OUT_DIR="${RECORDINGS_DIR:-$HOME/Recordings}"
CACHE="$HOME/Library/Caches/recorder-as"

RED=$'\033[1;31m'; GREEN=$'\033[1;32m'; BOLD=$'\033[1m'; RESET=$'\033[0m'

close_window() {
  nohup osascript -e "tell application \"Terminal\" to close (every window whose tty of selected tab is \"$MY_TTY\")" >/dev/null 2>&1 &
  disown
}
fail() {
  echo "${RED}$1${RESET}" >&2
  osascript -e 'display dialog "That did not work. The error message is in the Terminal window." buttons {"OK"} default button "OK" with icon stop' >/dev/null 2>&1
  exit 1
}

# ---------------------------------------------------------------
# Embedded Swift program (records Mac audio and microphone separately)
# ---------------------------------------------------------------
read -r -d '' SWIFT_SRC <<'SWIFT'
import Foundation
import AVFoundation
import ScreenCaptureKit
import AppKit
import IOKit.pwr_mgt
import CoreAudio

// Common interface of the two capture methods (tracks and engine)
protocol TrackLike: AnyObject {
    func takePeak() -> Float
    var received: Bool { get }
    var count: Int { get }
    var writtenSeconds: Double { get }
    var droppedBuffers: Int { get }
    var fileBytes: Int64 { get }
    func finish() async
}
protocol Engine: AnyObject {
    func start() async throws
    func stop() async
    func restart(_ reason: String, sysStalled: Bool, micStalled: Bool)
    var isRestarting: Bool { get }
    func checkDevices()
    func debugKill() async      // for tests only: deliberately stall the capture
}

// Records the Mac (system) sound and the microphone into two separate files.
// Usage: recorder <system.aac> <mic.aac>  (the fallback writes .m4a next to them)
// Stop: SIGINT or SIGTERM (the files are finished cleanly).

func log(_ s: String) { FileHandle.standardError.write((s + "\n").data(using: .utf8)!) }

final class Track: TrackLike {
    let url: URL
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private let lock = NSLock()
    private var peakValue: Float = 0
    private(set) var buffers = 0
    private var written: Double = 0
    private var dropped = 0

    init(url: URL) { self.url = url }

    func takePeak() -> Float {
        lock.lock(); defer { lock.unlock() }
        let p = peakValue; peakValue = 0; return p
    }
    var received: Bool { lock.lock(); defer { lock.unlock() }; return buffers > 0 }
    var count: Int { lock.lock(); defer { lock.unlock() }; return buffers }

    private func measure(_ sb: CMSampleBuffer, _ asbd: AudioStreamBasicDescription) {
        guard asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0, asbd.mBitsPerChannel == 32 else { return }
        var size = 0
        CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sb, bufferListSizeNeededOut: &size, bufferListOut: nil, bufferListSize: 0,
            blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, blockBufferOut: nil)
        guard size > 0 else { return }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer { raw.deallocate() }
        let ablp = raw.bindMemory(to: AudioBufferList.self, capacity: 1)
        var block: CMBlockBuffer?
        let st = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sb, bufferListSizeNeededOut: nil, bufferListOut: ablp, bufferListSize: size,
            blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment, blockBufferOut: &block)
        guard st == noErr else { return }
        var m: Float = 0
        for b in UnsafeMutableAudioBufferListPointer(ablp) {
            guard let d = b.mData else { continue }
            let n = Int(b.mDataByteSize) / 4
            let f = d.assumingMemoryBound(to: Float.self)
            var i = 0
            while i < n { m = max(m, abs(f[i])); i += 4 }
        }
        lock.lock(); peakValue = max(peakValue, m); lock.unlock()
    }

    func append(_ sb: CMSampleBuffer) {
        guard sb.isValid, CMSampleBufferGetNumSamples(sb) > 0,
              let fd = CMSampleBufferGetFormatDescription(sb),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fd)?.pointee else { return }
        lock.lock(); buffers += 1; lock.unlock()
        measure(sb, asbd)
        if writer == nil {
            let ch = max(1, Int(asbd.mChannelsPerFrame))
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: asbd.mSampleRate,
                AVNumberOfChannelsKey: ch,
                AVEncoderBitRateKey: 64000 * ch,
            ]
            guard let w = try? AVAssetWriter(outputURL: url, fileType: .m4a) else { log("Cannot create \(url.path)"); return }
            w.movieFragmentInterval = CMTime(seconds: 10, preferredTimescale: 600)   // readable even after a crash
            let inp = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
            inp.expectsMediaDataInRealTime = true
            w.add(inp)
            guard w.startWriting() else { log("Writing does not start: \(String(describing: w.error))"); return }
            w.startSession(atSourceTime: sb.presentationTimeStamp)
            writer = w; input = inp
        }
        if let inp = input, inp.isReadyForMoreMediaData, inp.append(sb) {
            lock.lock(); written += CMTimeGetSeconds(CMSampleBufferGetDuration(sb)); lock.unlock()
        } else {
            lock.lock(); dropped += 1; lock.unlock()
        }
    }

    // seconds of audio really written to the file (not wall-clock time!)
    var writtenSeconds: Double { lock.lock(); defer { lock.unlock() }; return written }
    var droppedBuffers: Int { lock.lock(); defer { lock.unlock() }; return dropped }
    var fileBytes: Int64 {
        let n = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
        return n ?? 0
    }

    func finish() async {
        guard let w = writer, let inp = input else { return }
        inp.markAsFinished()
        await w.finishWriting()
    }
}

final class Recorder: NSObject, SCStreamOutput, SCStreamDelegate, Engine {
    let sys: Track, mic: Track
    var stream: SCStream?
    private let flag = NSLock()
    private var restartingFlag = false
    private var stoppingFlag = false
    private var lastRestartEnd = Date.distantPast
    init(sys: Track, mic: Track) { self.sys = sys; self.mic = mic }

    var isRestarting: Bool { flag.lock(); defer { flag.unlock() }; return restartingFlag }
    private var isStopping: Bool { flag.lock(); defer { flag.unlock() }; return stoppingFlag }

    // The stream dies when the Mac sleeps (e.g. lid closed: "no displays ...").
    // Then we restart it and keep trying until it runs again. The files
    // (writers) stay the same, so the recording continues in the same file.
    func restart(_ reason: String, sysStalled: Bool, micStalled: Bool) { restart(reason) }
    func checkDevices() {}

    func restart(_ reason: String) {
        flag.lock()
        if restartingFlag || stoppingFlag || Date().timeIntervalSince(lastRestartEnd) < 5 { flag.unlock(); return }
        restartingFlag = true
        flag.unlock()
        log("Restarting the capture stream (\(reason))")
        Task {
            try? await stream?.stopCapture()
            stream = nil
            while !isStopping {
                do {
                    try await start()
                    log("Capture stream is running again")
                    if isStopping { try? await stream?.stopCapture() }
                    break
                } catch {
                    log("Restart not possible yet (\(error.localizedDescription)), retrying in 3 s")
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                }
            }
            flag.lock(); restartingFlag = false; lastRestartEnd = Date(); flag.unlock()
        }
    }

    func start() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first else { throw NSError(domain: "rec", code: 1, userInfo: [NSLocalizedDescriptionKey: "No display found"]) }
        let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        let cfg = SCStreamConfiguration()
        cfg.width = 2; cfg.height = 2                      // we need no picture
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        cfg.capturesAudio = true
        cfg.sampleRate = 48000
        cfg.channelCount = 2
        cfg.excludesCurrentProcessAudio = true
        cfg.captureMicrophone = true
        // Always use the built-in microphone of the Mac, not the (Bluetooth) headset
        // (transport type 'bltn' = built-in; Bluetooth devices also report themselves as a microphone)
        let builtIn = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInMicrophone, .microphone, .external], mediaType: .audio, position: .unspecified)
            .devices.first { $0.transportType == 0x626C746E }
        if let mic = builtIn {
            cfg.microphoneCaptureDeviceID = mic.uniqueID
            log("Microphone: \(mic.localizedName) (built-in)")
        } else {
            log("No built-in microphone found, using the default microphone.")
        }
        let s = SCStream(filter: filter, configuration: cfg, delegate: self)
        let q = DispatchQueue(label: "audio")
        try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: q)
        try s.addStreamOutput(self, type: .microphone, sampleHandlerQueue: q)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: q)
        try await s.startCapture()
        stream = s
    }

    func debugKill() async { try? await stream?.stopCapture() }

    func stop() async {
        flag.lock(); stoppingFlag = true; flag.unlock()
        try? await stream?.stopCapture()
        await sys.finish()
        await mic.finish()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        switch type {
        case .audio: sys.append(sb)
        case .microphone: mic.append(sb)
        default: break
        }
    }
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        log("Capture stream stopped: \(error.localizedDescription)")
        DispatchQueue.main.async { self.restart("stream stopped") }
    }
}

// ---------------------------------------------------------------------------
// Capture method 1 (preferred): Core Audio. Independent of the display!
//  Mac audio: "process tap" (macOS 14.2+), microphone: directly via Core Audio.
// Keeps running when the screen turns off or the Mac is locked.
// ---------------------------------------------------------------------------
final class PCMTrack: TrackLike {
    let url: URL
    private var file: AVAudioFile?
    private var converter: AVAudioConverter?
    private let lock = NSLock()
    private let queue: DispatchQueue
    private var peakValue: Float = 0
    private var buffers = 0
    private var written: Double = 0
    private var startUptime: Double?
    private var framesWritten: Int64 = 0
    private var dropped = 0

    init(url: URL, label: String) { self.url = url; queue = DispatchQueue(label: "write-\(label)") }

    func takePeak() -> Float { lock.lock(); defer { lock.unlock() }; let p = peakValue; peakValue = 0; return p }
    var received: Bool { lock.lock(); defer { lock.unlock() }; return buffers > 0 }
    var count: Int { lock.lock(); defer { lock.unlock() }; return buffers }
    var writtenSeconds: Double { lock.lock(); defer { lock.unlock() }; return written }
    var droppedBuffers: Int { lock.lock(); defer { lock.unlock() }; return dropped }
    var fileBytes: Int64 {
        let n = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
        return n ?? 0
    }

    // buf must be an own copy (it is written asynchronously)
    func append(_ buf: AVAudioPCMBuffer) {
        guard buf.frameLength > 0 else { return }
        var m: Float = 0
        if let ch = buf.floatChannelData {
            for c in 0..<Int(buf.format.channelCount) {
                var i = 0
                let n = Int(buf.frameLength)
                while i < n { m = max(m, abs(ch[c][i])); i += 4 }
            }
        }
        lock.lock(); buffers += 1; peakValue = max(peakValue, m); lock.unlock()
        let t = ProcessInfo.processInfo.systemUptime
        queue.async { self.write(buf, t) }
    }

    private func write(_ buf: AVAudioPCMBuffer, _ t: Double) {
        do {
            if file == nil {
                let ch = max(1, Int(buf.format.channelCount))
                // The .aac extension (ADTS) keeps the file readable even after a crash.
                let settings: [String: Any] = [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 48000.0,
                    AVNumberOfChannelsKey: ch,
                    AVEncoderBitRateKey: 64000 * ch,
                ]
                file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            }
            guard let f = file else { return }
            var out = buf
            if !buf.format.isEqual(f.processingFormat) {   // e.g. another sample rate after a device change
                if converter == nil || !(converter!.inputFormat.isEqual(buf.format)) {
                    converter = AVAudioConverter(from: buf.format, to: f.processingFormat)
                }
                let cap = AVAudioFrameCount(Double(buf.frameLength) * f.processingFormat.sampleRate / buf.format.sampleRate) + 64
                guard let conv = converter, let o = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: cap) else { return }
                var consumed = false
                var err: NSError?
                conv.convert(to: o, error: &err) { _, status in
                    if consumed { status.pointee = .noDataNow; return nil }
                    consumed = true; status.pointee = .haveData; return buf
                }
                out = o
            }
            // Fill gaps with silence so that both tracks stay in sync (e.g. after restarting
            // only one of them). The time the Mac sleeps does not count (uptime clock).
            let sr = f.processingFormat.sampleRate
            if startUptime == nil { startUptime = t - Double(out.frameLength) / sr }
            let expected = Int64((t - startUptime!) * sr)
            let deficit = expected - (framesWritten + Int64(out.frameLength))
            if deficit > Int64(0.3 * sr) {
                var left = deficit
                while left > 0 {
                    let n = AVAudioFrameCount(min(left, Int64(sr)))
                    if let z = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: n) {
                        z.frameLength = n
                        for c in 0..<Int(f.processingFormat.channelCount) { memset(z.floatChannelData![c], 0, Int(n) * MemoryLayout<Float>.size) }
                        try f.write(from: z)
                    }
                    left -= Int64(n)
                }
                framesWritten += deficit
                lock.lock(); written += Double(deficit) / sr; lock.unlock()
                log("\(url.lastPathComponent): \(String(format: "%.1f", Double(deficit) / sr)) s gap filled with silence")
            }
            try f.write(from: out)
            framesWritten += Int64(out.frameLength)
            lock.lock(); written += Double(out.frameLength) / out.format.sampleRate; lock.unlock()
        } catch {
            lock.lock(); dropped += 1; lock.unlock()
            log("Write error (\(url.lastPathComponent)): \(error.localizedDescription)")
        }
    }

    func finish() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            queue.async { self.file = nil; cont.resume() }   // the file is finished when it is released
        }
    }
}

func copyBuffer(_ src: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
    guard let dst = AVAudioPCMBuffer(pcmFormat: src.format, frameCapacity: src.frameLength) else { return nil }
    dst.frameLength = src.frameLength
    let s = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: src.audioBufferList))
    let d = UnsafeMutableAudioBufferListPointer(dst.mutableAudioBufferList)
    for i in 0..<min(s.count, d.count) {
        if let sp = s[i].mData, let dp = d[i].mData { memcpy(dp, sp, Int(min(s[i].mDataByteSize, d[i].mDataByteSize))) }
    }
    return dst
}

// The microphone is recorded as MONO: first channel only. The built-in MacBook microphone
// delivers 3 channels, and AVAudioFormat / AAC files cannot describe that without a
// channel layout (crash: "Missing required key AVChannelLayoutKey"). Float32 only.
func monoBuffer(_ abl: UnsafePointer<AudioBufferList>, _ asbd: AudioStreamBasicDescription, _ format: AVAudioFormat) -> AVAudioPCMBuffer? {
    let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: abl))
    guard let first = list.first, let src = first.mData?.assumingMemoryBound(to: Float.self),
          asbd.mBytesPerFrame > 0, asbd.mChannelsPerFrame > 0 else { return nil }
    let frames = Int(first.mDataByteSize / asbd.mBytesPerFrame)
    let step = asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0 ? 1 : Int(asbd.mChannelsPerFrame)
    guard frames > 0, let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
          let dst = out.floatChannelData?[0] else { return nil }
    out.frameLength = AVAudioFrameCount(frames)
    for f in 0..<frames { dst[f] = src[f * step] }
    return out
}

func audioProp<T>(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector, _ value: inout T, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> OSStatus {
    var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    var size = UInt32(MemoryLayout<T>.size)
    return AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &value)
}

final class HALEngine: Engine {
    let sys: PCMTrack, mic: PCMTrack
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var keepDev = AudioObjectID(kAudioObjectUnknown)
    private var keepProc: AudioDeviceIOProcID?
    private var tapRate = Float64(0)
    private var micDev = AudioDeviceID(kAudioObjectUnknown)
    private var micProc: AudioDeviceIOProcID?
    private let keepQueue = DispatchQueue(label: "core-audio-silence")
    private let micQueue = DispatchQueue(label: "core-audio-mic")
    private let ioQueue = DispatchQueue(label: "core-audio-io")
    private let flag = NSLock()
    private var restartingFlag = false
    private var stoppingFlag = false
    private var lastRestartEnd = Date.distantPast

    init(sys: PCMTrack, mic: PCMTrack) { self.sys = sys; self.mic = mic }

    var isRestarting: Bool { flag.lock(); defer { flag.unlock() }; return restartingFlag }
    private var isStopping: Bool { flag.lock(); defer { flag.unlock() }; return stoppingFlag }

    func start() async throws {
        try startKeepAlive()
        do { try startTap() } catch { stopKeepAlive(); throw error }
        do { try startMic() } catch { stopTap(); stopKeepAlive(); throw error }
        flag.lock(); lastRestartEnd = Date(); flag.unlock()   // ignore notifications right after the start
    }

    private func fail(_ text: String) -> NSError { NSError(domain: "rec", code: 2, userInfo: [NSLocalizedDescriptionKey: text]) }

    //--- Mac audio via a process tap ---------------------------------------
    private func startTap() throws {
        let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        desc.uuid = UUID()
        desc.muteBehavior = .unmuted
        desc.isPrivate = true
        desc.name = "Meeting recording"
        var tap = AudioObjectID(kAudioObjectUnknown)
        var err = AudioHardwareCreateProcessTap(desc, &tap)
        guard err == noErr else { throw fail("Cannot capture the Mac audio (error \(err))") }
        tapID = tap

        var asbd = AudioStreamBasicDescription()
        err = audioProp(tap, kAudioTapPropertyFormat, &asbd)
        guard err == noErr else { stopTap(); throw fail("Unknown Mac audio format (error \(err))") }

        var outDev = AudioObjectID(kAudioObjectUnknown)
        err = audioProp(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, &outDev)
        var uidRef: Unmanaged<CFString>?
        guard err == noErr, audioProp(outDev, kAudioDevicePropertyDeviceUID, &uidRef) == noErr, let outUID = uidRef?.takeRetainedValue() as String? else {
            stopTap(); throw fail("No output device found")
        }
        let dict: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Meeting recording tap",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: desc.uuid.uuidString]],
        ]
        var agg = AudioObjectID(kAudioObjectUnknown)
        err = AudioHardwareCreateAggregateDevice(dict as CFDictionary, &agg)
        guard err == noErr else { stopTap(); throw fail("Cannot create the capture device (error \(err))") }
        aggID = agg

        // The data arrives at the rate of the output device (headphones often 44.1 or 16 kHz),
        // even if the tap itself reports 48 kHz. Wrong rate = distorted, choppy sound.
        var rate = Float64(0)
        if audioProp(agg, kAudioDevicePropertyNominalSampleRate, &rate) == noErr && rate > 0 { asbd.mSampleRate = rate }
        guard let fmt = AVAudioFormat(streamDescription: &asbd) else { stopTap(); throw fail("Mac audio format cannot be used") }
        log("Mac audio format: \(Int(fmt.sampleRate)) Hz, \(fmt.channelCount) channel(s)")
        tapRate = outputRate(outDev)

        var proc: AudioDeviceIOProcID?
        err = AudioDeviceCreateIOProcIDWithBlock(&proc, agg, ioQueue) { [weak self] _, inData, _, _, _ in
            guard let self = self else { return }
            // If the output device also has inputs, they come first; the tap is the last one.
            let all = UnsafeMutablePointer(mutating: inData)
            let buffers = UnsafeMutableAudioBufferListPointer(all)
            guard buffers.count > 0 else { return }
            var last = AudioBufferList(mNumberBuffers: 1, mBuffers: buffers[buffers.count - 1])
            let oneBuffer = fmt.isInterleaved || fmt.channelCount == 1
            let copied: AVAudioPCMBuffer? = withUnsafeMutablePointer(to: &last) { one in
                AVAudioPCMBuffer(pcmFormat: fmt, bufferListNoCopy: oneBuffer ? one : all, deallocator: nil).flatMap { copyBuffer($0) }
            }
            guard let copy = copied else { return }
            self.sys.append(copy)
        }
        guard err == noErr, let p = proc else { stopTap(); throw fail("Could not start the capture (error \(err))") }
        procID = p
        err = AudioDeviceStart(agg, p)
        guard err == noErr else { stopTap(); throw fail("Capture device does not start (error \(err))") }
    }

    private func stopTap() {
        if aggID != kAudioObjectUnknown {
            if let p = procID { AudioDeviceStop(aggID, p); AudioDeviceDestroyIOProcID(aggID, p) }
            AudioHardwareDestroyAggregateDevice(aggID)
        }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        procID = nil; aggID = AudioObjectID(kAudioObjectUnknown); tapID = AudioObjectID(kAudioObjectUnknown)
    }

    private func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioObjectID {
        var dev = AudioObjectID(kAudioObjectUnknown)
        _ = audioProp(AudioObjectID(kAudioObjectSystemObject), selector, &dev)
        return dev
    }

    //--- Silent keep-alive: keeps the output device running ----------------
    // Without a running output device the tap delivers NO data at all during pauses
    // (the silence would be missing in the file, and a real failure could not be told
    // from silence). That is why we write zeros to the output device.
    private func startKeepAlive() throws {
        let dev = defaultDevice(kAudioHardwarePropertyDefaultOutputDevice)
        guard dev != kAudioObjectUnknown else { throw fail("No output device found") }
        var proc: AudioDeviceIOProcID?
        var err = AudioDeviceCreateIOProcIDWithBlock(&proc, dev, keepQueue) { _, _, _, outData, _ in
            for b in UnsafeMutableAudioBufferListPointer(outData) {
                if let d = b.mData { memset(d, 0, Int(b.mDataByteSize)) }
            }
        }
        guard err == noErr, let p = proc else { throw fail("Cannot play silence (error \(err))") }
        err = AudioDeviceStart(dev, p)
        guard err == noErr else { AudioDeviceDestroyIOProcID(dev, p); throw fail("Output device does not start (error \(err))") }
        keepDev = dev; keepProc = p
    }

    private func stopKeepAlive() {
        if let p = keepProc { AudioDeviceStop(keepDev, p); AudioDeviceDestroyIOProcID(keepDev, p) }
        keepProc = nil; keepDev = AudioObjectID(kAudioObjectUnknown)
    }

    //--- Microphone: always the built-in one, directly via Core Audio ------
    // (Deliberately not AVAudioEngine: with Bluetooth headphones as default device
    // the format did not match there, and the program crashed.)
    private func builtInMicDevice() -> AudioDeviceID? {
        let found = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInMicrophone, .microphone, .external], mediaType: .audio, position: .unspecified)
            .devices.first { $0.transportType == 0x626C746E }   // 'bltn' = built-in
        guard let uid = found?.uniqueID else { return nil }
        var cf = uid as CFString
        var dev = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let st = withUnsafeMutablePointer(to: &cf) { AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, UInt32(MemoryLayout<CFString>.size), $0, &size, &dev) }
        if st == noErr && dev != kAudioObjectUnknown { log("Microphone: \(found?.localizedName ?? uid) (built-in)"); return dev }
        return nil
    }

    private func startMic() throws {
        var dev = builtInMicDevice() ?? AudioDeviceID(kAudioObjectUnknown)
        if dev == kAudioObjectUnknown {
            log("No built-in microphone found, using the default microphone.")
            dev = defaultDevice(kAudioHardwarePropertyDefaultInputDevice)
        }
        guard dev != kAudioObjectUnknown else { throw fail("No microphone available") }
        var asbd = AudioStreamBasicDescription()
        var err = audioProp(dev, kAudioDevicePropertyStreamFormat, &asbd, scope: kAudioObjectPropertyScopeInput)
        guard err == noErr, asbd.mFormatID == kAudioFormatLinearPCM, asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              asbd.mBitsPerChannel == 32, asbd.mChannelsPerFrame > 0, asbd.mSampleRate > 0,
              let fmt = AVAudioFormat(standardFormatWithSampleRate: asbd.mSampleRate, channels: 1) else {
            throw fail("Unknown microphone format (error \(err), \(asbd.mChannelsPerFrame) channels, \(asbd.mBitsPerChannel) bit)")
        }
        let micFormat = asbd
        log("Microphone format: \(Int(asbd.mSampleRate)) Hz, \(asbd.mChannelsPerFrame) channel(s), recorded as mono")
        var proc: AudioDeviceIOProcID?
        err = AudioDeviceCreateIOProcIDWithBlock(&proc, dev, micQueue) { [weak self] _, inData, _, _, _ in
            guard let mono = monoBuffer(inData, micFormat, fmt) else { return }
            self?.mic.append(mono)
        }
        guard err == noErr, let p = proc else { throw fail("Cannot use the microphone (error \(err))") }
        err = AudioDeviceStart(dev, p)
        guard err == noErr else { AudioDeviceDestroyIOProcID(dev, p); throw fail("Microphone does not start (error \(err))") }
        micDev = dev; micProc = p
    }

    private func stopMic() {
        if let p = micProc { AudioDeviceStop(micDev, p); AudioDeviceDestroyIOProcID(micDev, p) }
        micProc = nil; micDev = AudioDeviceID(kAudioObjectUnknown)
    }

    private func outputRate(_ dev: AudioObjectID) -> Float64 {
        var rate = Float64(0)
        _ = audioProp(dev, kAudioDevicePropertyNominalSampleRate, &rate)
        return rate
    }

    // Another output device (headphones in/out) or another sample rate (headset
    // switches to call mode)? Then set up the Mac audio again.
    func checkDevices() {
        let out = defaultDevice(kAudioHardwarePropertyDefaultOutputDevice)
        if keepDev != kAudioObjectUnknown && out != kAudioObjectUnknown && out != keepDev {
            restartParts("output device changed", sys: true, mic: false, force: true)
        } else if keepDev != kAudioObjectUnknown && out == keepDev && tapRate > 0 && outputRate(out) != tapRate {
            restartParts("sample rate changed", sys: true, mic: false, force: true)
        }
    }

    func restart(_ reason: String, sysStalled: Bool, micStalled: Bool) {
        restartParts(reason, sys: sysStalled, mic: micStalled, force: false)
    }

    // Restarts only the failed part (Mac audio and/or microphone); the file stays the same.
    func restartParts(_ reason: String, sys doSys: Bool, mic doMic: Bool, force: Bool) {
        flag.lock()
        if restartingFlag || stoppingFlag || (!force && Date().timeIntervalSince(lastRestartEnd) < 5) { flag.unlock(); return }
        restartingFlag = true
        flag.unlock()
        let parts = (doSys ? "Mac audio " : "") + (doMic ? "microphone" : "")
        log("Restart: \(parts) (\(reason))")
        Task {
            if doSys {
                stopTap(); stopKeepAlive()
                while !isStopping {
                    do { try startKeepAlive(); try startTap(); log("Mac audio is running again"); break }
                    catch {
                        stopTap(); stopKeepAlive()
                        log("Cannot restart Mac audio yet (\(error.localizedDescription)), retrying in 3 s")
                        try? await Task.sleep(nanoseconds: 3_000_000_000)
                    }
                }
            }
            if doMic {
                stopMic()
                while !isStopping {
                    do { try startMic(); log("Microphone is running again"); break }
                    catch {
                        stopMic()
                        log("Cannot restart the microphone yet (\(error.localizedDescription)), retrying in 3 s")
                        try? await Task.sleep(nanoseconds: 3_000_000_000)
                    }
                }
            }
            if isStopping { stopMic(); stopTap(); stopKeepAlive() }
            flag.lock(); restartingFlag = false; lastRestartEnd = Date(); flag.unlock()
        }
    }

    func stop() async {
        flag.lock(); stoppingFlag = true; flag.unlock()
        stopMic(); stopTap(); stopKeepAlive()
        await sys.finish()
        await mic.finish()
    }

    func debugKill() async {
        if let p = procID { AudioDeviceStop(aggID, p) }   // Mac audio stops, the microphone keeps running
    }
}

guard CommandLine.arguments.count >= 3 else { log("Usage: recorder <system.aac> <mic.aac>"); exit(2) }
let sysURL = URL(fileURLWithPath: CommandLine.arguments[1])
let micURL = URL(fileURLWithPath: CommandLine.arguments[2])
// Prefer Core Audio (independent of the display); ScreenCaptureKit only as fallback
let halSys = PCMTrack(url: sysURL, label: "mac"), halMic = PCMTrack(url: micURL, label: "mic")
var sysTrack: TrackLike = halSys
var micTrack: TrackLike = halMic
var engine: Engine = HALEngine(sys: halSys, mic: halMic)
var engineName = "Core Audio"
let started = Date()

// Level meter in dB (logarithmic like the ear): -66 dB (barely audible) to -6 dB (loud).
// So even quiet speech shows a clear deflection.
func bar(_ p: Float) -> String {
    let cells = 10
    let db: Float = p > 0.00002 ? 20 * Float(log10(Double(p))) : -100
    let level = max(0, min(cells, Int(((db + 66) / 60 * Float(cells)).rounded())))
    return "[" + String(repeating: "#", count: level) + String(repeating: ".", count: cells - level) + "]"
}
var sources: [DispatchSourceSignal] = []
for sig in [SIGINT, SIGTERM] {
    signal(sig, SIG_IGN)
    let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    src.setEventHandler {
        Task {
            await engine.stop()
            log("Recording finished cleanly")
            print("")
            exit(0)
        }
    }
    src.resume()
    sources.append(src)
}

Task {
    // Check the microphone permission (and ask if needed), so that a problem is visible
    let micAuth = AVCaptureDevice.authorizationStatus(for: .audio)
    let names: [AVAuthorizationStatus: String] = [.notDetermined: "not asked yet", .restricted: "restricted", .denied: "DENIED", .authorized: "allowed"]
    log("Microphone permission: \(names[micAuth] ?? "?")")
    if micAuth == .notDetermined {
        let ok = await AVCaptureDevice.requestAccess(for: .audio)
        log("Microphone permission after asking: \(ok ? "allowed" : "DENIED")")
    }
    log("Default microphone: \(AVCaptureDevice.default(for: .audio)?.localizedName ?? "NONE FOUND")")
    var started = false
    if ProcessInfo.processInfo.environment["RECORDER_ENGINE"] != "sck" {
        do { try await engine.start(); started = true; log("Capture method: Core Audio (keeps running with the screen off)") }
        catch {
            log("Core Audio capture not possible: \(error.localizedDescription)")
            await engine.stop()
        }
    }
    if !started {
        log("Capture method: ScreenCaptureKit (warning: stops when the screen turns off)")
        engineName = "ScreenCaptureKit"
        // This method can only write .m4a (not .aac)
        let s = Track(url: sysURL.deletingPathExtension().appendingPathExtension("m4a"))
        let m = Track(url: micURL.deletingPathExtension().appendingPathExtension("m4a"))
        sysTrack = s; micTrack = m
        let rec = Recorder(sys: s, mic: m)
        engine = rec
        do { try await rec.start() }
        catch {
            log("Could not start recording: \(error.localizedDescription)")
            log("Tip: System Settings > Privacy & Security: Terminal needs \"Screen & System Audio Recording\" and \"Microphone\".")
            exit(1)
        }
    }
}

// Menu bar item instead of a dialog window: shows the time, click -> "Stop recording"
final class MenuHandler: NSObject {
    @objc func stopTapped() {
        Task {
            await engine.stop()
            log("Recording finished cleanly")
            print("")
            exit(0)
        }
    }
}
let menuHandler = MenuHandler()
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
let menu = NSMenu()
let infoItem = NSMenuItem(title: "Recording", action: nil, keyEquivalent: "")
infoItem.isEnabled = false
menu.addItem(infoItem)
menu.addItem(NSMenuItem.separator())
let stopItem = NSMenuItem(title: "Stop recording", action: #selector(MenuHandler.stopTapped), keyEquivalent: "")
stopItem.target = menuHandler
menu.addItem(stopItem)
statusItem.menu = menu

func setStatusTitle(_ text: String) {
    statusItem.button?.attributedTitle = NSAttributedString(
        string: text,
        attributes: [.foregroundColor: NSColor.systemRed, .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)])
}
setStatusTitle("● REC 00:00:00")

// Keeps the Mac from falling asleep by itself while recording (closing the lid still does)
var assertionID: IOPMAssertionID = 0
IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                            IOPMAssertionLevel(kIOPMAssertionLevelOn),
                            "Meeting recording" as CFString, &assertionID)

// Write sleep and wake to the log (for troubleshooting)
NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in log("Mac is going to sleep") }
NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in log("Mac woke up") }

var lastSys = 0, lastMic = 0, stalledSys = 0, stalledMic = 0, stalled = 0
let testRestart = ProcessInfo.processInfo.environment["RECORDER_TEST_RESTART"] != nil   // for tests only

// One tick every 0.2 s: smooth level meter. Every 5th round (1 s): clock, watchdog, log.
var tick = 0
var secSys: Float = 0, secMic: Float = 0          // peak of the last second (for the log)
var showSys: Float = 0, showMic: Float = 0        // display with slow decay
var clockText = "00:00:00", writtenText = "00:00:00", mbText = "0.0", pausedNow = false

let timer = DispatchSource.makeTimerSource(queue: .main)
timer.schedule(deadline: .now() + 0.2, repeating: 0.2)
timer.setEventHandler {
    tick += 1
    let sp = sysTrack.takePeak(), mp = micTrack.takePeak()
    secSys = max(secSys, sp); secMic = max(secMic, mp)
    showSys = max(sp, showSys * 0.75); showMic = max(mp, showMic * 0.75)

    if tick % 5 == 0 {
        let t = Int(Date().timeIntervalSince(started))
        clockText = String(format: "%02d:%02d:%02d", t / 3600, t % 3600 / 60, t % 60)
        // Watchdog: no more audio data arriving (e.g. after waking up)? Restart the stream.
        let sc = sysTrack.count, mc = micTrack.count
        stalledSys = (sc == lastSys) ? stalledSys + 1 : 0
        stalledMic = (mc == lastMic) ? stalledMic + 1 : 0
        lastSys = sc; lastMic = mc
        stalled = max(stalledSys, stalledMic)
        engine.checkDevices()
        if stalled >= 4 { engine.restart("no audio data for \(stalled) s", sysStalled: stalledSys >= 4, micStalled: stalledMic >= 4) }
        if testRestart && t == 8 { Task { log("TEST: stalling the capture"); await engine.debugKill() } }
        pausedNow = stalled >= 3 || engine.isRestarting
        // How much audio is really in the files (not the clock) and how big they are
        let wr = Int(max(sysTrack.writtenSeconds, micTrack.writtenSeconds))
        writtenText = String(format: "%02d:%02d:%02d", wr / 3600, wr % 3600 / 60, wr % 60)
        mbText = String(format: "%.1f", Double(sysTrack.fileBytes + micTrack.fileBytes) / 1_048_576)
        setStatusTitle(pausedNow ? "● REC \(clockText) (paused)" : "● REC \(clockText)")
        infoItem.title = "Written to file: \(writtenText)  ·  \(mbText) MB"
        if t % 5 == 0 { log("[\(clockText)] Mac audio: level \(String(format: "%.3f", secSys)), buffers \(sysTrack.count)  |  Mic: level \(String(format: "%.3f", secMic)), buffers \(micTrack.count)") }
        secSys = 0; secMic = 0
    }

    var line = "REC \(clockText)  Mac \(bar(showSys))  Mic \(bar(showMic))  File \(writtenText) / \(mbText) MB"
    if pausedNow { line += "  PAUSED, restarting ..." }
    else if tick >= 25 && !micTrack.received { line += "  (no microphone audio!)" }
    var ws = winsize(); _ = ioctl(STDOUT_FILENO, TIOCGWINSZ, &ws)
    if ws.ws_col > 10 && line.count > Int(ws.ws_col) - 1 { line = String(line.prefix(Int(ws.ws_col) - 1)) }   // never longer than the window
    print("\r\u{1B}[K" + line, terminator: "")
    fflush(stdout)
}
timer.resume()
app.run()
SWIFT

# 1) Provide the program (compiled only if it is missing or has changed)
if ! command -v swiftc >/dev/null 2>&1; then
  fail "The Swift compiler is missing. Install it with: xcode-select --install  (then start this file again)"
fi
HASH="$(printf '%s' "$SWIFT_SRC" | shasum | cut -c1-12)"
BIN="$CACHE/recorder-$HASH"
if [[ ! -x "$BIN" ]]; then
  clear
  echo "One-time setup: building the recorder ... (about half a minute)"
  mkdir -p "$CACHE"
  rm -f "$CACHE"/recorder-*
  printf '%s\n' "$SWIFT_SRC" > "$CACHE/recorder.swift"
  if ! swiftc -swift-version 5 -O -suppress-warnings "$CACHE/recorder.swift" -o "$BIN"; then
    rm -f "$BIN"
    fail "The recorder could not be built. See the error message above."
  fi
fi

mkdir -p "$OUT_DIR" || fail "Could not create the folder $OUT_DIR."
STAMP="$(date +%Y-%m-%d_%H-%M)"
OUT="$OUT_DIR/Meeting_$STAMP.m4a"
# If the name exists already, append a number
N=2; while [[ -e "$OUT" ]]; do OUT="$OUT_DIR/Meeting_${STAMP}_$N.m4a"; N=$((N + 1)); done

# Raw files (two tracks + log) live in their own folder next to the recordings.
# It is deleted ONLY if everything worked - after errors or a crash it stays.
WORK="$(mktemp -d "$OUT_DIR/Raw_data_${STAMP}_XXXX")" || fail "Cannot write to $OUT_DIR."
LOG="$WORK/recording.log"
LOG_KEEP="$CACHE/last-recording.log"   # copy for troubleshooting, also after errors
trap 'cp "$LOG" "$LOG_KEEP" 2>/dev/null' EXIT

# Errors after the start: say where the raw files are
fail_keep() {
  if [[ -n "$(find "$WORK" -type f \( -name '*.aac' -o -name '*.m4a' \) -size +0 2>/dev/null)" ]]; then
    echo "${RED}The raw files were NOT deleted: $WORK${RESET}"
    fail "$1 The raw files are in: $WORK"
  fi
  cp "$LOG" "$LOG_KEEP" 2>/dev/null; rm -rf "$WORK"
  fail "$1"
}

# 3) Start recording (runs in the background, shows time and level in this window)
clear
echo "${BOLD}Recording${RESET}"
echo "Your microphone and the sound of your Mac are being recorded."
echo "${RED}Tell the other participants that you are recording.${RESET}"
echo "To stop: click ${RED}● REC${RESET} in the menu bar -> \"Stop recording\" (or press Ctrl+C)."
echo "You can minimize this window."
echo "File: $OUT"
echo
START_TS="$(date +%s)"
"$BIN" "$WORK/mac.aac" "$WORK/mic.aac" 2>"$LOG" &
REC_PID=$!

sleep 2
if ! kill -0 "$REC_PID" 2>/dev/null; then
  wait "$REC_PID"
  echo
  cat "$LOG" >&2
  fail_keep "The recording could not start. A permission is probably missing (see above)."
fi

# 4) Wait until recording is stopped: menu bar "Stop recording" or Ctrl+C
#   (Ctrl+C reaches the recorder and this script; the script carries on.)
trap ':' INT
while kill -0 "$REC_PID" 2>/dev/null; do
  wait "$REC_PID" 2>/dev/null
done
trap - INT
echo
echo
echo "Saving the recording ..."

# 5) Mix both tracks into one file
HAVE_MAC=0; HAVE_MIC=0; WARN=""; CRASHED=0
# Without this line in the log the recorder did not end normally
grep -q "Recording finished cleanly" "$LOG" || CRASHED=1
# Find the track file (.aac, with the fallback .m4a); only readable files count
track_file() {
  local f
  for f in "$WORK/$1.aac" "$WORK/$1.m4a"; do
    if [[ -s "$f" ]] && [[ -n "$(ffprobe -v error -show_entries stream=codec_type -of csv=p=0 "$f" 2>/dev/null)" ]]; then
      echo "$f"; return
    fi
  done
}
MAC_FILE="$(track_file mac)"; MIC_FILE="$(track_file mic)"
[[ -n "$MAC_FILE" ]] && HAVE_MAC=1
[[ -n "$MIC_FILE" ]] && HAVE_MIC=1

# Is a track completely silent? (e.g. missing permission for system audio)
max_volume() { ffmpeg -hide_banner -i "$1" -af volumedetect -f null - 2>&1 | sed -n 's/.*max_volume: \(-*[0-9.]*\) dB.*/\1/p' | head -1; }
SILENT=""
for T in mac mic; do
  F="$MAC_FILE"; [[ "$T" == mic ]] && F="$MIC_FILE"
  [[ -n "$F" ]] || continue
  MV="$(max_volume "$F")"
  if [[ -n "$MV" ]] && awk -v v="$MV" 'BEGIN{exit !(v <= -80)}'; then
    [[ "$T" == mac ]] && SILENT="${SILENT}The Mac audio was completely silent (nothing was playing, or Terminal lacks the \"System Audio Recording\" permission?). " || SILENT="${SILENT}The microphone was completely silent. "
  fi
done

if [[ $HAVE_MAC -eq 1 && $HAVE_MIC -eq 1 ]]; then
  ffmpeg -y -loglevel error -i "$MAC_FILE" -i "$MIC_FILE" \
    -filter_complex "[0:a]aformat=channel_layouts=mono[a0];[1:a]aformat=channel_layouts=mono[a1];[a0][a1]amix=inputs=2:duration=longest:normalize=0[a]" \
    -map "[a]" -c:a aac -b:a 96k "$OUT" || fail_keep "The tracks could not be mixed."
elif [[ $HAVE_MAC -eq 1 || $HAVE_MIC -eq 1 ]]; then
  ONE="$MAC_FILE"; [[ $HAVE_MAC -eq 0 ]] && ONE="$MIC_FILE"
  WARN="WARNING: Only one source delivered audio ("$( [[ $HAVE_MAC -eq 1 ]] && echo "Mac audio, no microphone" || echo "microphone, no Mac audio" )"). Details are in the Terminal window."
  echo "${RED}Warning: only one source delivered audio ($( [[ $HAVE_MAC -eq 1 ]] && echo "Mac audio, no microphone" || echo "microphone, no Mac audio" )).${RESET}"
  echo "${RED}Recording log:${RESET}"
  grep -E "permission|Microphone:|Default microphone|stopped" "$LOG" | head -5
  ffmpeg -y -loglevel error -i "$ONE" -ac 1 -c:a aac -b:a 96k "$OUT" || fail_keep "The recording could not be saved."
else
  fail_keep "No sound was recorded. Check the permissions for Terminal (Screen & System Audio Recording, Microphone)."
fi

# Check: how long is the file really, compared with how long the recording ran?
fmt_duration() { local s="$1"; if (( s >= 3600 )); then printf '%d h %02d min' $((s / 3600)) $((s % 3600 / 60)); elif (( s >= 60 )); then printf '%d min %02d s' $((s / 60)) $((s % 60)); else printf '%d s' "$s"; fi; }
ELAPSED=$(( $(date +%s) - START_TS ))
FILE_SECS="$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$OUT" 2>/dev/null | cut -d. -f1)"
FILE_SECS="${FILE_SECS:-0}"
LENGTH_INFO="Length of the file: $(fmt_duration "$FILE_SECS")  (recording ran $(fmt_duration "$ELAPSED"))"
echo "$LENGTH_INFO"
MISSING=$(( ELAPSED - FILE_SECS ))
if (( MISSING > 30 && MISSING * 20 > ELAPSED )); then
  LOSS="WARNING: About $(fmt_duration "$MISSING") are missing in the file (for example because the Mac slept or the capture failed)."
  echo "${RED}$LOSS${RESET}"
  WARN="${WARN:+$WARN }$LOSS"
fi
if [[ -n "$SILENT" ]]; then
  echo "${RED}WARNING: $SILENT${RESET}"
  WARN="${WARN:+$WARN }WARNING: $SILENT"
fi
echo "${GREEN}Saved: $OUT${RESET}"
if (( CRASHED )); then
  CRASH="WARNING: The recorder crashed. The file only contains the audio up to the crash. Raw files: $WORK"
  echo "${RED}$CRASH${RESET}"
  WARN="${WARN:+$WARN }$CRASH"
else
  cp "$LOG" "$LOG_KEEP" 2>/dev/null
  rm -rf "$WORK"
fi

# 6) Final dialog, optionally transcribe right away
# The texts are passed to AppleScript as arguments: quotes in a warning
# or in a path must not break the script. "activate" brings the dialog to the front.
read -r -d '' DONE_DIALOG <<'APPLESCRIPT'
on run argv
  set msg to "Recording saved:" & return & return & item 1 of argv & return & item 2 of argv & return & return & item 3 of argv
  set btns to {"Delete", "Keep"}
  set defaultBtn to "Keep"
  if item 4 of argv is "1" then
    set btns to {"Delete", "Keep", "Transcribe"}
    set defaultBtn to "Transcribe"
  end if
  activate
  display dialog msg buttons btns default button defaultBtn with title "Record"
end run
APPLESCRIPT
CAN_TRANSCRIBE=0; [[ -x "$HERE/Transcribe.command" ]] && CAN_TRANSCRIBE=1
ANSWER="$(osascript -e "$DONE_DIALOG" "$(basename "$OUT")" "$LENGTH_INFO" "$WARN" "$CAN_TRANSCRIBE")" || echo "${RED}The final dialog could not be shown. The recording is saved.${RESET}"
if [[ "$ANSWER" == *"Delete"* ]]; then
  # Move to the Trash instead of deleting for good, in case of a wrong click
  to_trash() {
    /usr/bin/trash "$1" 2>/dev/null || mv -n "$1" "$HOME/.Trash/" 2>/dev/null
    [[ ! -e "$1" ]]
  }
  FAILED=0
  to_trash "$OUT" || FAILED=1
  if [[ -d "$WORK" ]]; then to_trash "$WORK" || FAILED=1; fi   # raw files (only still there after a crash)
  if (( FAILED )); then
    echo "${RED}The recording could not be moved to the Trash: $OUT${RESET}"
    exit 1
  fi
  echo "The recording is now in the Trash."
  close_window
  exit 0
fi
if [[ "$ANSWER" == *"Transcribe"* ]]; then
  "$HERE/Transcribe.command" "$OUT"
  exit $?
fi
[[ -z "$WARN" && -n "$ANSWER" ]] && close_window   # with a warning the window stays open
exit 0
