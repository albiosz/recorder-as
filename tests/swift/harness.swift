
// Testprogramm um die echten Klassen herum (wird von tests/recorder_test.sh angehängt).
// harness bar <pegel>
// harness tone|gap|crash <datei> <rate> <kanäle> interleaved|planar
let a = CommandLine.arguments
if a[1] == "bar" { print(bar(Float(a[2])!)); exit(0) }
let rate = Double(a[3])!, channels = AVAudioChannelCount(a[4])!
let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: channels, interleaved: a[5] == "interleaved")!
let track = PCMTrack(url: URL(fileURLWithPath: a[2]), label: "test")
var position = 0
// Liefert 1000-Hz-Ton in Echtzeit, so wie ein Aufnahmegerät
func feed(seconds: Double) {
    let frames = Int(rate / 50)
    let begin = ProcessInfo.processInfo.systemUptime
    for i in 0..<Int(seconds * 50) {
        let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        b.frameLength = AVAudioFrameCount(frames)
        for f in 0..<frames {
            let v = Float(0.5 * sin(2 * Double.pi * 1000 * Double(position + f) / rate))
            for c in 0..<Int(channels) {
                if format.isInterleaved { b.floatChannelData![0][f * Int(channels) + c] = v } else { b.floatChannelData![c][f] = v }
            }
        }
        position += frames
        track.append(copyBuffer(b)!)
        let wait = begin + Double(i + 1) / 50 - ProcessInfo.processInfo.systemUptime
        if wait > 0 { Thread.sleep(forTimeInterval: wait) }
    }
}
switch a[1] {
case "gap": feed(seconds: 1.5); Thread.sleep(forTimeInterval: 1.0); feed(seconds: 1.5)
default: feed(seconds: 3)
}
if a[1] == "crash" { Thread.sleep(forTimeInterval: 0.5); abort() }   // ohne finish()
let done = DispatchSemaphore(value: 0)
Task.detached { await track.finish(); done.signal() }
done.wait()
exit(0)
