#!/usr/bin/env bash
# __Aufnehmen.command – Meeting aufnehmen: Mikrofon + Ton des Macs (Zoom, Teams, Slack ...).
# Starten (Doppelklick, Spotlight ...): Die Aufnahme beginnt sofort. Beenden über das
# rote REC-Symbol in der Menüleiste. Ergebnis: eine .m4a in ~/Aufnahmen,
# die du direkt mit __Transkribieren.command transkribieren kannst.
#
# Kein BlackHole nötig: Der Ton des Macs wird direkt über Core Audio abgegriffen,
# das Mikrofon (immer das eingebaute) ebenfalls direkt über Core Audio. Das läuft auch weiter,
# wenn der Bildschirm ausgeht oder der Mac gesperrt ist.
# Dafür ist ein kleines Swift-Programm eingebettet, das beim ersten Start
# kompiliert wird (braucht die Xcode Command Line Tools: xcode-select --install).
# Beim ersten Mal fragt macOS nach "Systemaudio-Aufnahme" und "Mikrofon" für das
# Terminal. Beides erlauben (Systemeinstellungen > Datenschutz & Sicherheit).
# Wichtig: Sag den anderen Teilnehmenden, dass du aufnimmst.

export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
HERE="$(cd "$(dirname "$0")" && pwd)"
MY_TTY="$(tty)"

OUT_DIR="${AUFNAHMEN_ORDNER:-$HOME/Aufnahmen}"
CACHE="$HOME/Library/Caches/transkribieren"

RED=$'\033[1;31m'; GREEN=$'\033[1;32m'; BOLD=$'\033[1m'; RESET=$'\033[0m'

close_window() {
  nohup osascript -e "tell application \"Terminal\" to close (every window whose tty of selected tab is \"$MY_TTY\")" >/dev/null 2>&1 &
  disown
}
fail() {
  echo "${RED}$1${RESET}" >&2
  osascript -e 'display dialog "Das hat nicht geklappt. Die Fehlermeldung steht im Terminal-Fenster." buttons {"OK"} default button "OK" with icon stop' >/dev/null 2>&1
  exit 1
}

# ---------------------------------------------------------------
# Eingebettetes Swift-Programm (nimmt Mac-Ton und Mikrofon getrennt auf)
# ---------------------------------------------------------------
read -r -d '' SWIFT_SRC <<'SWIFT'
import Foundation
import AVFoundation
import ScreenCaptureKit
import AppKit
import IOKit.pwr_mgt
import CoreAudio

// Gemeinsame Schnittstelle der beiden Aufnahme-Wege (Spuren und Engine)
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
    func debugKill() async      // nur zum Testen: Aufnahme absichtlich abwürgen
}

// Nimmt Ton des Macs (System) und Mikrofon getrennt in zwei Dateien auf.
// Aufruf: aufnehmen <system.aac> <mikro.aac>  (Ersatzweg schreibt .m4a daneben)
// Beenden: SIGINT oder SIGTERM (die Dateien werden sauber abgeschlossen).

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
            guard let w = try? AVAssetWriter(outputURL: url, fileType: .m4a) else { log("Kann \(url.path) nicht anlegen"); return }
            w.movieFragmentInterval = CMTime(seconds: 10, preferredTimescale: 600)   // auch bei Absturz lesbar
            let inp = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
            inp.expectsMediaDataInRealTime = true
            w.add(inp)
            guard w.startWriting() else { log("Schreiben startet nicht: \(String(describing: w.error))"); return }
            w.startSession(atSourceTime: sb.presentationTimeStamp)
            writer = w; input = inp
        }
        if let inp = input, inp.isReadyForMoreMediaData, inp.append(sb) {
            lock.lock(); written += CMTimeGetSeconds(CMSampleBufferGetDuration(sb)); lock.unlock()
        } else {
            lock.lock(); dropped += 1; lock.unlock()
        }
    }

    // Sekunden Ton, die wirklich in die Datei geschrieben wurden (nicht Uhrzeit!)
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

    // Der Stream stirbt, wenn der Mac schläft (z. B. Deckel zu: "Keine Displays ...").
    // Dann starten wir ihn neu und versuchen es, bis er wieder läuft. Die Dateien
    // (Writer) bleiben dieselben, die Aufnahme geht also in derselben Datei weiter.
    func restart(_ reason: String, sysStalled: Bool, micStalled: Bool) { restart(reason) }
    func checkDevices() {}

    func restart(_ reason: String) {
        flag.lock()
        if restartingFlag || stoppingFlag || Date().timeIntervalSince(lastRestartEnd) < 5 { flag.unlock(); return }
        restartingFlag = true
        flag.unlock()
        log("Aufnahme-Stream wird neu gestartet (\(reason))")
        Task {
            try? await stream?.stopCapture()
            stream = nil
            while !isStopping {
                do {
                    try await start()
                    log("Aufnahme-Stream läuft wieder")
                    if isStopping { try? await stream?.stopCapture() }
                    break
                } catch {
                    log("Neustart noch nicht möglich (\(error.localizedDescription)), neuer Versuch in 3 s")
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                }
            }
            flag.lock(); restartingFlag = false; lastRestartEnd = Date(); flag.unlock()
        }
    }

    func start() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first else { throw NSError(domain: "rec", code: 1, userInfo: [NSLocalizedDescriptionKey: "Kein Bildschirm gefunden"]) }
        let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        let cfg = SCStreamConfiguration()
        cfg.width = 2; cfg.height = 2                      // wir brauchen kein Bild
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        cfg.capturesAudio = true
        cfg.sampleRate = 48000
        cfg.channelCount = 2
        cfg.excludesCurrentProcessAudio = true
        cfg.captureMicrophone = true
        // Immer das eingebaute Mikrofon des Macs nehmen, nicht das (Bluetooth-)Headset
        // (Transport-Typ 'bltn' = eingebaut; Bluetooth-Geräte melden sich sonst auch als "Mikrofon")
        let builtIn = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInMicrophone, .microphone, .external], mediaType: .audio, position: .unspecified)
            .devices.first { $0.transportType == 0x626C746E }
        if let mic = builtIn {
            cfg.microphoneCaptureDeviceID = mic.uniqueID
            log("Aufnahme-Mikrofon: \(mic.localizedName) (eingebaut)")
        } else {
            log("Kein eingebautes Mikrofon gefunden, nehme das Standard-Mikrofon.")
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
        log("Aufnahme-Stream gestoppt: \(error.localizedDescription)")
        DispatchQueue.main.async { self.restart("Stream gestoppt") }
    }
}

