import ApplicationServices
import Foundation
import FreeglideCore

extension MacServices {
    package func column(_ index: Int, in binding: WindowBinding) async throws -> [String] {
        guard ["com.apple.iWork.Numbers", "com.microsoft.Excel"].contains(binding.bundleID),
              try await desktop.frontmost() == binding else { throw FreeglideError.staleTarget }
        let values = try SheetReader(pid: binding.pid).read(index)
        guard try await desktop.frontmost() == binding else { throw FreeglideError.staleTarget }
        return values
    }
}

/// Read a unique, complete AX table only. A virtualized viewport, multiple
/// tables, merged cells, missing rows or a formula never imply a partial sum.
private struct SheetReader {
    let pid: pid_t
    let deadline = ContinuousClock.now + .seconds(3)

    private func check(_ element: AXUIElement) throws {
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw FreeglideError.timeout }
        var actual: pid_t = 0
        guard AXUIElementGetPid(element, &actual) == .success, actual == pid,
              AXUIElementSetMessagingTimeout(element, 0.06) == .success else { throw FreeglideError.staleTarget }
    }

    private func get(_ element: AXUIElement, _ key: String) throws -> CFTypeRef? {
        try check(element)
        var raw: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, key as CFString, &raw)
        if error == .attributeUnsupported || error == .noValue { return nil }
        guard error == .success else { throw FreeglideError.unavailable }
        return raw
    }

    private func checked<T>(_ value: CFTypeRef?, _ type: CFTypeID) throws -> T {
        guard let value, CFGetTypeID(value) == type, let typed = value as? T else { throw FreeglideError.ambiguous }
        return typed
    }

    private func coordinate(_ cell: AXUIElement, _ key: String, _ index: Int) throws {
        let range: AXValue = try checked(get(cell, key), AXValueGetTypeID())
        var span = CFRange()
        guard AXValueGetType(range) == .cfRange,
              AXValueGetValue(range, .cfRange, &span), span.length == 1, span.location == index else {
            throw FreeglideError.ambiguous
        }
    }

    func read(_ column: Int) throws -> [String] {
        let app = AXUIElementCreateApplication(pid)
        let window: AXUIElement = try checked(get(app, kAXFocusedWindowAttribute), AXUIElementGetTypeID())
        var stack = [window]
        var tables: [AXUIElement] = []
        var count = 0
        while let current = stack.popLast() {
            count += 1
            guard count <= 512, let role = try get(current, kAXRoleAttribute) as? String else {
                throw FreeglideError.limitExceeded
            }
            if role == "AXTable" || role == "AXGrid" { tables.append(current); continue }
            if let children = try get(current, kAXChildrenAttribute) as? [AnyObject] {
                guard children.count <= 512 else { throw FreeglideError.limitExceeded }
                for child in children { stack.append(try checked(child, AXUIElementGetTypeID())) }
            }
        }
        guard tables.count == 1, let table = tables.first,
              let rows = try get(table, kAXRowCountAttribute) as? Int, (1...1000).contains(rows),
              let columns = try get(table, kAXColumnCountAttribute) as? Int, column < columns else {
            throw FreeglideError.ambiguous
        }
        var result: [String] = []
        for row in 0..<rows {
            try check(table)
            var raw: CFTypeRef?
            guard AXUIElementCopyParameterizedAttributeValue(table, kAXCellForColumnAndRowParameterizedAttribute as CFString,
                                                             [column, row] as CFArray, &raw) == .success else {
                throw FreeglideError.unsupported
            }
            let cell: AXUIElement = try checked(raw, AXUIElementGetTypeID())
            guard try get(cell, kAXRoleAttribute) as? String == "AXCell",
                  try get(cell, kAXSubroleAttribute) == nil,
                  try get(cell, "AXProtectedContent") == nil,
                  try get(cell, "AXFormula") == nil else { throw FreeglideError.ambiguous }
            try coordinate(cell, kAXColumnIndexRangeAttribute, column)
            try coordinate(cell, kAXRowIndexRangeAttribute, row)
            let value = try get(cell, kAXValueAttribute)
            if let text = value as? String { result.append(text) }
            else if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
                result.append(number.stringValue.replacingOccurrences(of: ".", with: ","))
            } else { throw FreeglideError.ambiguous }
        }
        let live: AXUIElement = try checked(get(app, kAXFocusedWindowAttribute), AXUIElementGetTypeID())
        guard CFEqual(window, live), try get(table, kAXRowCountAttribute) as? Int == rows else {
            throw FreeglideError.staleTarget
        }
        return result
    }
}
