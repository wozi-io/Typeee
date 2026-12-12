import AppKit

#if TYPEEE_REHEARSAL
// Exercise the embedded framework and signed bundle configuration without
// creating an app delegate, registering a shortcut, or starting a run loop.
if CommandLine.arguments.dropFirst().contains("--smoke-updater") {
    guard Bundle.main.bundleIdentifier == "io.wozi.typeee-mac.rehearsal",
          Bundle.main.object(forInfoDictionaryKey: "SUEnableAutomaticChecks") as? Bool == false,
          Bundle.main.object(forInfoDictionaryKey: "SUDefaultsDomain") as? String
              == "io.wozi.typeee-mac.rehearsal.v2.updates" else { exit(2) }
    let updates = Updates()
    guard updates.channel == .test else { exit(3) }
    updates.start(whenIdle: { false }, refreshMenu: {})
    guard !updates.unavailable, !updates.automatic else { exit(4) }
    print("Typeee updater smoke test passed")
    exit(0)
}
#endif

let app = NSApplication.shared
let delegate = AppDelegate()
app.setActivationPolicy(.accessory)
app.delegate = delegate
app.run()