// ---------------------------------------------------------------------------
// Aufnahme-Weg 1 (bevorzugt): Core Audio. Unabhängig vom Bildschirm!
//   Mac-Ton: "Process Tap" (macOS 14.2+), Mikrofon: direkt per Core Audio.
// Läuft weiter, wenn der Bildschirm ausgeht oder der Mac gesperrt ist.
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

    init(url: URL, label: String) { self.url = url; queue = DispatchQueue(label: "schreiben-\(label)") }

    func takePeak() -> Float { lock.lock(); defer { lock.unlock() }; let p = peakValue; peakValue = 0; return p }
    var received: Bool { lock.lock(); defer { lock.unlock() }; return buffers > 0 }
    var count: Int { lock.lock(); defer { lock.unlock() }; return buffers }
    var writtenSeconds: Double { lock.lock(); defer { lock.unlock() }; return written }
    var droppedBuffers: Int { lock.lock(); defer { lock.unlock() }; return dropped }
    var fileBytes: Int64 {
        let n = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
        return n ?? 0
    }

    // buf muss eine eigene Kopie sein (wird asynchron geschrieben)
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
                // Die Endung .aac (ADTS) sorgt dafür, dass die Datei auch nach einem Absturz lesbar ist.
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
            if !buf.format.isEqual(f.processingFormat) {   // z. B. andere Abtastrate nach einem Gerätewechsel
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
            // Lücken mit Stille füllen, damit beide Spuren zeitgleich bleiben (z. B. nach einem
            // Neustart nur einer Spur). Die Schlafzeit des Macs zählt nicht (Uptime-Uhr).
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
                log("\(url.lastPathComponent): \(String(format: "%.1f", Double(deficit) / sr)) s Lücke mit Stille gefüllt")
            }
            try f.write(from: out)
            framesWritten += Int64(out.frameLength)
            lock.lock(); written += Double(out.frameLength) / out.format.sampleRate; lock.unlock()
        } catch {
            lock.lock(); dropped += 1; lock.unlock()
            log("Schreibfehler (\(url.lastPathComponent)): \(error.localizedDescription)")
        }
    }

    func finish() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            queue.async { self.file = nil; cont.resume() }   // Datei wird beim Freigeben abgeschlossen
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
    private let keepQueue = DispatchQueue(label: "core-audio-stille")
    private let micQueue = DispatchQueue(label: "core-audio-mikro")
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
        flag.lock(); lastRestartEnd = Date(); flag.unlock()   // Meldungen direkt nach dem Start ignorieren
    }

    private func fail(_ text: String) -> NSError { NSError(domain: "rec", code: 2, userInfo: [NSLocalizedDescriptionKey: text]) }

    // --- Mac-Ton über einen Process Tap -------------------------------------
    private func startTap() throws {
        let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        desc.uuid = UUID()
        desc.muteBehavior = .unmuted
        desc.isPrivate = true
        desc.name = "Meeting-Aufnahme"
        var tap = AudioObjectID(kAudioObjectUnknown)
        var err = AudioHardwareCreateProcessTap(desc, &tap)
        guard err == noErr else { throw fail("Ton des Macs nicht abgreifbar (Fehler \(err))") }
        tapID = tap

        var asbd = AudioStreamBasicDescription()
        err = audioProp(tap, kAudioTapPropertyFormat, &asbd)
        guard err == noErr else { stopTap(); throw fail("Format des Mac-Tons unbekannt (Fehler \(err))") }

        var outDev = AudioObjectID(kAudioObjectUnknown)
        err = audioProp(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, &outDev)
        var uidRef: Unmanaged<CFString>?
        guard err == noErr, audioProp(outDev, kAudioDevicePropertyDeviceUID, &uidRef) == noErr, let outUID = uidRef?.takeRetainedValue() as String? else {
            stopTap(); throw fail("Kein Ausgabegerät gefunden")
        }
        let dict: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Meeting-Aufnahme-Tap",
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
        guard err == noErr else { stopTap(); throw fail("Aufnahme-Gerät nicht erstellbar (Fehler \(err))") }
        aggID = agg

        // Die Daten kommen im Takt des Ausgabegeräts (Kopfhörer oft 44,1 oder 16 kHz),
        // auch wenn der Tap selbst 48 kHz meldet. Falsche Rate = verzerrter, löchriger Ton.
        var rate = Float64(0)
        if audioProp(agg, kAudioDevicePropertyNominalSampleRate, &rate) == noErr && rate > 0 { asbd.mSampleRate = rate }
        guard let fmt = AVAudioFormat(streamDescription: &asbd) else { stopTap(); throw fail("Format des Mac-Tons nicht nutzbar") }
        log("Mac-Ton-Format: \(Int(fmt.sampleRate)) Hz, \(fmt.channelCount) Kanal/Kanäle")
        tapRate = outputRate(outDev)

        var proc: AudioDeviceIOProcID?
        err = AudioDeviceCreateIOProcIDWithBlock(&proc, agg, ioQueue) { [weak self] _, inData, _, _, _ in
            guard let self = self else { return }
            // Hat das Ausgabegerät auch Eingänge, stehen diese vorne; der Tap ist der letzte.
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
        guard err == noErr, let p = proc else { stopTap(); throw fail("Aufnahme konnte nicht gestartet werden (Fehler \(err))") }
        procID = p
        err = AudioDeviceStart(agg, p)
        guard err == noErr else { stopTap(); throw fail("Aufnahme-Gerät startet nicht (Fehler \(err))") }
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

    // --- Stiller Dauerton: hält das Ausgabegerät am Laufen -------------------
    // Ohne laufendes Ausgabegerät liefert der Tap in Sprechpausen GAR keine Daten
    // (die Stille würde in der Datei fehlen, und ein echter Ausfall wäre nicht von
    // Stille zu unterscheiden). Wir schreiben deshalb Nullen auf das Ausgabegerät.
    private func startKeepAlive() throws {
        let dev = defaultDevice(kAudioHardwarePropertyDefaultOutputDevice)
        guard dev != kAudioObjectUnknown else { throw fail("Kein Ausgabegerät gefunden") }
        var proc: AudioDeviceIOProcID?
        var err = AudioDeviceCreateIOProcIDWithBlock(&proc, dev, keepQueue) { _, _, _, outData, _ in
            for b in UnsafeMutableAudioBufferListPointer(outData) {
                if let d = b.mData { memset(d, 0, Int(b.mDataByteSize)) }
            }
        }
        guard err == noErr, let p = proc else { throw fail("Stiller Ton nicht möglich (Fehler \(err))") }
        err = AudioDeviceStart(dev, p)
        guard err == noErr else { AudioDeviceDestroyIOProcID(dev, p); throw fail("Ausgabegerät startet nicht (Fehler \(err))") }
        keepDev = dev; keepProc = p
    }

    private func stopKeepAlive() {
        if let p = keepProc { AudioDeviceStop(keepDev, p); AudioDeviceDestroyIOProcID(keepDev, p) }
        keepProc = nil; keepDev = AudioObjectID(kAudioObjectUnknown)
    }

    // --- Mikrofon: immer das eingebaute, direkt über Core Audio --------------
    // (Bewusst nicht AVAudioEngine: mit Bluetooth-Kopfhörern als Standard-Gerät
    //  passte dort das Format nicht, und das Programm ist abgestürzt.)
    private func builtInMicDevice() -> AudioDeviceID? {
        let found = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInMicrophone, .microphone, .external], mediaType: .audio, position: .unspecified)
            .devices.first { $0.transportType == 0x626C746E }   // 'bltn' = eingebaut
        guard let uid = found?.uniqueID else { return nil }
        var cf = uid as CFString
        var dev = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let st = withUnsafeMutablePointer(to: &cf) { AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, UInt32(MemoryLayout<CFString>.size), $0, &size, &dev) }
        if st == noErr && dev != kAudioObjectUnknown { log("Aufnahme-Mikrofon: \(found?.localizedName ?? uid) (eingebaut)"); return dev }
        return nil
    }

    private func startMic() throws {
        var dev = builtInMicDevice() ?? AudioDeviceID(kAudioObjectUnknown)
        if dev == kAudioObjectUnknown {
            log("Kein eingebautes Mikrofon gefunden, nehme das Standard-Mikrofon.")
            dev = defaultDevice(kAudioHardwarePropertyDefaultInputDevice)
        }
        guard dev != kAudioObjectUnknown else { throw fail("Kein Mikrofon verfügbar") }
        var asbd = AudioStreamBasicDescription()
        var err = audioProp(dev, kAudioDevicePropertyStreamFormat, &asbd, scope: kAudioObjectPropertyScopeInput)
        guard err == noErr, let fmt = AVAudioFormat(streamDescription: &asbd) else { throw fail("Mikrofon-Format unbekannt (Fehler \(err))") }
        log("Mikrofon-Format: \(Int(fmt.sampleRate)) Hz, \(fmt.channelCount) Kanal/Kanäle")
        var proc: AudioDeviceIOProcID?
        err = AudioDeviceCreateIOProcIDWithBlock(&proc, dev, micQueue) { [weak self] _, inData, _, _, _ in
            guard let view = AVAudioPCMBuffer(pcmFormat: fmt, bufferListNoCopy: inData, deallocator: nil),
                  let copy = copyBuffer(view) else { return }
            self?.mic.append(copy)
        }
        guard err == noErr, let p = proc else { throw fail("Mikrofon nicht nutzbar (Fehler \(err))") }
        err = AudioDeviceStart(dev, p)
        guard err == noErr else { AudioDeviceDestroyIOProcID(dev, p); throw fail("Mikrofon startet nicht (Fehler \(err))") }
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

    // Anderes Ausgabegerät (Kopfhörer rein/raus) oder andere Abtastrate (Kopfhörer
    // wechselt in den Telefonie-Modus)? Dann Mac-Ton neu aufsetzen.
    func checkDevices() {
        let out = defaultDevice(kAudioHardwarePropertyDefaultOutputDevice)
        if keepDev != kAudioObjectUnknown && out != kAudioObjectUnknown && out != keepDev {
            restartParts("anderes Ausgabegerät", sys: true, mic: false, force: true)
        } else if keepDev != kAudioObjectUnknown && out == keepDev && tapRate > 0 && outputRate(out) != tapRate {
            restartParts("andere Abtastrate", sys: true, mic: false, force: true)
        }
    }

    func restart(_ reason: String, sysStalled: Bool, micStalled: Bool) {
        restartParts(reason, sys: sysStalled, mic: micStalled, force: false)
    }

    // Startet nur den ausgefallenen Teil neu (Mac-Ton und/oder Mikrofon); die Datei bleibt dieselbe.
    func restartParts(_ reason: String, sys doSys: Bool, mic doMic: Bool, force: Bool) {
        flag.lock()
        if restartingFlag || stoppingFlag || (!force && Date().timeIntervalSince(lastRestartEnd) < 5) { flag.unlock(); return }
        restartingFlag = true
        flag.unlock()
        let parts = (doSys ? "Mac-Ton " : "") + (doMic ? "Mikrofon" : "")
        log("Neustart: \(parts) (\(reason))")
        Task {
            if doSys {
                stopTap(); stopKeepAlive()
                while !isStopping {
                    do { try startKeepAlive(); try startTap(); log("Mac-Ton läuft wieder"); break }
                    catch {
                        stopTap(); stopKeepAlive()
                        log("Mac-Ton-Neustart noch nicht möglich (\(error.localizedDescription)), neuer Versuch in 3 s")
                        try? await Task.sleep(nanoseconds: 3_000_000_000)
                    }
                }
            }
            if doMic {
                stopMic()
                while !isStopping {
                    do { try startMic(); log("Mikrofon läuft wieder"); break }
                    catch {
                        stopMic()
                        log("Mikrofon-Neustart noch nicht möglich (\(error.localizedDescription)), neuer Versuch in 3 s")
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
        if let p = procID { AudioDeviceStop(aggID, p) }   // Mac-Ton bleibt stehen, Mikrofon läuft weiter
    }
}

guard CommandLine.arguments.count >= 3 else { log("Aufruf: aufnehmen <system.aac> <mikro.aac>"); exit(2) }
let sysURL = URL(fileURLWithPath: CommandLine.arguments[1])
let micURL = URL(fileURLWithPath: CommandLine.arguments[2])
// Bevorzugt Core Audio (unabhängig vom Bildschirm); ScreenCaptureKit nur als Ersatz
let halSys = PCMTrack(url: sysURL, label: "mac"), halMic = PCMTrack(url: micURL, label: "mikro")
var sysTrack: TrackLike = halSys
var micTrack: TrackLike = halMic
var engine: Engine = HALEngine(sys: halSys, mic: halMic)
var engineName = "Core Audio"
let started = Date()

// Pegelanzeige in dB (logarithmisch wie das Ohr): -66 dB (kaum hörbar) bis -6 dB (laut).
// So zeigt auch leises Sprechen einen deutlichen Ausschlag.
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
            log("Aufnahme sauber beendet")
            print("")
            exit(0)
        }
    }
    src.resume()
    sources.append(src)
}

Task {
    // Mikrofon-Berechtigung prüfen (und bei Bedarf anfragen), damit ein Fehler sichtbar wird
    let micAuth = AVCaptureDevice.authorizationStatus(for: .audio)
    let names: [AVAuthorizationStatus: String] = [.notDetermined: "noch nicht gefragt", .restricted: "eingeschränkt", .denied: "VERWEIGERT", .authorized: "erlaubt"]
    log("Mikrofon-Berechtigung: \(names[micAuth] ?? "?")")
    if micAuth == .notDetermined {
        let ok = await AVCaptureDevice.requestAccess(for: .audio)
        log("Mikrofon-Berechtigung nach Anfrage: \(ok ? "erlaubt" : "VERWEIGERT")")
    }
    log("Standard-Mikrofon: \(AVCaptureDevice.default(for: .audio)?.localizedName ?? "KEINS GEFUNDEN")")
    var started = false
    if ProcessInfo.processInfo.environment["AUFNEHMEN_ENGINE"] != "sck" {
        do { try await engine.start(); started = true; log("Aufnahme-Weg: Core Audio (läuft auch bei ausgeschaltetem Bildschirm)") }
        catch {
            log("Core-Audio-Aufnahme nicht möglich: \(error.localizedDescription)")
            await engine.stop()
        }
    }
    if !started {
        log("Aufnahme-Weg: ScreenCaptureKit (Achtung: stoppt, wenn der Bildschirm ausgeht)")
        engineName = "ScreenCaptureKit"
        // Dieser Weg kann nur in .m4a schreiben (nicht in .aac)
        let s = Track(url: sysURL.deletingPathExtension().appendingPathExtension("m4a"))
        let m = Track(url: micURL.deletingPathExtension().appendingPathExtension("m4a"))
        sysTrack = s; micTrack = m
        let rec = Recorder(sys: s, mic: m)
        engine = rec
        do { try await rec.start() }
        catch {
            log("Konnte die Aufnahme nicht starten: \(error.localizedDescription)")
            log("Tipp: Systemeinstellungen > Datenschutz & Sicherheit: Terminal braucht \"Bildschirm- und Systemaudioaufnahme\" und \"Mikrofon\".")
            exit(1)
        }
    }
}

// Menüleisten-Symbol statt Dialog-Fenster: zeigt die Zeit, Klick -> "Aufnahme beenden"
final class MenuHandler: NSObject {
    @objc func stopTapped() {
        Task {
            await engine.stop()
            log("Aufnahme sauber beendet")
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
let infoItem = NSMenuItem(title: "Aufnahme läuft", action: nil, keyEquivalent: "")
infoItem.isEnabled = false
menu.addItem(infoItem)
menu.addItem(NSMenuItem.separator())
let stopItem = NSMenuItem(title: "Aufnahme beenden", action: #selector(MenuHandler.stopTapped), keyEquivalent: "")
stopItem.target = menuHandler
menu.addItem(stopItem)
statusItem.menu = menu

func setStatusTitle(_ text: String) {
    statusItem.button?.attributedTitle = NSAttributedString(
        string: text,
        attributes: [.foregroundColor: NSColor.systemRed, .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)])
}
setStatusTitle("● REC 00:00:00")

// Verhindert, dass der Mac während der Aufnahme von selbst einschläft (Deckel zu schläft trotzdem)
var assertionID: IOPMAssertionID = 0
IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                            IOPMAssertionLevel(kIOPMAssertionLevelOn),
                            "Meeting-Aufnahme läuft" as CFString, &assertionID)

// Schlafen und Aufwachen im Protokoll festhalten (zur Fehlersuche)
NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in log("Mac geht schlafen") }
NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in log("Mac ist aufgewacht") }

var lastSys = 0, lastMic = 0, stalledSys = 0, stalledMic = 0, stalled = 0
let testRestart = ProcessInfo.processInfo.environment["AUFNEHMEN_TEST_RESTART"] != nil   // nur zum Testen

// Ein Takt alle 0,2 s: Pegel-Anzeige flüssig aktualisieren. Jede 5. Runde (1 s): Uhr, Wächter, Protokoll.
var tick = 0
var secSys: Float = 0, secMic: Float = 0          // Spitzenwert der letzten Sekunde (fürs Protokoll)
var showSys: Float = 0, showMic: Float = 0        // Anzeige mit langsamem Abklingen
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
        // Wächter: kommen keine Audiodaten mehr an (z. B. nach dem Aufwachen), Stream neu starten
        let sc = sysTrack.count, mc = micTrack.count
        stalledSys = (sc == lastSys) ? stalledSys + 1 : 0
        stalledMic = (mc == lastMic) ? stalledMic + 1 : 0
        lastSys = sc; lastMic = mc
        stalled = max(stalledSys, stalledMic)
        engine.checkDevices()
        if stalled >= 4 { engine.restart("seit \(stalled) s keine Audiodaten", sysStalled: stalledSys >= 4, micStalled: stalledMic >= 4) }
        if testRestart && t == 8 { Task { log("TEST: Stream wird abgewürgt"); await engine.debugKill() } }
        pausedNow = stalled >= 3 || engine.isRestarting
        // Wie viel Ton wirklich in den Dateien steht (nicht die Uhrzeit) und wie groß sie sind
        let wr = Int(max(sysTrack.writtenSeconds, micTrack.writtenSeconds))
        writtenText = String(format: "%02d:%02d:%02d", wr / 3600, wr % 3600 / 60, wr % 60)
        mbText = String(format: "%.1f", Double(sysTrack.fileBytes + micTrack.fileBytes) / 1_048_576)
        setStatusTitle(pausedNow ? "● REC \(clockText) (pausiert)" : "● REC \(clockText)")
        infoItem.title = "In Datei geschrieben: \(writtenText)  ·  \(mbText) MB"
        if t % 5 == 0 { log("[\(clockText)] Mac-Ton: Pegel \(String(format: "%.3f", secSys)), Puffer \(sysTrack.count)  |  Mikro: Pegel \(String(format: "%.3f", secMic)), Puffer \(micTrack.count)") }
        secSys = 0; secMic = 0
    }

    var line = "Aufnahme \(clockText)  Mac-Ton \(bar(showSys))  Mikro \(bar(showMic))  Datei \(writtenText) / \(mbText) MB"
    if pausedNow { line += "  PAUSIERT, Neustart ..." }
    else if tick >= 25 && !micTrack.received { line += "  (kein Mikrofon-Ton!)" }
    var ws = winsize(); _ = ioctl(STDOUT_FILENO, TIOCGWINSZ, &ws)
    if ws.ws_col > 10 && line.count > Int(ws.ws_col) - 1 { line = String(line.prefix(Int(ws.ws_col) - 1)) }   // nie länger als das Fenster
    print("\r\u{1B}[K" + line, terminator: "")
    fflush(stdout)
}
timer.resume()
app.run()
SWIFT

