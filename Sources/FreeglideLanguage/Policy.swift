import Foundation
import FreeglideCore

/// Risk of one prepared action: the highest level of the command, the action, the target,
/// the focus, the role, the menu path, the dialog warnings, the app and the expected effect.
/// Every signal can only raise the level. Nothing the model proposes can lower it.
enum Policy {
    static let maxScroll = 10

    static func level(_ proposal: PreparedAction, command: String) -> RiskLevel {
        let snapshot = proposal.snapshot
        if snapshot.isRestricted { return .black }
        let analysis = NorwegianLanguage.analysis(command, in: snapshot)
        var level: RiskLevel = .green
        switch analysis.intent {
        case .stop, .ask:
            return .black
        case .reflex(let step), .look(let step):
            // The proposal must be exactly what the user said.
            if step != proposal.step { level = .red }
        case .think, .recipe:
            break
        }
        level = max(level, DangerScan(analysis.intentText).level)
        guard level < .black else { return .black }
        let step = proposal.step
        if case .openApp(let id) = step.action {
            return max(level, openApp(id, expected: step.expected))
        }
        let context = Context(snapshot)
        if context.blocked { return .black }
        level = max(level, action(step, target: proposal.target, context: context))
        return max(level, effect(step))
    }

    // MARK: Actions

    private static func action(_ step: PlanStep, target: ScreenElement?, context: Context) -> RiskLevel {
        switch step.action {
        case .scroll(_, let count):
            return (1...maxScroll).contains(count) ? .green : .red
        case .openApp(let id):
            return openApp(id, expected: step.expected)
        case .shortcut(let shortcut):
            return self.shortcut(shortcut, context: context)
        case .menu(let path):
            return menu(path, target: target, context: context)
        case .press(let query):
            return press(query, target: target, context: context)
        case .focus(let query):
            return focus(query, target: target, context: context)
        case .write(let text, let field):
            return write(text, field: field, target: target ?? context.focused, context: context)
        }
    }

    static func openApp(_ id: String, expected: ExpectedEffect) -> RiskLevel {
        guard AppPolicy.isWellFormed(id) else { return .black }
        var level: RiskLevel
        if AppPolicy.isSettings(id) {
            level = .yellow
        } else if AppPolicy.isBlocked(id) {
            return .black
        } else {
            level = KnownApps.isKnown(bundleID: id) ? .green : .yellow
        }
        if case .frontmost(let expectedID) = expected, expectedID.lowercased() == id.lowercased() {
            return level
        }
        level = max(level, .red)
        return level
    }

    /// What pressing an element means in its window.
    static func element(_ element: ScreenElement, context: Context) -> RiskLevel {
        if element.isProtected { return .black }
        let scan = DangerScan(element.label)
        var level = scan.level
        // An unreadable or direction-spoofed label hides what the button does.
        if scan.unreadable || scan.spoofed { level = max(level, .red) }
        if !scan.cancel {
            // «OK» or «Fortsett» take their consequence from the dialog.
            level = max(level, context.warnings.level)
            if scan.confirmation {
                level = max(level, .yellow)
                if context.money { level = max(level, .red) }
            }
        }
        // A price on the button itself, such as App Store's «49,00 kr», commits money without a danger word.
        if DangerWords.mentionsMoney(element.label) { level = max(level, .red) }
        if element.role == .other { level = max(level, .yellow) }
        return level
    }

    private static func press(_ query: ElementQuery, target: ScreenElement?, context: Context) -> RiskLevel {
        var level = DangerScan(query.label).level
        guard let target else { return max(level, .red) }
        level = max(level, element(target, context: context))
        if context.protectedPresent { level = max(level, .yellow) }
        // «Trykk den første knappen» names no button. The user has not said which label they expect,
        // so a button the word list does not know still gets a card. Tabs and menu items only navigate.
        if Self.isUnnamed(query), target.role != .tab, target.role != .menuItem { level = max(level, .yellow) }
        // A button in a language the word lists do not cover may delete or send without a known word.
        // Tabs only navigate, and pressing a field only puts the cursor there.
        if level < .yellow, Self.actsOnPress(target.role), !DangerScan(target.label).cancel,
           LabelLanguage.isForeign(target.label, window: context.pageText) {
            level = .yellow
        }
        return level
    }

    private static func actsOnPress(_ role: ElementRole) -> Bool {
        switch role {
        case .button, .checkbox, .menuItem, .link, .other: return true
        case .tab, .textField, .textArea, .list, .scrollArea: return false
        }
    }

    /// Chosen by position or number, without any word of the label.
    static func isUnnamed(_ query: ElementQuery) -> Bool {
        query.ordinal != nil && LanguageText.words(query.label).isEmpty
    }

    private static func focus(_ query: ElementQuery, target: ScreenElement?, context: Context) -> RiskLevel {
        guard let target else { return .red }
        if target.isProtected { return .black }
        // Focus alone changes nothing. A later key press is judged on its own.
        if DangerScan(target.label).level == .black || DangerScan(query.label).level == .black { return .black }
        return context.protectedPresent ? .yellow : .green
    }

