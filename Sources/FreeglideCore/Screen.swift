import CoreGraphics
import Foundation

/// Identity of one process lifetime and one window. Never use just the PID.
/// launchedAt is microseconds since the Unix epoch. windowID is a local AX handle alias.
public struct WindowBinding: Sendable, Equatable {
    public let pid: Int32
    public let launchedAt: UInt64
    public let bundleID: String
    public let windowID: UUID

    public init(pid: Int32, launchedAt: UInt64, bundleID: String, windowID: UUID) {
        self.pid = pid
        self.launchedAt = launchedAt
        self.bundleID = bundleID
        self.windowID = windowID
    }
}

/// Normalized AX roles. Unknown roles carry no implicit permission.
public enum ElementRole: String, Sendable, Codable {
    case button, textField, textArea, checkbox, menuItem, link, tab, list, scrollArea, other
}

/// A local reference scoped to a snapshot. No AX objects or field values cross the boundary.
/// Frames are global Quartz points. A secure or indeterminate field has no readable label.
public struct ScreenElement: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let role: ElementRole
    public let label: String
    public let frame: CGRect
    public let isEnabled: Bool
    public let isProtected: Bool
    public let isSelected: Bool?
    public let menuPath: [String]

    public init(id: UUID = UUID(), role: ElementRole, label: String, frame: CGRect,
                isEnabled: Bool, isProtected: Bool, isSelected: Bool? = nil, menuPath: [String] = []) {
        self.menuPath = isProtected ? [] : menuPath
        self.id = id
        self.role = role
        self.label = isProtected ? "" : label
        self.frame = frame
        self.isEnabled = isEnabled
        self.isProtected = isProtected
        self.isSelected = isSelected
    }
}

/// One immutable, expiring observation. Warnings contain relevant dialog labels only.
public struct ScreenSnapshot: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let observedAt: ContinuousClock.Instant
    public let binding: WindowBinding
    public let elements: [ScreenElement]
    public let focusedID: UUID?
    public let warnings: [String]
    public let isRestricted: Bool

    public init(id: UUID = UUID(), observedAt: ContinuousClock.Instant = .now, binding: WindowBinding,
                elements: [ScreenElement], focusedID: UUID? = nil, warnings: [String] = [],
                isRestricted: Bool = false) {
        self.id = id
        self.observedAt = observedAt
        self.binding = binding
        self.elements = elements
        self.focusedID = focusedID
        self.warnings = warnings
        self.isRestricted = isRestricted
    }
}

/// An ordinal is one-based in stable reading order. A model alias never becomes a selector.
public struct ElementQuery: Sendable, Equatable, Codable {
    public let label: String
    public let role: ElementRole?
    public let ordinal: Int?

    public init(label: String, role: ElementRole? = nil, ordinal: Int? = nil) {
        self.label = label
        self.role = role
        self.ordinal = ordinal
    }
}

/// Only a unique, independently validated match can reach execution.
public enum Match: Sendable, Equatable {
    case unique(ScreenElement)
    case ambiguous([ScreenElement])
    case missing
}