# 1) Programm bereitstellen (wird nur kompiliert, wenn es fehlt oder sich geändert hat)
if ! command -v swiftc >/dev/null 2>&1; then
  fail "Der Swift-Compiler fehlt. Installieren mit: xcode-select --install  (danach diese Datei noch einmal starten)"
fi
HASH="$(printf '%s' "$SWIFT_SRC" | shasum | cut -c1-12)"
BIN="$CACHE/aufnehmen-$HASH"
if [[ ! -x "$BIN" ]]; then
  clear
  echo "Einmalige Einrichtung: Aufnahme-Programm wird erstellt ... (ca. eine halbe Minute)"
  mkdir -p "$CACHE"
  rm -f "$CACHE"/aufnehmen-*
  printf '%s\n' "$SWIFT_SRC" > "$CACHE/aufnehmen.swift"
  if ! swiftc -swift-version 5 -O -suppress-warnings "$CACHE/aufnehmen.swift" -o "$BIN"; then
    rm -f "$BIN"
    fail "Das Aufnahme-Programm konnte nicht erstellt werden. Siehe Fehlermeldung oben."
  fi
fi

mkdir -p "$OUT_DIR" || fail "Ordner $OUT_DIR konnte nicht angelegt werden."
STAMP="$(date +%Y-%m-%d_%H-%M)"
OUT="$OUT_DIR/Meeting_$STAMP.m4a"
# Gibt es den Namen schon, hängen wir eine Nummer an
N=2; while [[ -e "$OUT" ]]; do OUT="$OUT_DIR/Meeting_${STAMP}_$N.m4a"; N=$((N + 1)); done

