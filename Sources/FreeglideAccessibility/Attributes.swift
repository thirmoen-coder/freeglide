import ApplicationServices
import Foundation
import FreeglideCore

/// The outcome of one batched attribute request. macOS reports errors per
/// attribute, and ordinary apps return `.failure` for one of them all the time.
/// Such an attribute is missing. Only errors about the element itself are thrown.
package struct AXAttributes {
    private var values: [String: AnyObject] = [:]
    /// Answered with an error other than "there is no such value".
    package private(set) var failed = Set<String>()

    package init(_ names: [String], _ raw: [AnyObject]) throws {
        guard names.count == raw.count else { throw FreeglideError.unavailable }
        for (name, value) in zip(names, raw) {
            if CFGetTypeID(value) == CFNullGetTypeID() { continue }
            guard let error = Self.error(in: value) else {
                values[name] = value
                continue
            }
            switch error {
            case .attributeUnsupported, .noValue: continue
            case .invalidUIElement, .cannotComplete, .apiDisabled: try Self.check(error)
            default: failed.insert(name)
            }
        }
    }

    static func check(_ error: AXError) throws {
        switch error {
        case .success: return
        case .apiDisabled: throw FreeglideError.permissionDenied
        case .invalidUIElement: throw FreeglideError.staleTarget
        case .cannotComplete: throw FreeglideError.timeout
        default: throw FreeglideError.unavailable
        }
    }

    private static func error(in raw: AnyObject) -> AXError? {
        guard let value: AXValue = cast(raw, AXValueGetTypeID()), AXValueGetType(value) == .axError else { return nil }
        return scalar(raw, .axError, AXError.failure) ?? .failure
    }

    // Conditional downcasts of a concrete CF class alone don't check its type ID.
    private static func cast<T>(_ raw: AnyObject?, _ type: CFTypeID) -> T? {
        guard let raw, CFGetTypeID(raw) == type else { return nil }
        return raw as? T
    }

    private static func scalar<T>(_ raw: AnyObject?, _ type: AXValueType, _ initial: T) -> T? {
        guard let value: AXValue = cast(raw, AXValueGetTypeID()), AXValueGetType(value) == type else { return nil }
        var result = initial
        guard withUnsafeMutablePointer(to: &result, {
            AXValueGetValue(value, type, UnsafeMutableRawPointer($0))
        }) else { return nil }
        return result
    }

    static func handle(_ raw: AnyObject?) -> AXHandle? {
        let item: AXUIElement? = cast(raw, AXUIElementGetTypeID())
        return item.map(AXHandle.native)
    }

    package func string(_ name: String) -> String? { values[name] as? String }
    /// The first of these that has any text. One failed attribute does not hide the others.
    package func firstText(_ names: [String]) -> String {
        names.lazy.compactMap(string).first { !$0.isEmpty } ?? ""
    }
    /// The app said that there is no such value. Not the same as a failed lookup.
    func isAbsent(_ name: String) -> Bool { values[name] == nil && !failed.contains(name) }
    func flag(_ name: String) -> Bool? { values[name] as? Bool }
    func handle(_ name: String) -> AXHandle? { Self.handle(values[name]) }
    func range(_ name: String) -> CFRange? { Self.scalar(values[name], .cfRange, CFRange()) }

    /// Nil when the list could not be read. A missing list is an empty one.
    package func handles(_ name: String) -> [AXHandle]? {
        if failed.contains(name) { return nil }
        return (values[name] as? [AnyObject])?.compactMap(Self.handle) ?? []
    }

    /// `secureInput` is the system-wide flag that a password field turns on while it has focus.
    package func facts(secureInput: () -> Bool = { false }) -> AXFacts {
        let role = string(kAXRoleAttribute) ?? ""
        // WebKit, Chromium and Messages answer "no value" for an ordinary text field
        // and AXSecureTextField for a password. Only a *failed* lookup leaves the kind
        // unknown. Secure input adds a second, independent reason to stay away.
        var subrole = string(kAXSubroleAttribute)
        if isAbsent(kAXSubroleAttribute) {
            subrole = ["AXTextField", "AXTextArea", "AXComboBox"].contains(role) && secureInput() ? nil : ""
        }
        var frame: CGRect?
        if let point = Self.scalar(values[kAXPositionAttribute], .cgPoint, CGPoint.zero),
           let size = Self.scalar(values[kAXSizeAttribute], .cgSize, CGSize.zero) {
            frame = CGRect(origin: point, size: size)
        }
        var facts = AXFacts(role: role, subrole: subrole, frame: frame, enabled: flag(kAXEnabledAttribute))
        facts.selected = flag(kAXSelectedAttribute)
        facts.expanded = flag(kAXExpandedAttribute)
        facts.hidden = flag(kAXHiddenAttribute) == true
        facts.modal = flag(kAXModalAttribute) == true
        facts.defaultButton = handle(kAXDefaultButtonAttribute)
        facts.horizontal = handle(kAXHorizontalScrollBarAttribute)
        facts.vertical = handle(kAXVerticalScrollBarAttribute)
        facts.edited = flag(kAXEditedAttribute)
        facts.identifier = string(kAXIdentifierAttribute)
        return facts
    }

    package static let structural = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXPositionAttribute, kAXSizeAttribute,
        kAXEnabledAttribute, kAXSelectedAttribute, kAXExpandedAttribute, kAXHiddenAttribute,
        kAXModalAttribute, kAXDefaultButtonAttribute, kAXHorizontalScrollBarAttribute,
        kAXVerticalScrollBarAttribute, kAXEditedAttribute, kAXIdentifierAttribute
    ]
}

/// Address fields show each recipient as an attachment. The field value then only
/// holds U+FFFC. Every one of them must have a readable name, in the same order.
package enum AXTokens {
    package static func expand(_ value: String, _ tokens: [String]) -> String? {
        guard value.contains("\u{FFFC}") else { return tokens.isEmpty ? value : nil }
        var rest = tokens[...]
        var result = ""
        for character in value {
            for scalar in character.unicodeScalars {
                guard scalar == "\u{FFFC}" else {
                    result.unicodeScalars.append(scalar)
                    continue
                }
                guard let token = rest.popFirst(), !token.isEmpty,
                      !token.contains(where: { ",;\u{FFFC}".contains($0) }) else { return nil }
                if !result.isEmpty, !result.hasSuffix(", ") { result += ", " }
                result += token
            }
        }
        return rest.isEmpty ? result : nil
    }
}
