import AppKit
import ApplicationServices
import FreeglideAccessibility
import FreeglideCore

// Reads real windows with the app's own reader and prints statistics only.
// Text from the screen is never printed, and nothing is ever pressed or typed.
// The probe never asks for permission. It uses what the terminal already has.

private enum Text {
    static let usage = """
        Usage: Probe [--count N] [bundle ID or process ID …]
        Without a name the app in front is read. The app must already be open.
        """
    static let permission = "This program lacks Accessibility permission. Nothing was read."
    static let notRunning = "not running"
    static let hidden = "not on screen"
    static let columns = ["App", "Read", "Nodes", "Depth", "ms", "Failed", "Zero frame", "Duplicates", "Unread",
                          "Off screen", "Protected", "Buttons", "Unique", "Recheck ms", "Press ready",
                          "Scroll ready"]

    static func outcome(_ report: WindowProbe.Report) -> String {
        if let error = report.error { return "no (\(error.rawValue))" }
        if !report.hasWindow { return "no window" }
        if report.sealed { return "blocked app" }
        if report.restricted { return "blocked content" }
        return report.incomplete ? "partial" : "yes"
    }

    static func check(_ value: FreeglideError??) -> String {
        guard let value else { return "–" }
        return value.map { "no (\($0.rawValue))" } ?? "yes"
    }
}

private func row(_ cells: [String]) { print("| " + cells.joined(separator: " | ") + " |") }

private func printReport(_ name: String, _ report: WindowProbe.Report) {
    let stats = report.stats
    row([name, Text.outcome(report), "\(stats.elements)", "\(stats.depth)",
         String(format: "%.0f", report.milliseconds), "\(stats.failed)", "\(stats.unusableFrames)",
         "\(stats.duplicates)", "\(stats.unread + stats.unreadRows)", "\(stats.offscreen)", "\(stats.protected)",
         "\(report.controls)", "\(report.unique)", String(format: "%.0f", report.recheckMilliseconds),
         Text.check(report.recheck), report.succeeded && !report.onScreen ? Text.hidden : Text.check(report.scroll)])
}

private func processes(_ name: String) -> [NSRunningApplication] {
    if let pid = pid_t(name) { return NSRunningApplication(processIdentifier: pid).map { [$0] } ?? [] }
    return NSRunningApplication.runningApplications(withBundleIdentifier: name)
}

private var names = Array(CommandLine.arguments.dropFirst())
private var repeats = 1
if let index = names.firstIndex(of: "--count"), names.indices.contains(index + 1),
   let count = Int(names[index + 1]), (1...50).contains(count) {
    repeats = count
    names.removeSubrange(index...(index + 1))
}
guard !names.contains(where: { $0.hasPrefix("-") }) else {
    print(Text.usage)
    exit(2)
}
guard AXIsProcessTrusted() else {
    print(Text.permission)
    exit(1)
}
if names.isEmpty, let front = NSWorkspace.shared.frontmostApplication { names = ["\(front.processIdentifier)"] }
row(Text.columns)
row(Text.columns.map { _ in "---" })
for name in names {
    let apps = processes(name)
    if apps.isEmpty { print("\(name): \(Text.notRunning)") }
    for app in apps {
        for _ in 0..<repeats {
            printReport(app.bundleIdentifier ?? name, WindowProbe(pid: app.processIdentifier).read())
        }
    }
}