# Rohdaten (zwei Spuren + Protokoll) liegen in einem eigenen Ordner neben den Aufnahmen.
# Er wird NUR gelöscht, wenn alles geklappt hat - bei Fehlern oder Absturz bleibt er erhalten.
WORK="$(mktemp -d "$OUT_DIR/Rohdaten_${STAMP}_XXXX")" || fail "In $OUT_DIR kann nicht geschrieben werden."
LOG="$WORK/aufnahme.log"
LOG_KEEP="$CACHE/letzte-aufnahme.log"   # Kopie zur Fehlersuche, auch nach Fehlern
trap 'cp "$LOG" "$LOG_KEEP" 2>/dev/null' EXIT

# Fehler nach dem Start: sagen, wo die Rohdaten liegen
fail_keep() {
  if [[ -n "$(find "$WORK" -type f \( -name '*.aac' -o -name '*.m4a' \) -size +0 2>/dev/null)" ]]; then
    echo "${RED}Die Rohdaten wurden NICHT gelöscht: $WORK${RESET}"
    fail "$1 Die Rohdaten liegen in: $WORK"
  fi
  cp "$LOG" "$LOG_KEEP" 2>/dev/null; rm -rf "$WORK"
  fail "$1"
}

# 3) Aufnahme starten (läuft im Hintergrund, zeigt Zeit und Pegel in diesem Fenster)
clear
echo "${BOLD}Aufnahme läuft${RESET}"
echo "Aufgenommen werden dein Mikrofon und der Ton deines Macs."
echo "${RED}Sag den anderen Teilnehmenden, dass du aufnimmst.${RESET}"
echo "Beenden: oben in der Menüleiste auf ${RED}● REC${RESET} klicken -> \"Aufnahme beenden\" (oder Strg+C)."
echo "Dieses Fenster kannst du minimieren."
echo "Datei: $OUT"
echo
START_TS="$(date +%s)"
"$BIN" "$WORK/mac.aac" "$WORK/mikro.aac" 2>"$LOG" &
REC_PID=$!

