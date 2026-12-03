import AVFoundation
import Foundation

/// Samples below this (about -85 dBFS) count as silence. An app that is not
/// playing anything is captured as exact zeros, so the gap between two voice
/// messages is digital silence, while the quiet parts inside a message are not.
let silenceThreshold: Float = 5.6e-5

struct SplitOptions {
    /// Silence of at least this long ends a clip.
    var gapSeconds: Double = 1.0
    /// Sounds shorter than this are dropped (UI blips).
    var minClipSeconds: Double = 0.5
    /// Silence kept before and after each clip.
    var padSeconds: Double = 0.05
    var writeM4A: Bool = true
}

struct ClipSpan {
    let start: AVAudioFramePosition
    let end: AVAudioFramePosition  // exclusive
}

struct ClipResult {
    let number: Int
    let wavName: String
    let m4aName: String?
    let seconds: Double
    let peak: Float
    let rms: Float
    let sessionStartSeconds: Double
    let m4aGainDB: Double
}

struct SplitError: Error, CustomStringConvertible {
    let description: String
}

func decibels(_ value: Float) -> Double {
    20 * log10(Double(max(value, 1e-9)))
}

/// Decides where clips start and end. Fed one frame at a time, it is used both
/// while recording (to print "clip N done") and when splitting the finished file,
/// so the two always agree.
struct ClipDetector {
    enum Event {
        case clip(ClipSpan)
        /// A sound shorter than the minimum clip length.
        case ignored(ClipSpan)
    }

    let gapFrames: AVAudioFramePosition
    let minFrames: AVAudioFramePosition
    private var start: AVAudioFramePosition = -1
    private var lastLoud: AVAudioFramePosition = -1

    init(options: SplitOptions, sampleRate: Double) {
        gapFrames = AVAudioFramePosition(options.gapSeconds * sampleRate)
        minFrames = AVAudioFramePosition(options.minClipSeconds * sampleRate)
    }

    mutating func feed(loud: Bool, at frame: AVAudioFramePosition) -> Event? {
        if loud {
            if start < 0 { start = frame }
            lastLoud = frame
            return nil
        }
        if start >= 0 && frame - lastLoud > gapFrames { return close() }
        return nil
    }

    /// Call at the end of the audio to close a clip that is still open.
    mutating func finish() -> Event? {
        start >= 0 ? close() : nil
    }

    private mutating func close() -> Event {
        let span = ClipSpan(start: start, end: lastLoud + 1)
        start = -1
        return span.end - span.start >= minFrames ? .clip(span) : .ignored(span)
    }
}

/// Finds every stretch of sound in the file that is separated from the next
/// one by at least `gapSeconds` of silence.
func findClips(in file: AVAudioFile, options: SplitOptions) throws -> [ClipSpan] {
    let format = file.processingFormat
    let channels = Int(format.channelCount)
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65536) else {
        throw SplitError(description: "could not allocate a read buffer")
    }

    var detector = ClipDetector(options: options, sampleRate: format.sampleRate)
    var spans: [ClipSpan] = []
    var position: AVAudioFramePosition = 0

    file.framePosition = 0
    while file.framePosition < file.length {
        try file.read(into: buffer)
        let count = Int(buffer.frameLength)
        if count == 0 { break }
        guard let data = buffer.floatChannelData else {
            throw SplitError(description: "the recording is not readable as float audio")
        }
        for frame in 0..<count {
            var loud = false
            for channel in 0..<channels where abs(data[channel][frame]) > silenceThreshold {
                loud = true
                break
            }
            if case .clip(let span)? = detector.feed(loud: loud, at: position + AVAudioFramePosition(frame)) {
                spans.append(span)
            }
        }
        position += AVAudioFramePosition(count)
    }
    if case .clip(let span)? = detector.finish() { spans.append(span) }
    return spans
}

