#!/usr/bin/env bash
# __Aufnehmen.command – Meeting aufnehmen: Mikrofon + Ton des Macs (Zoom, Teams, Slack ...).
# Starten (Doppelklick, Spotlight ...): Die Aufnahme beginnt sofort. Beenden über das
# rote REC-Symbol in der Menüleiste. Ergebnis: eine .m4a in ~/Aufnahmen,
# die du direkt mit __Transkribieren.command transkribieren kannst.
#
# Kein BlackHole nötig: Der Ton des Macs wird über ScreenCaptureKit abgegriffen.
# Dafür ist ein kleines Swift-Programm eingebettet, das beim ersten Start
# kompiliert wird (braucht die Xcode Command Line Tools: xcode-select --install).
# Beim ersten Mal fragt macOS nach "Bildschirm- und Systemaudioaufnahme" und
# "Mikrofon" für das Terminal. Beides erlauben.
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

// Nimmt Ton des Macs (System) und Mikrofon getrennt in zwei .m4a-Dateien auf.
// Aufruf: aufnehmen <system.m4a> <mikro.m4a>
// Beenden: SIGINT oder SIGTERM (die Dateien werden sauber abgeschlossen).

func log(_ s: String) { FileHandle.standardError.write((s + "\n").data(using: .utf8)!) }

final class Track {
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

final class Recorder: NSObject, SCStreamOutput, SCStreamDelegate {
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

guard CommandLine.arguments.count >= 3 else { log("Aufruf: aufnehmen <system.m4a> <mikro.m4a>"); exit(2) }
let sysTrack = Track(url: URL(fileURLWithPath: CommandLine.arguments[1]))
let micTrack = Track(url: URL(fileURLWithPath: CommandLine.arguments[2]))
let recorder = Recorder(sys: sysTrack, mic: micTrack)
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
            await recorder.stop()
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
    do { try await recorder.start() }
    catch {
        log("Konnte die Aufnahme nicht starten: \(error.localizedDescription)")
        log("Tipp: Systemeinstellungen > Datenschutz & Sicherheit > Bildschirm- und Systemaudioaufnahme / Mikrofon: Terminal erlauben.")
        exit(1)
    }
}

// Menüleisten-Symbol statt Dialog-Fenster: zeigt die Zeit, Klick -> "Aufnahme beenden"
final class MenuHandler: NSObject {
    @objc func stopTapped() {
        Task {
            await recorder.stop()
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

var lastTotal = 0, stalled = 0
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
        let total = sysTrack.count + micTrack.count
        stalled = (total == lastTotal) ? stalled + 1 : 0
        lastTotal = total
        if stalled >= 4 { recorder.restart("seit \(stalled) s keine Audiodaten") }
        if testRestart && t == 8 { Task { log("TEST: Stream wird abgewürgt"); try? await recorder.stream?.stopCapture() } }
        pausedNow = stalled >= 3 || recorder.isRestarting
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
TMP="$(mktemp -d -t aufnahme)"
trap 'rm -rf "$TMP"' EXIT
STAMP="$(date +%Y-%m-%d_%H-%M)"
OUT="$OUT_DIR/Meeting_$STAMP.m4a"
# Gibt es den Namen schon, hängen wir eine Nummer an
N=2; while [[ -e "$OUT" ]]; do OUT="$OUT_DIR/Meeting_${STAMP}_$N.m4a"; N=$((N + 1)); done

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
LOG="$TMP/aufnahme.log"
LOG_KEEP="$CACHE/letzte-aufnahme.log"
"$BIN" "$TMP/mac.m4a" "$TMP/mikro.m4a" 2>"$LOG" &
REC_PID=$!

sleep 2
if ! kill -0 "$REC_PID" 2>/dev/null; then
  wait "$REC_PID"
  echo
  cat "$LOG" >&2
  fail "Die Aufnahme konnte nicht starten. Wahrscheinlich fehlt eine Berechtigung (siehe oben)."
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
HAVE_MAC=0; HAVE_MIC=0; WARN=""
[[ -s "$TMP/mac.m4a" ]] && HAVE_MAC=1
[[ -s "$TMP/mikro.m4a" ]] && HAVE_MIC=1

if [[ $HAVE_MAC -eq 1 && $HAVE_MIC -eq 1 ]]; then
  ffmpeg -y -loglevel error -i "$TMP/mac.m4a" -i "$TMP/mikro.m4a" \
    -filter_complex "[0:a]aformat=channel_layouts=mono[a0];[1:a]aformat=channel_layouts=mono[a1];[a0][a1]amix=inputs=2:duration=longest:normalize=0[a]" \
    -map "[a]" -c:a aac -b:a 96k "$OUT" || fail "Die Spuren konnten nicht gemischt werden."
elif [[ $HAVE_MAC -eq 1 || $HAVE_MIC -eq 1 ]]; then
  ONE="$TMP/mac.m4a"; [[ $HAVE_MAC -eq 0 ]] && ONE="$TMP/mikro.m4a"
  WARN="ACHTUNG: Nur eine Quelle hat Ton geliefert ("$( [[ $HAVE_MAC -eq 1 ]] && echo "Mac-Ton, kein Mikrofon" || echo "Mikrofon, kein Mac-Ton" )"). Details stehen im Terminal-Fenster."
  echo "${RED}Achtung: Nur eine Quelle hat Ton geliefert ($( [[ $HAVE_MAC -eq 1 ]] && echo "Mac-Ton, kein Mikrofon" || echo "Mikrofon, kein Mac-Ton" )).${RESET}"
  echo "${RED}Protokoll der Aufnahme:${RESET}"
  grep -E "Berechtigung|Mikrofon:|Standard-Mikrofon|gestoppt" "$LOG" | head -5
  ffmpeg -y -loglevel error -i "$ONE" -ac 1 -c:a aac -b:a 96k "$OUT" || fail "Die Aufnahme konnte nicht gespeichert werden."
else
  fail "Es wurde kein Ton aufgenommen. Prüfe die Berechtigungen für das Terminal (Bildschirm- und Systemaudioaufnahme, Mikrofon)."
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
cp "$LOG" "$LOG_KEEP" 2>/dev/null   # zur Fehlersuche: ~/Library/Caches/transkribieren/letzte-aufnahme.log
echo "${GREEN}Gespeichert: $OUT${RESET}"

# 6) Fertig-Dialog, optional gleich transkribieren
BUTTONS='{"OK"}'; DEFAULT_BTN="OK"
if [[ -x "$HERE/__Transkribieren.command" ]]; then
  BUTTONS='{"OK", "Transkribieren"}'; DEFAULT_BTN="Transkribieren"
fi
ANSWER="$(osascript -e "display dialog \"Aufnahme gespeichert:\" & return & return & \"$(basename "$OUT")\" & return & \"$LENGTH_INFO\" & return & return & \"$WARN\" buttons $BUTTONS default button \"$DEFAULT_BTN\" with title \"Aufnehmen\"" 2>/dev/null)"
if [[ "$ANSWER" == *"Transkribieren"* ]]; then
  "$HERE/__Transkribieren.command" "$OUT"
  exit $?
fi
[[ -z "$WARN" ]] && close_window   # bei einer Warnung bleibt das Fenster offen
exit 0