sleep 2
if ! kill -0 "$REC_PID" 2>/dev/null; then
  wait "$REC_PID"
  echo
  cat "$LOG" >&2
  fail_keep "Die Aufnahme konnte nicht starten. Wahrscheinlich fehlt eine Berechtigung (siehe oben)."
fi

# 4) Warten, bis die Aufnahme beendet wird: Menüleiste "Aufnahme beenden" oder Strg+C
#    (Strg+C geht an das Aufnahme-Programm und an dieses Skript; das Skript macht weiter.)
trap ':' INT
while kill -0 "$REC_PID" 2>/dev/null; do
  wait "$REC_PID" 2>/dev/null
done
trap - INT
echo
echo
echo "Speichere die Aufnahme ..."

# 5) Beide Spuren zu einer Datei mischen
HAVE_MAC=0; HAVE_MIC=0; WARN=""; CRASHED=0
# Ohne diese Zeile im Protokoll wurde das Aufnahme-Programm nicht normal beendet
grep -q "Aufnahme sauber beendet" "$LOG" || CRASHED=1
# Spurdatei suchen (.aac, beim Ersatzweg .m4a); nur lesbare Dateien zählen
track_file() {
  local f
  for f in "$WORK/$1.aac" "$WORK/$1.m4a"; do
    if [[ -s "$f" ]] && [[ -n "$(ffprobe -v error -show_entries stream=codec_type -of csv=p=0 "$f" 2>/dev/null)" ]]; then
      echo "$f"; return
    fi
  done
}
MAC_FILE="$(track_file mac)"; MIC_FILE="$(track_file mikro)"
[[ -n "$MAC_FILE" ]] && HAVE_MAC=1
[[ -n "$MIC_FILE" ]] && HAVE_MIC=1