/// Reads frames [from, to) and mixes all channels down to one.
func readMono(_ file: AVAudioFile, from: AVAudioFramePosition, to: AVAudioFramePosition) throws -> [Float] {
    let format = file.processingFormat
    let channels = Int(format.channelCount)
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65536) else {
        throw SplitError(description: "could not allocate a read buffer")
    }
    var samples: [Float] = []
    samples.reserveCapacity(Int(to - from))
    var remaining = to - from
    file.framePosition = from
    while remaining > 0 {
        try file.read(into: buffer, frameCount: AVAudioFrameCount(min(remaining, 65536)))
        let count = Int(buffer.frameLength)
        if count == 0 { break }
        guard let data = buffer.floatChannelData else {
            throw SplitError(description: "the recording is not readable as float audio")
        }
        for frame in 0..<count {
            var sum: Float = 0
            for channel in 0..<channels { sum += data[channel][frame] }
            samples.append(sum / Float(channels))
        }
        remaining -= AVAudioFramePosition(count)
    }
    return samples
}

/// Writes mono float samples to `url`. The file type follows the extension.
func writeMono(_ samples: [Float], sampleRate: Double, to url: URL, settings: [String: Any], gain: Float = 1) throws {
    try? FileManager.default.removeItem(at: url)
    guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
          let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32768) else {
        throw SplitError(description: "could not allocate a write buffer")
    }
    let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    var offset = 0
    while offset < samples.count {
        let count = min(32768, samples.count - offset)
        let out = buffer.floatChannelData![0]
        for i in 0..<count { out[i] = samples[offset + i] * gain }
        buffer.frameLength = AVAudioFrameCount(count)
        try file.write(from: buffer)
        offset += count
    }
}

func wavSettings(sampleRate: Double) -> [String: Any] {
    // 32-bit float keeps peaks above full scale exactly as they were played.
    [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: sampleRate,
        AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsBigEndianKey: false,
    ]
}

func m4aSettings(sampleRate: Double) -> [String: Any] {
    [
        AVFormatIDKey: kAudioFormatMPEG4AAC,
        AVSampleRateKey: sampleRate,
        AVNumberOfChannelsKey: 1,
        AVEncoderBitRateKey: 128_000,
    ]
}

/// Encodes an M4A and returns the gain that was applied (1 means untouched).
///
/// AAC cannot hold samples above full scale, and a lossy encode can overshoot the
/// original peak. So the file is decoded again after writing; if the decoded peak
/// is above full scale, the clip is encoded again a little lower. Clips that
/// already fit are not changed in level.
func writeM4AWithoutClipping(_ samples: [Float], peak: Float, sampleRate: Double, to url: URL) throws -> Float {
    let target: Float = 0.97
    var gain: Float = peak > 1.0 ? target / peak : 1
    for _ in 0..<8 {
        try writeMono(samples, sampleRate: sampleRate, to: url, settings: m4aSettings(sampleRate: sampleRate), gain: gain)
        let decodedPeak = try peakOfFile(url)
        if decodedPeak <= 1.0 { return gain }
        gain *= target / decodedPeak
    }
    throw SplitError(description: "the M4A still clips after several attempts")
}

/// Refuses a folder that already holds an export, so two sessions never mix
/// and an earlier recording is never overwritten.
func checkOutputFolderIsFresh(_ outDir: URL, forRecording: Bool) {
    let manager = FileManager.default
    var found: [String] = []
    if let names = try? manager.contentsOfDirectory(atPath: outDir.path) {
        found += names.filter { $0 == "index.csv" || $0.hasSuffix(".m4a") }
        if forRecording && names.contains("session.wav") { found.append("session.wav") }
    }
    if let wavs = try? manager.contentsOfDirectory(atPath: outDir.appendingPathComponent("wav").path),
       wavs.contains(where: { $0.hasSuffix(".wav") }) {
        found.append("wav/")
    }
    if !found.isEmpty {
        fail("\(outDir.path) already holds an export (\(found.sorted().prefix(3).joined(separator: ", "))...). Choose a new, empty folder.")
    }
}

func peakOfFile(_ url: URL) throws -> Float {
    let file = try AVAudioFile(forReading: url)
    var peak: Float = 0
    for sample in try readMono(file, from: 0, to: file.length) { peak = max(peak, abs(sample)) }
    return peak
}

