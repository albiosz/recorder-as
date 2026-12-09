
// Test program around the real classes (appended by tests/recorder_test.sh).
// harness bar <level>
// harness tone|gap|crash <file> <rate> <channels> interleaved|planar
let a = CommandLine.arguments
if a[1] == "bar" { print(bar(Float(a[2])!)); exit(0) }
// harness raw <file> <rate> <channels> interleaved|planar: a microphone with MORE than two
// channels (the built-in MacBook microphone has three), as the device delivers it
if a[1] == "raw" {
    let rate = Double(a[3])!, ch = Int(a[4])!, planar = a[5] == "planar"
    var d = AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | (planar ? kAudioFormatFlagIsNonInterleaved : 0),
        mBytesPerPacket: UInt32(planar ? 4 : 4 * ch), mFramesPerPacket: 1, mBytesPerFrame: UInt32(planar ? 4 : 4 * ch),
        mChannelsPerFrame: UInt32(ch), mBitsPerChannel: 32, mReserved: 0)
    guard AVAudioFormat(streamDescription: &d) == nil else { print("expected: this format has no AVAudioFormat"); exit(1) }
    let mono = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
    let track = PCMTrack(url: URL(fileURLWithPath: a[2]), label: "test")
    let frames = Int(rate / 50)
    var position = 0
    let begin = ProcessInfo.processInfo.systemUptime
    for i in 0..<150 {
        var data = [Float](repeating: 0, count: frames * ch)
        for f in 0..<frames {
            let v = Float(0.5 * sin(2 * Double.pi * 1000 * Double(position + f) / rate))
            for c in 0..<ch { data[planar ? c * frames + f : f * ch + c] = c == 0 ? v : 0.25 * v }
        }
        position += frames
        data.withUnsafeMutableBytes { raw in
            let n = planar ? ch : 1
            let abl = UnsafeMutableRawPointer.allocate(byteCount: MemoryLayout<AudioBufferList>.size + (n - 1) * MemoryLayout<AudioBuffer>.size, alignment: 16)
            defer { abl.deallocate() }
            let p = abl.bindMemory(to: AudioBufferList.self, capacity: 1)
            p.pointee.mNumberBuffers = UInt32(n)
            let list = UnsafeMutableAudioBufferListPointer(p)
            for b in 0..<n {
                list[b] = AudioBuffer(mNumberChannels: planar ? 1 : UInt32(ch), mDataByteSize: UInt32(planar ? frames * 4 : frames * 4 * ch),
                                      mData: raw.baseAddress! + (planar ? b * frames * 4 : 0))
            }
            if let m = monoBuffer(UnsafePointer(p), d, mono) { track.append(m) }
        }
        let wait = begin + Double(i + 1) / 50 - ProcessInfo.processInfo.systemUptime
        if wait > 0 { Thread.sleep(forTimeInterval: wait) }
    }
    let done = DispatchSemaphore(value: 0)
    Task.detached { await track.finish(); done.signal() }
    done.wait()
    exit(0)
}
let rate = Double(a[3])!, channels = AVAudioChannelCount(a[4])!
let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: channels, interleaved: a[5] == "interleaved")!
let track = PCMTrack(url: URL(fileURLWithPath: a[2]), label: "test")
var position = 0
// Delivers a 1000 Hz tone in real time, like a capture device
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
if a[1] == "crash" { Thread.sleep(forTimeInterval: 0.5); abort() }   // without finish()
let done = DispatchSemaphore(value: 0)
Task.detached { await track.finish(); done.signal() }
done.wait()
exit(0)
