import AppKit

// Writing to a helper that just exited must not kill the app.
signal(SIGPIPE, SIG_IGN)
let app = NSApplication.shared
if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count {
    MainActor.assumeIsolated { Snapshot.run(to: CommandLine.arguments[i + 1]) }
    exit(0)
}
if CommandLine.arguments.contains("--selftest-features") {
    exit(MainActor.assumeIsolated { SelfTest.features() })
}
if CommandLine.arguments.contains("--selftest-linger") {
    exit(MainActor.assumeIsolated { SelfTest.linger() })
}
if CommandLine.arguments.contains("--selftest-clipboard") {
    exit(SelfTest.clipboard())
}
if let i = CommandLine.arguments.firstIndex(of: "--login-item"), i + 1 < CommandLine.arguments.count {
    exit(LoginItem.command(CommandLine.arguments[i + 1]))
}
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
