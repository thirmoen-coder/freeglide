import AppKit
import FreeglideCore

package protocol AppRegistry: Sendable {
    @MainActor func candidates(for bundleID: String) throws -> [URL]
    @MainActor func launch(_ url: URL, bundleID: String, from binding: WindowBinding,
                           begin: () throws -> Void) throws
}

extension AppRegistry {
    /// Only an exact installed bundle, never a path, search term or URL supplied by a command.
    @MainActor func resolve(_ id: String) throws -> URL {
        guard id.utf8.count <= 255 else { throw FreeglideError.invalidCommand }
        let parts = id.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2, parts.allSatisfy({ part in
            !part.isEmpty && part.utf8.allSatisfy {
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45
            }
        }) else { throw FreeglideError.invalidCommand }
        let matches = try candidates(for: id)
        guard let url = matches.first else { throw FreeglideError.noMatch }
        guard matches.count == 1 else { throw FreeglideError.ambiguous }
        guard url.isFileURL, url.host()?.isEmpty != false, url.pathExtension == "app",
              url.query == nil, url.fragment == nil else { throw FreeglideError.invalidPlan }
        return url
    }
}

struct WorkspaceRegistry: AppRegistry {
    @MainActor func candidates(for bundleID: String) throws -> [URL] {
        NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bundleID)
    }

    @MainActor func launch(_ url: URL, bundleID: String, from binding: WindowBinding,
                           begin: () throws -> Void) throws {
        let values = try url.resourceValues(forKeys: [.isApplicationKey, .volumeIsLocalKey])
        guard values.volumeIsLocal == true, values.isApplication == true,
              try resolve(bundleID) == url, Bundle(url: url)?.bundleIdentifier == bundleID
        else { throw FreeglideError.staleTarget }
        let instances = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        guard instances.count <= 1, instances.allSatisfy({ $0.bundleURL == url && !$0.isTerminated })
        else { throw FreeglideError.ambiguous }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.promptsUserIfNeeded = false
        configuration.allowsRunningApplicationSubstitution = false
        configuration.addsToRecentItems = false
        let workspace = NSWorkspace.shared
        try checkFrontProcess(binding)
        try begin()
        // This reports only submission. The AX owner checks the new foreground identity.
        workspace.openApplication(at: url, configuration: configuration, completionHandler: nil)
    }
}
