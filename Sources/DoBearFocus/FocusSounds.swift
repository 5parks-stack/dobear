import AVFoundation
import DoBearCore

@MainActor public final class FocusSounds {
    lazy var engine: AVAudioEngine = {
        let engine = AVAudioEngine()
        for player in [bed, bell] {
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
        }
        engine.mainMixerNode.outputVolume = min(1, max(0, volume))
        audioInitialized = true
        return engine
    }()
    private var audioInitialized = false
    private(set) lazy var bed = AVAudioPlayerNode()
    /// What should be heard now.
    private var wanted = FocusSound.off
    private var lastTry = Date.distantPast
    private lazy var bell = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)!
    private var fade: Timer?
    private var cache: [FocusSound: AVAudioPCMBuffer] = [:]
    public var volume: Float = 0.35 {
        didSet { if audioInitialized { engine.mainMixerNode.outputVolume = min(1, max(0, volume)) } }
    }
    public init() {}
    public func play(_ sound: FocusSound) {
        guard sound != .off else { stop(); return }
        wanted = sound
        guard prepare(), let buffer = cache[sound] ?? synthesize(sound) else { return }
        cache[sound] = buffer
        fade?.invalidate()
        bed.stop()
        bed.volume = 0
        bed.scheduleBuffer(buffer, at: nil, options: .loops, completionHandler: nil)
        bed.play()
        ramp(to: 1)
    }
    private func prepare() -> Bool {
        if engine.isRunning { return true }
        do { try engine.start(); return true } catch { return false }
    }
    /// macOS stops the sound when headphones are plugged in, unplugged or change over. Called while a session runs, so it
    /// comes back on the new output.
    func keepPlaying(now: Date = Date()) {
        guard wanted != .off, !(audioInitialized && engine.isRunning && bed.isPlaying), now.timeIntervalSince(lastTry) >= 2 else { return }
        lastTry = now
        play(wanted)
    }
    public func stop() { wanted = .off; if audioInitialized && bed.isPlaying { ramp(to: 0) } }
    private func ramp(to target: Float) {
        fade?.invalidate()
        let initial = bed.volume
        let start = ProcessInfo.processInfo.systemUptime
        fade = Timer.scheduledTimer(withTimeInterval: 0.025, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                let t = Float(min(1, (ProcessInfo.processInfo.systemUptime-start)/0.45))
                self.bed.volume = initial + (target-initial)*t
                if t >= 1 {
                    timer.invalidate()
                    if target == 0 { self.bed.stop(); if !self.bell.isPlaying { self.engine.pause() } }
                }
            }
        }
    }
    public func chime() {
        guard prepare(), let buffer = makeBuffer(seconds: 1.6) else { return }
        let samples = buffer.floatChannelData![0]
        for i in 0..<Int(buffer.frameLength) {
            let t = Double(i)/24000
            samples[i] = Float(0.25 * min(1,t*60) * exp(-4*t) * (sin(t*2*Double.pi*660) + 0.5*sin(t*2*Double.pi*990)))
        }
        bell.stop()
        bell.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                self?.bell.stop()
                if self?.bed.isPlaying == false { self?.engine.pause() }
            }
        }
        bell.play()
    }
    private func makeBuffer(seconds: Double) -> AVAudioPCMBuffer? {
        let length = AVAudioFrameCount(seconds*24000)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: length)
        buffer?.frameLength = length
        return buffer
    }
    private func synthesize(_ sound: FocusSound) -> AVAudioPCMBuffer? {
        guard let buffer = makeBuffer(seconds: 12) else { return nil }
        let samples = buffer.floatChannelData![0]
        var seed: UInt32 = 74123
        var brown = 0.0, pinkFast = 0.0, pinkSlow = 0.0, clink = 0.0, lowPass = 0.0
        let chords = [[130.81,164.81,196,246.94],[110,130.81,164.81,196],[87.31,110,130.81,164.81],[98,123.47,146.83,174.61]]
        for i in 0..<Int(buffer.frameLength) {
            seed = seed &* 1664525 &+ 1013904223
            let noise = Double(seed)/Double(UInt32.max)*2-1
            let t = Double(i)/24000
            let sample: Double
            switch sound {
            case .brownNoise:
                brown = brown*0.994 + noise*0.055
                sample = brown
            case .cafe:
                pinkSlow = 0.998*pinkSlow + noise*0.025
                pinkFast = 0.93*pinkFast + noise*0.08
                if seed < 160000 { clink = 0.1 }
                clink *= 0.9994
                sample = (pinkSlow + pinkFast + noise*0.035)*0.65 + clink*sin(t*2*Double.pi*1700)
            case .lofi:
                let beat = t.truncatingRemainder(dividingBy: 0.75)
                let chordTime = t.truncatingRemainder(dividingBy: 3)
                var chord = 0.0
                for frequency in chords[Int(t/3)%4] {
                    let phase = chordTime*frequency*2*Double.pi
                    chord += 0.06*sin(phase) + 0.025*asin(sin(phase))
                }
                lowPass += 0.09*(chord-lowPass)
                let kick = 0.17*exp(-beat*20)*sin(beat*2*Double.pi*63)
                let hat = noise*0.09*exp(-beat.truncatingRemainder(dividingBy: 0.375)*85)
                sample = lowPass*min(1,chordTime*8)*exp(-chordTime*0.4) + kick + hat
            case .off: sample = 0
            }
            samples[i] = Float(sample*min(1,t*25,(12-t)*25))
        }
        return buffer
    }
}