# Ist eine Spur komplett stumm? (z. B. fehlende Berechtigung für die Systemaudio-Aufnahme)
max_volume() { ffmpeg -hide_banner -i "$1" -af volumedetect -f null - 2>&1 | sed -n 's/.*max_volume: \(-*[0-9.]*\) dB.*/\1/p' | head -1; }
SILENT=""
for T in mac mikro; do
  F="$MAC_FILE"; [[ "$T" == mikro ]] && F="$MIC_FILE"
  [[ -n "$F" ]] || continue
  MV="$(max_volume "$F")"
  if [[ -n "$MV" ]] && awk -v v="$MV" 'BEGIN{exit !(v <= -80)}'; then
    [[ "$T" == mac ]] && SILENT="${SILENT}Der Mac-Ton war komplett stumm (lief nichts, oder fehlt die Berechtigung \"Systemaudio-Aufnahme\" für das Terminal?). " || SILENT="${SILENT}Das Mikrofon war komplett stumm. "
  fi
done

if [[ $HAVE_MAC -eq 1 && $HAVE_MIC -eq 1 ]]; then
  ffmpeg -y -loglevel error -i "$MAC_FILE" -i "$MIC_FILE" \
    -filter_complex "[0:a]aformat=channel_layouts=mono[a0];[1:a]aformat=channel_layouts=mono[a1];[a0][a1]amix=inputs=2:duration=longest:normalize=0[a]" \
    -map "[a]" -c:a aac -b:a 96k "$OUT" || fail_keep "Die Spuren konnten nicht gemischt werden."
