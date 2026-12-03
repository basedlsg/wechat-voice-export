import AVFoundation
import Foundation
@preconcurrency import ScreenCaptureKit

/// Receives one app's audio from ScreenCaptureKit and writes it to a float WAV.
/// It also watches the audio as it arrives and prints a line each time a clip ends,
/// so a person (or an agent) knows when to play the next message.
final class SessionRecorder: NSObject, SCStreamOutput, SCStreamDelegate {
    /// Called (on any queue) when the capture or the file fails. The session so far is still saved.
    var onFailure: ((String) -> Void)?

    private let url: URL
    private let options: SplitOptions
    private var file: AVAudioFile?
    private var failed = false
    private var firstTimestamp: Double = -1
    private var framesWritten: Int64 = 0
    private var sampleRate: Double = 48000

    // live clip detection (same detector the splitter uses)
    private var detector: ClipDetector?
    private(set) var liveClipCount = 0

    init(url: URL, options: SplitOptions) {
        self.url = url
        self.options = options
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onFailure?("the capture stopped early: \(error.localizedDescription)")
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, !failed, sampleBuffer.isValid, sampleBuffer.numSamples > 0 else { return }
        do {
            try sampleBuffer.withAudioBufferList { bufferList, _ in
                guard let description = sampleBuffer.formatDescription?.audioStreamBasicDescription,
                      let format = AVAudioFormat(standardFormatWithSampleRate: description.mSampleRate,
                                                 channels: description.mChannelsPerFrame),
                      let pcm = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: bufferList.unsafePointer) else {
                    return
                }
                let timestamp = sampleBuffer.presentationTimeStamp.seconds

                if file == nil {
                    sampleRate = description.mSampleRate
                    let settings: [String: Any] = [
                        AVFormatIDKey: kAudioFormatLinearPCM,
                        AVSampleRateKey: sampleRate,
                        AVNumberOfChannelsKey: Int(description.mChannelsPerFrame),
                        AVLinearPCMBitDepthKey: 32,
                        AVLinearPCMIsFloatKey: true,
                        AVLinearPCMIsBigEndianKey: false,
                    ]
                    file = try AVAudioFile(forWriting: url, settings: settings,
                                           commonFormat: .pcmFormatFloat32, interleaved: false)
                    firstTimestamp = timestamp
                    detector = ClipDetector(options: options, sampleRate: sampleRate)
                }
                guard let file else { return }

                // Keep the file aligned to the stream clock: fill any gap with silence,
                // and let the detector see that silence too.
                let expected = Int64(((timestamp - firstTimestamp) * sampleRate).rounded())
                var missing = expected - framesWritten
                if missing > 2048 {
                    while missing > 0 {
                        let count = AVAudioFrameCount(min(missing, 48000))
                        guard let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else { break }
                        silence.frameLength = count
                        try file.write(from: silence)
                        for frame in 0..<Int64(count) {
                            report(detector?.feed(loud: false, at: framesWritten + frame))
                        }
                        framesWritten += Int64(count)
                        missing -= Int64(count)
                    }
                }

                watch(pcm, startingAt: framesWritten)
                try file.write(from: pcm)
                framesWritten += Int64(pcm.frameLength)
            }
        } catch {
            failed = true
            onFailure?("could not write the recording: \(error.localizedDescription)")
        }
    }

    private func watch(_ pcm: AVAudioPCMBuffer, startingAt base: Int64) {
        guard let data = pcm.floatChannelData else { return }
        let channels = Int(pcm.format.channelCount)
        for frame in 0..<Int(pcm.frameLength) {
            var loud = false
            for channel in 0..<channels where abs(data[channel][frame]) > silenceThreshold {
                loud = true
                break
            }
            report(detector?.feed(loud: loud, at: base + Int64(frame)))
        }
    }

    private func report(_ event: ClipDetector.Event?) {
        switch event {
        case .clip(let span)?:
            liveClipCount += 1
            print(String(format: "clip %d done: %.1f s", liveClipCount, Double(span.end - span.start) / sampleRate))
        case .ignored(let span)?:
            print(String(format: "ignored a %.2f s sound", Double(span.end - span.start) / sampleRate))
        case nil:
            break
        }
    }

    /// Closes the file so its header is final. Call on the audio queue.
    func close() {
        report(detector?.finish())
        file = nil
    }
}