/// Splits a session recording into one WAV (and M4A) per clip and writes index.csv.
@discardableResult
func splitSession(_ sessionURL: URL, into outDir: URL, options: SplitOptions, announceFolder: Bool = true) throws -> [ClipResult] {
    guard FileManager.default.fileExists(atPath: sessionURL.path) else {
        throw SplitError(description: "\(sessionURL.path) does not exist")
    }
    let file: AVAudioFile
    do {
        file = try AVAudioFile(forReading: sessionURL)
    } catch {
        throw SplitError(description: "\(sessionURL.path) is not an audio file this Mac can read")
    }
    let sampleRate = file.processingFormat.sampleRate
    let spans = try findClips(in: file, options: options)
    let sessionSeconds = Double(file.length) / sampleRate

    if spans.isEmpty {
        print(String(format: "Session: %.1f s, 0 clips found.", sessionSeconds))
        print("No clips found. Was a voice message played while recording?")
        return []
    }

    let wavDir = outDir.appendingPathComponent("wav")
    do {
        try FileManager.default.createDirectory(at: wavDir, withIntermediateDirectories: true)
    } catch {
        throw SplitError(description: "could not create \(wavDir.path): \(error.localizedDescription)")
    }

    let pad = AVAudioFramePosition(options.padSeconds * sampleRate)
    let digits = max(2, String(spans.count).count)
    var results: [ClipResult] = []
    var writeM4A = options.writeM4A

    for (offset, span) in spans.enumerated() {
        let number = offset + 1
        let from = max(0, span.start - pad)
        let to = min(file.length, span.end + pad)
        let samples = try readMono(file, from: from, to: to)

        var peak: Float = 0
        var sumSquares: Double = 0
        for sample in samples {
            peak = max(peak, abs(sample))
            sumSquares += Double(sample) * Double(sample)
        }
        let rms = Float((sumSquares / Double(max(samples.count, 1))).squareRoot())
        let soundSeconds = Double(span.end - span.start) / sampleRate
        let base = String(format: "%0\(digits)d_%ds", number, Int(soundSeconds.rounded()))

        try writeMono(samples, sampleRate: sampleRate, to: wavDir.appendingPathComponent(base + ".wav"),
                      settings: wavSettings(sampleRate: sampleRate))

        var m4aName: String?
        var gainDB = 0.0
        if writeM4A {
            let url = outDir.appendingPathComponent(base + ".m4a")
            do {
                let gain = try writeM4AWithoutClipping(samples, peak: peak, sampleRate: sampleRate, to: url)
                if gain < 1 { gainDB = decibels(gain) }
                m4aName = base + ".m4a"
            } catch {
                // The AAC encoder accepts only some sample rates (44.1 and 48 kHz work).
                // The WAV files are complete either way, so keep going with WAV only.
                try? FileManager.default.removeItem(at: url)
                print(String(format: "note: could not write M4A files for this recording (%.0f Hz); writing WAV only.", sampleRate))
                writeM4A = false
            }
        }

        results.append(ClipResult(
            number: number,
            wavName: "wav/" + base + ".wav",
            m4aName: m4aName,
            seconds: Double(samples.count) / sampleRate,
            peak: peak,
            rms: rms,
            sessionStartSeconds: Double(span.start) / sampleRate,
            m4aGainDB: gainDB
        ))
    }

    var csv = "number,wav,m4a,seconds,peak_dbfs,mean_dbfs,start_in_session_seconds,m4a_gain_db\n"
    for clip in results {
        csv += String(format: "%d,%@,%@,%.2f,%.1f,%.1f,%.2f,%.2f\n",
                      clip.number, clip.wavName, clip.m4aName ?? "", clip.seconds,
                      decibels(clip.peak), decibels(clip.rms), clip.sessionStartSeconds, clip.m4aGainDB)
    }
    try csv.write(to: outDir.appendingPathComponent("index.csv"), atomically: true, encoding: .utf8)

    print(String(format: "Session: %.1f s, %d clip%@ found.", sessionSeconds, results.count, results.count == 1 ? "" : "s"))
    for clip in results {
        let note = clip.m4aGainDB < 0 ? String(format: "  (m4a lowered %.1f dB so it does not clip)", -clip.m4aGainDB) : ""
        print(String(format: "  %@  %6.2f s  peak %5.1f dBFS%@",
                     (clip.m4aName ?? clip.wavName) as NSString, clip.seconds, decibels(clip.peak), note))
    }
    if announceFolder {
        print("Files are in \(outDir.path)")
    }
    return results
}