    private static func write(_ text: String, field: ElementQuery?, target: ScreenElement?,
                              context: Context) -> RiskLevel {
        // An unknown field, a field that cannot hold text or a protected field is never written to.
        guard let target, !target.isProtected,
              target.role == .textField || target.role == .textArea else { return .black }
        if DangerScan(target.label).level == .black { return .black }
        if let field, DangerScan(field.label).level == .black { return .black }
        var level: RiskLevel = context.protectedPresent ? .yellow : .green
        // The executor focuses the target first. If that fails, keys must not reach a protected field.
        if let focused = context.focused, focused.id != target.id, focused.isProtected { level = .red }
        // Line breaks act as Enter, which sends in many apps.
        let hasControl = text.unicodeScalars.contains {
            CharacterSet.newlines.contains($0) || $0.properties.generalCategory == .control
        }
        if text.isEmpty || text.count > Grammar.maxWriteCharacters || hasControl { level = .red }
        return level
    }

    /// Once the item is found, it is judged exactly like a button with the same text, so a menu is never a
    /// way around a card. Every name on the path can still raise the level.
    private static func menu(_ path: [String], target: ScreenElement?, context: Context) -> RiskLevel {
        guard let last = path.last, path.count <= Grammar.maxMenuDepth else { return .red }
        var level: RiskLevel = context.protectedPresent ? .yellow : .green
        if let target { level = max(level, press(ElementQuery(label: last), target: target, context: context)) }
        for (index, item) in path.enumerated() {
            // The top-level Format menu only opens a menu. «Format» on its own elsewhere is yellow.
            if index == 0, path.count >= 2, LanguageText.fold(item) == "format" { continue }
            let scan = DangerScan(item)
            level = max(level, scan.level)
            if scan.unreadable || scan.spoofed { level = max(level, .red) }
            if scan.confirmation, !scan.cancel {
                level = max(level, .yellow, context.warnings.level)
                if context.money { level = max(level, .red) }
            }
        }
        return level
    }

    // MARK: Keys

    private static func shortcut(_ shortcut: Shortcut, context: Context) -> RiskLevel {
        switch shortcut {
        case .nextTab, .previousTab, .back, .forward, .zoomIn, .zoomOut:
            return .green
        case .undo:
            return .yellow
        case .closeWindow:
            return max(.yellow, context.unsaved ? .red : .green, context.warnings.level)
        case .quit:
            return .red
        case .enter, .commandEnter, .space, .tab:
            return key(shortcut, context: context)
        }
    }

    /// Enter activates the default button, space and Tab act on the focused element.
    private static func key(_ shortcut: Shortcut, context: Context) -> RiskLevel {
        guard let focused = context.focused else { return shortcut == .tab ? .yellow : .red }
        if focused.isProtected { return .black }
        let focusScan = DangerScan(focused.label)
        if focusScan.level == .black { return .black }
        let isText = focused.role == .textField || focused.role == .textArea
        let base: RiskLevel
        switch shortcut {
        case .enter:
            if focused.role == .textArea {
                // Return sends in chat apps, mail and web forms. Only known editors are green, every other app
                // is yellow, so an unlisted chat app never sends without a card.
                if context.isMessaging || context.isBrowser {
                    base = .red
                } else {
                    base = AppPolicy.isPlainEditor(context.bundleID) ? .green : .yellow
                }
            } else if focused.role == .textField {
                base = Self.isSearch(focused.label) && !context.isMessaging ? .green : .red
            } else {
                base = max(.red, element(focused, context: context))
            }
        case .commandEnter:
            base = max(.red, isText ? .green : element(focused, context: context))
        default:
            base = isText ? .green : element(focused, context: context)
        }
        var level = max(base, context.warnings.level)
        if context.money { level = max(level, .red) }
        if context.protectedPresent { level = max(level, .yellow) }
        return level
    }

    private static func isSearch(_ label: String) -> Bool {
        LanguageText.words(label).contains { word in
            word.hasPrefix("søk") || word.hasPrefix("search") || word == "finn" || word == "filter"
        }
    }

    // MARK: Expected effect

    /// An effect that does not fit the action is a conflicting signal. Closing is at least yellow.
    static func effect(_ step: PlanStep) -> RiskLevel {
        let fits: Bool
        switch (step.action, step.expected) {
        case (.scroll, .scrolled), (.write, .textInserted), (.focus, .focused):
            fits = true
        case (.openApp(let id), .frontmost(let expected)):
            fits = id.lowercased() == expected.lowercased()
        case (.press, let effect), (.menu, let effect):
            fits = !Self.isForeign(effect)
        case (.shortcut(let shortcut), let effect):
            switch shortcut {
            case .enter, .commandEnter, .space, .tab: fits = !Self.isForeign(effect)
            default: fits = effect == Vocabulary.effect(of: shortcut)
            }
        default:
            fits = false
        }
        var level: RiskLevel = fits ? .green : .red
        if step.expected == .windowClosed { level = max(level, .yellow) }
        return level
    }

