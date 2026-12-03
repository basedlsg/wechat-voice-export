import AppKit
import CoreGraphics
import Foundation

func runDoctor(appID: String) -> Never {
    var problems = 0

    let version = ProcessInfo.processInfo.operatingSystemVersion
    let versionText = "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    if version.majorVersion >= 13 {
        print("ok    macOS \(versionText)")
    } else {
        print("FAIL  macOS \(versionText): version 13 or later is needed")
        problems += 1
    }

    let running = NSRunningApplication.runningApplications(withBundleIdentifier: appID)
    if let app = running.first {
        print("ok    \(app.localizedName ?? appID) is running (\(appID))")
    } else {
        print("FAIL  \(appID) is not running: open it and sign in")
        problems += 1
    }

    if CGPreflightScreenCaptureAccess() {
        print("ok    Screen & System Audio Recording permission is granted")
    } else {
        print("FAIL  Screen & System Audio Recording permission is missing")
        print(screenRecordingHint())
        // Ask macOS to show its prompt and add this app to the list.
        _ = CGRequestScreenCaptureAccess()
        problems += 1
    }

    print(problems == 0 ? "Ready to record." : "\(problems) problem\(problems == 1 ? "" : "s") to fix.")
    exit(problems == 0 ? 0 : 1)
}