elif [[ $HAVE_MAC -eq 1 || $HAVE_MIC -eq 1 ]]; then
  ONE="$MAC_FILE"; [[ $HAVE_MAC -eq 0 ]] && ONE="$MIC_FILE"
  WARN="ACHTUNG: Nur eine Quelle hat Ton geliefert ("$( [[ $HAVE_MAC -eq 1 ]] && echo "Mac-Ton, kein Mikrofon" || echo "Mikrofon, kein Mac-Ton" )"). Details stehen im Terminal-Fenster."
  echo "${RED}Achtung: Nur eine Quelle hat Ton geliefert ($( [[ $HAVE_MAC -eq 1 ]] && echo "Mac-Ton, kein Mikrofon" || echo "Mikrofon, kein Mac-Ton" )).${RESET}"
  echo "${RED}Protokoll der Aufnahme:${RESET}"
  grep -E "Berechtigung|Mikrofon:|Standard-Mikrofon|gestoppt" "$LOG" | head -5
  ffmpeg -y -loglevel error -i "$ONE" -ac 1 -c:a aac -b:a 96k "$OUT" || fail_keep "Die Aufnahme konnte nicht gespeichert werden."
else
  fail_keep "Es wurde kein Ton aufgenommen. Prüfe die Berechtigungen für das Terminal (Bildschirm- und Systemaudioaufnahme, Mikrofon)."
