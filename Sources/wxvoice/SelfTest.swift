import AVFoundation
import Foundation

/// Builds a synthetic recording with known contents, splits it, and checks the result.
/// Needs no WeChat and no permission, so anyone can run it to see the splitter work.
func runSelfTest() -> Never {
    let sampleRate = 48000.0
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("wxvoice-selftest-\(ProcessInfo.processInfo.processIdentifier)")
    let sessionURL = directory.appendingPathComponent("session.wav")
    var failures = 0

    func check(_ condition: Bool, _ what: String) {
        print((condition ? "ok    " : "FAIL  ") + what)
        if !condition { failures += 1 }
    }

    // The synthetic session, in order:
    //   1.0 s silence
    //   0.2 s blip                      -> must be ignored (shorter than 0.5 s)
    //   2.0 s silence
    //   3.0 s tone at half scale        -> clip 1
    //   2.0 s silence
    //   5.0 s tone peaking at 1.02      -> clip 2, above full scale
    //   1.5 s silence
    //   1.2 s tone, 0.3 s exact silence, 1.0 s tone -> clip 3 (pause shorter than the gap)
    //   2.0 s silence
    var samples: [Float] = []
    func silence(_ seconds: Double) {
        samples.append(contentsOf: [Float](repeating: 0, count: Int(seconds * sampleRate)))
    }
    func tone(_ seconds: Double, amplitude: Float, frequency: Double = 440) {
        let count = Int(seconds * sampleRate)
        for i in 0..<count {
            // Start at a quarter cycle so the first and last samples are not zero.
            let phase = 2 * Double.pi * frequency * Double(i) / sampleRate + Double.pi / 2
            samples.append(amplitude * Float(sin(phase)))
        }
    }
    silence(1.0); tone(0.2, amplitude: 0.3)
    silence(2.0); tone(3.0, amplitude: 0.5)
    silence(2.0); tone(5.0, amplitude: 1.02)
    silence(1.5); tone(1.2, amplitude: 0.4); silence(0.3); tone(1.0, amplitude: 0.4)
    silence(2.0)

    do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try writeMono(samples, sampleRate: sampleRate, to: sessionURL, settings: wavSettings(sampleRate: sampleRate))
        let results = try splitSession(sessionURL, into: directory, options: SplitOptions(), announceFolder: false)
        print("")

        check(results.count == 3, "found 3 clips (got \(results.count)); the 0.2 s blip is ignored")
        let expected: [Double] = [3.0, 5.0, 2.5]
        for (clip, want) in zip(results, expected) {
            // Each clip carries 0.05 s of padding on both sides.
            check(abs(clip.seconds - (want + 0.1)) < 0.02,
                  String(format: "clip %d is %.2f s (expected %.2f)", clip.number, clip.seconds, want + 0.1))
        }
        if results.count == 3 {
            check(results[0].m4aGainDB == 0, "clip 1 m4a is not changed in level")
            check(results[1].peak > 1.0, String(format: "clip 2 wav keeps its peak above full scale (%.3f)", results[1].peak))
            check(results[1].m4aGainDB < 0, String(format: "clip 2 m4a is lowered (%.2f dB) so it cannot clip", results[1].m4aGainDB))

            for clip in results {
                guard let name = clip.m4aName else { check(false, "clip \(clip.number) has an m4a"); continue }
                let m4a = try AVAudioFile(forReading: directory.appendingPathComponent(name))
                let decoded = try readMono(m4a, from: 0, to: m4a.length)
                let peak = decoded.map { abs($0) }.max() ?? 0
                check(!decoded.isEmpty && peak > 0.05 && peak <= 1.0,
                      String(format: "clip %d m4a decodes with peak %.3f", clip.number, peak))
            }
            let wav = try AVAudioFile(forReading: directory.appendingPathComponent(results[1].wavName))
            check(wav.fileFormat.commonFormat == .pcmFormatFloat32 && wav.fileFormat.channelCount == 1,
                  "wav files are 32-bit float, mono")
        }
        let index = try String(contentsOf: directory.appendingPathComponent("index.csv"), encoding: .utf8)
        check(index.split(separator: "\n").count == results.count + 1, "index.csv has one row per clip")
    } catch {
        check(false, "self-test ran without an error (\(error))")
    }

    try? FileManager.default.removeItem(at: directory)
    print(failures == 0 ? "\nSelf-test passed." : "\nSelf-test FAILED: \(failures) check\(failures == 1 ? "" : "s").")
    exit(failures == 0 ? 0 : 1)
}
