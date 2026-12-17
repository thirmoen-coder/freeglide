import Darwin
import Foundation
import FreeglideCore
import FreeglideUI

/// One failed assertion. The process continues with the next case.
public struct CheckFailure: Error, CustomStringConvertible {
    public let description: String
}

/// Accept already-evaluated expressions so callers can also pass async or throwing results.
public func expect(_ condition: Bool, _ message: String = "The expectation was not met",
                   file: StaticString = #fileID, line: UInt = #line) throws {
    if !condition { throw CheckFailure(description: "\(file):\(line) – \(message)") }
}

/// Verify an exact failure, including its call site. A missing throw fails the case.
@MainActor
public func expectError(_ expected: FreeglideError, file: StaticString = #fileID, line: UInt = #line,
                        _ body: () async throws -> Void) async throws {
    do { try await body() }
    catch {
        try expect(error as? FreeglideError == expected, "Got \(error), expected \(expected)", file: file, line: line)
        return
    }
    throw CheckFailure(description: "\(file):\(line) – Missing error \(expected)")
}

/// Serial runner. Tests can launch concurrent work explicitly and must await its completion.
@MainActor
public final class CheckSuite {
    private(set) var passed = 0
    private(set) var failed = 0

    public func check(_ name: String, file: StaticString = #fileID, line: UInt = #line,
                      _ body: () async throws -> Void) async {
        do {
            try await body()
            passed += 1
            print("  ✓ \(name)")
        } catch {
            failed += 1
            print("  ✗ \(name) (\(file):\(line)) – \(error)")
        }
    }
}

/// Each owner edits only its own module directory. Exit 2 for invalid or empty selection.
@main
@MainActor
enum Runner {
    typealias Group = (CheckSuite) async -> Void
    static func main() async {
        let groups: [(String, Group)] = [
            ("Core", checkCore), ("Language", checkLanguage), ("Accessibility", checkAccessibility),
            ("Input", checkInput), ("Speech", checkSpeech), ("Think", checkThink),
            ("Agent", checkAgent), ("App", checkApp), ("Fixture", checkFixture), ("Integration", checkIntegration)
        ]
        let args = Array(CommandLine.arguments.dropFirst())
        if args == ["--command-list"] {
            print(AppStrings.readmeCommands)
            exit(0)
        }
        let selected = groups.filter { name, _ in
            args.isEmpty || (args.count == 2 && args.first == "--module" &&
                [name, "Freeglide" + name].contains { $0.lowercased() == args.last?.lowercased() })
        }
        guard !selected.isEmpty else {
            print("Usage: FreeglideChecks [--module \(groups.map(\.0).joined(separator: "|"))]")
            exit(2)
        }
        let suite = CheckSuite()
        for (name, run) in selected {
            print(name)
            let count = suite.passed + suite.failed
            await run(suite)
            if count == suite.passed + suite.failed {
                print("Empty check group – \(name)")
                exit(2)
            }
        }
        let label = selected.count == 1 ? "check group" : "check groups"
        print("\(suite.passed) passed, \(suite.failed) failed in \(selected.count) \(label)")
        if suite.failed > 0 { exit(1) }
    }
}
