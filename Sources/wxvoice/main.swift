import Foundation

setvbuf(stdout, nil, _IOLBF, 0)

func fail(_ message: String, code: Int32 = 2) -> Never {
    FileHandle.standardError.write(("error: " + message + "\n").data(using: .utf8)!)
    exit(code)
}

func printUsage() {
    print("""
    wxvoice - save WeChat voice messages as audio files (macOS)

    USAGE
      wxvoice record <out-dir> [options]   Record the app's audio while you play each
                                           voice message, then split into one file per
                                           message when you press Ctrl-C.
      wxvoice split <session.wav> <out-dir> [options]
                                           Split an existing recording again.
      wxvoice doctor [--app <bundle-id>]   Check permission and that the app is running.
      wxvoice selftest                     Run the splitter on a synthetic recording.

    OPTIONS
      --app <bundle-id>    App to record. Default: com.tencent.xinWeChat
      --gap <seconds>      Silence that separates two messages. Default: 1.0
      --min-clip <seconds> Ignore sounds shorter than this. Default: 0.5
      --no-m4a             Write only WAV files.
      -h, --help           Show this help.
    """)
}

var arguments = Array(CommandLine.arguments.dropFirst())
guard let command = arguments.first else { printUsage(); exit(2) }
arguments.removeFirst()

var positional: [String] = []
var appID = "com.tencent.xinWeChat"
var splitOptions = SplitOptions()

var index = 0
while index < arguments.count {
    let argument = arguments[index]
    func value() -> String {
        index += 1
        guard index < arguments.count else { fail("missing value for \(argument)") }
        return arguments[index]
    }
    func number() -> Double {
        let text = value()
        guard let parsed = Double(text), parsed > 0, parsed <= 3600 else {
            fail("\(argument) needs a number of seconds between 0 and 3600, got \(text)")
        }
        return parsed
    }
    switch argument {
    case "--app": appID = value()
    case "--gap": splitOptions.gapSeconds = number()
    case "--min-clip": splitOptions.minClipSeconds = number()
    case "--no-m4a": splitOptions.writeM4A = false
    case "-h", "--help": printUsage(); exit(0)
    default:
        if argument.hasPrefix("--") { fail("unknown option \(argument)") }
        positional.append(argument)
    }
    index += 1
}

switch command {
case "record":
    guard positional.count == 1 else { fail("usage: wxvoice record <out-dir>") }
    let outDir = URL(fileURLWithPath: positional[0])
    checkOutputFolderIsFresh(outDir, forRecording: true)
    runRecord(outDir: outDir, appID: appID, options: splitOptions)

case "split":
    guard positional.count == 2 else { fail("usage: wxvoice split <session.wav> <out-dir>") }
    checkOutputFolderIsFresh(URL(fileURLWithPath: positional[1]), forRecording: false)
    do {
        let results = try splitSession(
            URL(fileURLWithPath: positional[0]),
            into: URL(fileURLWithPath: positional[1]),
            options: splitOptions
        )
        exit(results.isEmpty ? 1 : 0)
    } catch {
        fail("\(error)", code: 1)
    }

case "doctor":
    runDoctor(appID: appID)

case "selftest":
    runSelfTest()

case "-h", "--help", "help":
    printUsage()

default:
    printUsage()
    fail("unknown command \(command)")
}