    private static func isForeign(_ effect: ExpectedEffect) -> Bool {
        switch effect {
        case .frontmost, .textInserted, .scrolled: return true
        default: return false
        }
    }
}

/// Everything about the window that can raise the level of any action in it.
struct Context: Sendable {
    let blocked: Bool
    let warnings: DangerScan
    let money: Bool
    let unsaved: Bool
    let protectedPresent: Bool
    let focused: ScreenElement?
    let isMessaging: Bool
    let isBrowser: Bool
    let bundleID: String
    /// Every label in the window, one per line.
    let pageText: String

    init(_ snapshot: ScreenSnapshot) {
        let warningText = snapshot.warnings.joined(separator: "\n")
        warnings = DangerScan(warningText)
        pageText = snapshot.elements.lazy.map(\.label).joined(separator: "\n")
        let page = DangerScan(pageText)
        let bundleID = snapshot.binding.bundleID
        blocked = AppPolicy.isBlocked(bundleID) || warnings.blocking || page.blocking
        money = Money.contains(LanguageText.fold(warningText))
        unsaved = warnings.unsaved || page.unsaved
        protectedPresent = snapshot.elements.contains(where: \.isProtected)
        focused = snapshot.focusedID.flatMap { id in snapshot.elements.first { $0.id == id } }
        isMessaging = AppPolicy.messaging.contains(bundleID.lowercased())
        isBrowser = AppPolicy.browsers.contains(bundleID.lowercased())
        self.bundleID = bundleID
    }
}

/// Apps where acting is never allowed, or where Enter sends.
enum AppPolicy {
    /// The product's own bundle identifier from `Tools/brand.env`, kept stable across renames.
    static let ownBundleID = Brand.bundleID.lowercased()

    private static let blocked: Set<String> = [
        "com.apple.terminal", "com.googlecode.iterm2", "dev.warp.warp-stable", "dev.warp.warp",
        "com.mitchellh.ghostty", "net.kovidgoyal.kitty", "com.github.wez.wezterm", "co.zeit.hyper",
        "io.alacritty", "com.apple.passwords", "com.apple.keychainaccess", "com.apple.systempreferences",
        "com.apple.settings", "com.apple.securityagent", "com.apple.usernotificationcenter",
        "com.apple.coreservices.uiagent", "com.apple.localauthentication.uiagent", "com.apple.loginwindow",
        "com.apple.scripteditor2", "com.apple.automator", "com.apple.diskutility",
        "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop", ownBundleID
    ]
    private static let blockedFragments = ["terminal", "iterm", "bankid", "vipps", "password", "keychain",
                                           "securityagent"]

    static let messaging: Set<String> = [
        "com.apple.mobilesms", "com.tinyspeck.slackmacgap", "net.whatsapp.whatsapp", "desktop.whatsapp",
        "ru.keepcoder.telegram", "org.telegram.desktop", "com.hnc.discord", "com.microsoft.teams",
        "com.microsoft.teams2", "org.whispersystems.signal-desktop", "com.facebook.archon"
    ]
    static let browsers: Set<String> = [
        "com.apple.safari", "com.google.chrome", "org.mozilla.firefox", "com.microsoft.edgemac",
        "company.thebrowser.browser", "com.brave.browser", "com.operasoftware.opera", "com.vivaldi.vivaldi"
    ]

    /// Editors where Return in a text area only starts a new line. Everything else is yellow, because a new
    /// chat or mail app would otherwise send without a card. Apps with built-in chat or comments, such as
    /// Notion, Xcode or Visual Studio Code, are not on the list.
    static let plainEditors: Set<String> = [
        "com.apple.textedit", "com.apple.notes", "com.apple.stickies", "com.apple.iwork.pages",
        "com.apple.iwork.keynote"
    ]

    static func isPlainEditor(_ bundleID: String) -> Bool {
        plainEditors.contains(bundleID.lowercased())
    }

    private static let runningBundleID = Bundle.main.bundleIdentifier?.lowercased()

    static func isBlocked(_ bundleID: String) -> Bool {
        let id = bundleID.lowercased()
        if id.isEmpty || id == runningBundleID { return true }
        return blocked.contains(id) || blockedFragments.contains(where: { id.contains($0) })
    }

    static func isSettings(_ bundleID: String) -> Bool {
        let id = bundleID.lowercased()
        return id == "com.apple.systempreferences" || id == "com.apple.settings"
    }

    /// Reverse-DNS characters only, as Launch Services accepts them.
    static func isWellFormed(_ bundleID: String) -> Bool {
        guard !bundleID.isEmpty, bundleID.count <= 255, !bundleID.hasPrefix("."), !bundleID.hasSuffix(".")
        else { return false }
        return bundleID.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || scalar == "." || scalar == "-"
                || scalar == "_")
        }
    }
}