private final class RecordState: @unchecked Sendable {
    var stream: SCStream?
    var stopping = false
}

func screenRecordingHint() -> String {
    """
    wxvoice needs the "Screen & System Audio Recording" permission to hear one app's audio.
    Open System Settings > Privacy & Security > Screen & System Audio Recording,
    turn it on for the app you run wxvoice from (Terminal, iTerm, your editor's terminal, ...),
    then quit and reopen that app.
    """
}

func runRecord(outDir: URL, appID: String, options: SplitOptions) -> Never {
    do {
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
    } catch {
        fail("could not create \(outDir.path): \(error.localizedDescription)", code: 1)
    }
    let sessionURL = outDir.appendingPathComponent("session.wav")
    let recorder = SessionRecorder(url: sessionURL, options: options)
    let queue = DispatchQueue(label: "wxvoice.audio")
    let state = RecordState()

    /// Stops the capture, finalizes the recording and cuts it. Runs once, on the main queue.
    /// `problem` is set when the capture ended on its own; what was recorded is still saved.
    func stop(problem: String? = nil) {
        if state.stopping { return }
        state.stopping = true
        if let problem {
            FileHandle.standardError.write("error: \(problem)\nSaving what was recorded so far.\n".data(using: .utf8)!)
        }
        Task {
            try? await state.stream?.stopCapture()
            queue.sync { recorder.close() }
            print("")
            guard FileManager.default.fileExists(atPath: sessionURL.path) else {
                fail("nothing was recorded.", code: 1)
            }
            print("Cutting the recording into clips...")
            do {
                let results = try splitSession(sessionURL, into: outDir, options: options)
                if results.isEmpty {
                    // Only silence was recorded: leave the folder empty so it can be used again.
                    try? FileManager.default.removeItem(at: sessionURL)
                } else {
                    print("The full recording is kept as \(sessionURL.path); delete it if you do not need it.")
                }
                exit(results.isEmpty || problem != nil ? 1 : 0)
            } catch {
                fail("\(error)", code: 1)
            }
        }
    }

    recorder.onFailure = { message in
        DispatchQueue.main.async { stop(problem: message) }
    }

    // Ctrl-C, kill, and a closed terminal window all end the session the same way.
    var sources: [DispatchSourceSignal] = []
    for number in [SIGINT, SIGTERM, SIGHUP] {
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
        source.setEventHandler { stop() }
        source.resume()
        sources.append(source)
    }

    Task {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        } catch {
            fail("could not list apps: \(error.localizedDescription)\n\(screenRecordingHint())", code: 1)
        }
        guard let app = content.applications.first(where: { $0.bundleIdentifier == appID }) else {
            fail("\(appID) is not available to record. Open it, sign in, and make sure it has a window open.", code: 1)
        }
        guard let display = content.displays.first else { fail("no display found", code: 1) }

        let filter = SCContentFilter(display: display, including: [app], exceptingWindows: [])
        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = true
        configuration.sampleRate = 48000
        configuration.channelCount = 2
        configuration.excludesCurrentProcessAudio = true
        // Video is required by the API but not used: keep it tiny and slow.
        configuration.width = 16
        configuration.height = 16
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)

        do {
            let stream = SCStream(filter: filter, configuration: configuration, delegate: recorder)
            try stream.addStreamOutput(recorder, type: .audio, sampleHandlerQueue: queue)
            try stream.addStreamOutput(recorder, type: .screen, sampleHandlerQueue: queue)
            try await stream.startCapture()
            DispatchQueue.main.async { state.stream = stream }
        } catch {
            fail("could not start the capture: \(error.localizedDescription)\n\(screenRecordingHint())", code: 1)
        }
        print("Recording audio from \(app.applicationName) only.")
        print("Play each voice message, one at a time. Wait for \"clip N done\" before the next.")
        print("Press Ctrl-C when you have played them all.")
    }

    withExtendedLifetime(sources) { dispatchMain() }
}