fi

# Kontrolle: Wie lang ist die Datei wirklich, verglichen mit der Dauer der Aufnahme?
fmt_dauer() { local s="$1"; if (( s >= 3600 )); then printf '%d Std %02d Min' $((s / 3600)) $((s % 3600 / 60)); elif (( s >= 60 )); then printf '%d Min %02d s' $((s / 60)) $((s % 60)); else printf '%d s' "$s"; fi; }
ELAPSED=$(( $(date +%s) - START_TS ))
FILE_SECS="$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$OUT" 2>/dev/null | cut -d. -f1)"
FILE_SECS="${FILE_SECS:-0}"
LENGTH_INFO="Länge der Datei: $(fmt_dauer "$FILE_SECS")  (Aufnahme lief $(fmt_dauer "$ELAPSED"))"
echo "$LENGTH_INFO"
MISSING=$(( ELAPSED - FILE_SECS ))
if (( MISSING > 30 && MISSING * 20 > ELAPSED )); then
  LOSS="ACHTUNG: In der Datei fehlen ca. $(fmt_dauer "$MISSING") (z. B. weil der Mac geschlafen hat oder die Aufnahme ausgefallen ist)."
  echo "${RED}$LOSS${RESET}"
  WARN="${WARN:+$WARN }$LOSS"
fi
if [[ -n "$SILENT" ]]; then
  echo "${RED}ACHTUNG: $SILENT${RESET}"
  WARN="${WARN:+$WARN }ACHTUNG: $SILENT"
fi
echo "${GREEN}Gespeichert: $OUT${RESET}"
if (( CRASHED )); then
  CRASH="ACHTUNG: Das Aufnahme-Programm ist abgestürzt. Die Datei enthält nur den Ton bis zum Absturz. Rohdaten: $WORK"
  echo "${RED}$CRASH${RESET}"
  WARN="${WARN:+$WARN }$CRASH"
else
  cp "$LOG" "$LOG_KEEP" 2>/dev/null
  rm -rf "$WORK"
fi

# 6) Fertig-Dialog, optional gleich transkribieren
# Die Texte gehen als Argumente an AppleScript: Anführungszeichen in einer Warnung
# oder im Pfad dürfen das Skript nicht zerlegen. "activate" holt den Dialog nach vorne.
read -r -d '' DONE_DIALOG <<'APPLESCRIPT'
on run argv
  set msg to "Aufnahme gespeichert:" & return & return & item 1 of argv & return & item 2 of argv & return & return & item 3 of argv
  set btns to {"Löschen", "Behalten"}
  set defaultBtn to "Behalten"
  if item 4 of argv is "1" then
    set btns to {"Löschen", "Behalten", "Transkribieren"}
    set defaultBtn to "Transkribieren"
  end if
  activate
  display dialog msg buttons btns default button defaultBtn with title "Aufnehmen"
end run
APPLESCRIPT
CAN_TRANSCRIBE=0; [[ -x "$HERE/__Transkribieren.command" ]] && CAN_TRANSCRIBE=1
ANSWER="$(osascript -e "$DONE_DIALOG" "$(basename "$OUT")" "$LENGTH_INFO" "$WARN" "$CAN_TRANSCRIBE")" || echo "${RED}Der Fertig-Dialog konnte nicht angezeigt werden. Die Aufnahme ist gespeichert.${RESET}"
if [[ "$ANSWER" == *"Löschen"* ]]; then
  # In den Papierkorb statt endgültig löschen, falls man sich verklickt hat
  to_trash() {
    /usr/bin/trash "$1" 2>/dev/null || mv -n "$1" "$HOME/.Trash/" 2>/dev/null
    [[ ! -e "$1" ]]
  }
  FAILED=0
  to_trash "$OUT" || FAILED=1
  if [[ -d "$WORK" ]]; then to_trash "$WORK" || FAILED=1; fi   # Rohdaten (nur nach einem Absturz noch da)
  if (( FAILED )); then
    echo "${RED}Die Aufnahme konnte nicht in den Papierkorb gelegt werden: $OUT${RESET}"
    exit 1
  fi
  echo "Die Aufnahme liegt jetzt im Papierkorb."
  close_window
  exit 0
fi
if [[ "$ANSWER" == *"Transkribieren"* ]]; then
  "$HERE/__Transkribieren.command" "$OUT"
  exit $?
fi
[[ -z "$WARN" && -n "$ANSWER" ]] && close_window   # bei einer Warnung bleibt das Fenster offen
exit 0
