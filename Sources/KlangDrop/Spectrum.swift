import Accelerate
import AVFoundation
import SwiftUI

/// The music's spectrum (bars jumping to the beat). The sound plays on the speaker, not on this
/// Mac, so it's worked out ahead from the file and drawn in step with the speaker's position:
/// real peaks of the song, not a random animation.
enum Spectrum {
    static let fps = 30.0
    static let bands = 36
    /// Bands are log-spaced between these (above ~12 kHz there's little in AAC files).
    static let lowHz = 40.0, highHz = 12_500.0

    /// Levels 0…255, `bands` per frame, `fps` frames a second.
    static func analyze(_ url: URL) throws -> [UInt8] {
        let file = try AVAudioFile(forReading: url)
        let fmt = file.processingFormat
        let sr = fmt.sampleRate
        let channels = Int(fmt.channelCount)
        let log2n: vDSP_Length = 12   // 4096: ~11 Hz per bin, enough for the narrow bass bands
        let n = 1 << Int(log2n), half = n / 2
        let hop = max(1, Int(sr / fps))
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)),
              let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 65_536) else { throw DropError.unplayable("spectrum") }
        defer { vDSP_destroy_fftsetup(setup) }

        var window = [Float](repeating: 0, count: n)
        vDSP_hann_window(&window, vDSP_Length(n), Int32(vDSP_HANN_NORM))
        // Log-spaced bands.
        let top = min(highHz, sr / 2 * 0.95)
        var edges: [Int] = (0...bands).map { i in
            let f = lowHz * pow(top / lowHz, Double(i) / Double(bands))
            return min(half - 1, max(1, Int(f / sr * Double(n))))
        }
        // Every band gets its own bins (the lowest ones are narrower than a bin).
        for i in 1...bands where edges[i] <= edges[i - 1] { edges[i] = edges[i - 1] + 1 }

        var pending: [Float] = []
        pending.reserveCapacity(n + 70_000)
        var real = [Float](repeating: 0, count: half), imag = [Float](repeating: 0, count: half)
        var frame = [Float](repeating: 0, count: n), power = [Float](repeating: 0, count: half)
        var db: [Float] = []

        func analyzeFrame() {
            vDSP_vmul(pending, 1, window, 1, &frame, 1, vDSP_Length(n))
            real.withUnsafeMutableBufferPointer { r in
                imag.withUnsafeMutableBufferPointer { im in
                    var split = DSPSplitComplex(realp: r.baseAddress!, imagp: im.baseAddress!)
                    frame.withUnsafeBufferPointer { f in
                        f.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                            vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half))
                        }
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    vDSP_zvmags(&split, 1, &power, 1, vDSP_Length(half))
                }
            }
            for b in 0..<bands {
                let lo = edges[b], hi = max(edges[b + 1], lo + 1)
                var sum: Float = 0
                power.withUnsafeBufferPointer { p in vDSP_sve(p.baseAddress! + lo, 1, &sum, vDSP_Length(hi - lo)) }
                db.append(10 * log10(sum / Float(hi - lo) + 1e-12))
            }
        }

        // Samples still to drop before the next frame: at 176.4/192 kHz a step (1/30 s) is longer
        // than the window, so it runs past what's in hand.
        var skip = 0
        while file.framePosition < file.length {
            try file.read(into: buf)
            let count = Int(buf.frameLength)
            guard count > 0, let data = buf.floatChannelData else { break }
            // Mono: the channels averaged.
            var mono = [Float](repeating: 0, count: count)
            for c in 0..<channels { vDSP_vadd(mono, 1, data[c], 1, &mono, 1, vDSP_Length(count)) }
            var scale = 1 / Float(channels)
            vDSP_vsmul(mono, 1, &scale, &mono, 1, vDSP_Length(count))
            pending += mono
            let dropped = min(skip, pending.count)
            pending.removeFirst(dropped)
            skip -= dropped
            while skip == 0, pending.count >= n {
                analyzeFrame()
                let drop = min(hop, pending.count)
                pending.removeFirst(drop)
                skip = hop - drop
            }
        }
        return normalize(db)
    }

    /// To 0…255 on one scale for the whole track (so the spectrum keeps its shape), with treble
    /// lifted 4.5 dB per octave: music has less energy up there and would hardly move otherwise.
    static func normalize(_ db: [Float]) -> [UInt8] {
        let frames = db.count / bands
        guard frames > 0 else { return [] }
        let lift: [Float] = (0..<bands).map { b in
            let centre = Float(lowHz * pow(highHz / lowHz, (Double(b) + 0.5) / Double(bands)))   // Hz, as the bands
            return 4.5 * log2(centre / 1000)
        }
        var tilted = db
        for f in 0..<frames { for b in 0..<bands { tilted[f * bands + b] += lift[b] } }
        let sorted = tilted.sorted()
        let top = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.995))]
        let floor = top - 45
        return tilted.map { UInt8(max(0, min(1, ($0 - floor) / (top - floor))) * 255) }
    }
}

/// The spectrum of the track playing: from the disk cache, or worked out from its file.
@MainActor
final class SpectrumStore: ObservableObject {
    static let shared = SpectrumStore()
    @Published private(set) var itemId: UUID?
    @Published private(set) var levels: [UInt8] = []
    private var working = Set<String>()

    /// `file`: something Core Audio reads with the same music (the source, or what was made of it).
    func load(_ id: UUID, source: URL, key itemKey: String, file: URL?) async {
        if itemId != id { itemId = id; levels = [] }
        guard levels.isEmpty else { return }
        let a = try? FileManager.default.attributesOfItem(atPath: source.path)
        let key = Media.hash("\(itemKey)|\((a?[.size] as? NSNumber)?.int64Value ?? 0)|spectrum\(Spectrum.bands)")
        let cached = Media.cacheDir.appendingPathComponent("spectrum-" + key + ".bin")
        if let data = try? Data(contentsOf: cached), !data.isEmpty { levels = [UInt8](data); return }
        guard let file, working.insert(key).inserted else { return }
        defer { working.remove(key) }
        let r = await Task.detached(priority: .utility) { try? Spectrum.analyze(file) }.value
        guard let r, !r.isEmpty else { return }
        try? Data(r).write(to: cached, options: .atomic)
        if itemId == id { levels = r }
    }
}
