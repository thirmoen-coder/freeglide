import Foundation
import FreeglideCore

/// Names from Mail, Notes and Finder themselves, in Norwegian and English.
private enum Names {
    static let send = ["send", "send melding", "send message"]
    static let deleteNote = ["slett", "slett notat", "delete", "delete note"]
    static let trash = ["flytt til papirkurven", "legg i papirkurven", "move to trash", "move to bin"]
    static let pay = ["betal"]
    static let mail = [
        "to": ["til", "to"], "cc": ["kopi", "cc"], "bcc": ["blindkopi", "skjult kopi", "bcc"],
        "subject": ["emne", "subject"],
        "body": ["melding", "meldingsinnhold", "brødtekst", "innhold", "message body", "body"]
    ]
    static let viewMenu = ["vis", "view"]
    static let bccItem = ["blindkopiadressefelt", "bcc address field"]
    /// What the body of a message may consist of. An attachment, an image or a table is
    /// content that the card cannot show.
    static let plainText: Set<String> = ["AXStaticText", "AXGroup", "AXLink", "AXList", "AXListMarker", "AXHeading"]
}

extension Session {
    typealias Evidence = (value: Consequence, object: AXHandle?)

    /// Actions that always need a full and fresh reading, and a card with the contents.
    func isSerious(_ action: Action, target: ScreenElement?, app: String) -> Bool {
        guard let target else { return false }
        switch action {
        case .press, .menu: break
        default: return false
        }
        let label = Matching.key(target.label)
        switch app {
        case "com.apple.mail": return Names.send.contains(label)
        case "com.apple.Notes": return Names.deleteNote.contains(label)
        case "com.apple.finder": return Names.trash.contains(label)
        case Brand.fixtureBundleID: return Names.pay.contains(label)
        default: return false
        }
    }

    /// Only inspect private values on a specific, recognized action in the bound window.
    /// Unknown, missing, offscreen or repeated fields are not evidence of an empty field.
    func consequence(for step: PlanStep, target: ScreenElement?, live: Observation,
                     gate: AXDeadline) throws -> Evidence? {
        let app = live.front.process.bundleID
        guard let target, isSerious(step.action, target: target, app: app) else { return nil }
        // Part of the window is unknown, and so is what would be sent or removed.
        guard !live.unsure, live.plan.scope == nil else { throw FreeglideError.ambiguous }
        let operation: Consequence.Operation
        var object: AXHandle?
        var observedValues: [String] = []
        switch app {
        case "com.apple.mail":
            var form = try fields(in: live, gate: gate, names: Names.mail, optional: "bcc")
            if form["bcc"] == nil, try hidesBcc(live, gate) { form["bcc"] = "" }
            guard let to = form["to"], let cc = form["cc"], form["bcc"] == "",
                  let subject = form["subject"], let body = form["body"] else { throw FreeglideError.ambiguous }
            func addresses(_ raw: String) -> [String] {
                if raw.isEmpty { return [] }
                return raw.components(separatedBy: CharacterSet(charactersIn: ",;"))
                    .map { $0.trimmingCharacters(in: .whitespaces) }
            }
            observedValues = [to, cc]
            operation = .sendMail(to: addresses(to), cc: addresses(cc), subject: subject, content: body)
        case "com.apple.Notes", "com.apple.finder":
            let selected = live.order.filter {
                guard let node = live.nodes[$0] else { return false }
                return node.selected == true && ["AXRow", "AXCell", "AXIcon"].contains(node.facts.role)
            }
            // Never present a permanent deletion as reversible. Only the bound
            // window and selected object count, not unrelated menu entries.
            let permanent = ["nylig slettet", "recently deleted", "papirkurv", "trash", "permanent",
                             "kan ikke angres", "cannot be undone"]
            guard let window = live.nodes[live.front.window],
                  !permanent.contains(where: Matching.key(window.label).contains),
                  selected.count == 1, let ref = selected.first, let item = live.nodes[ref],
                  !item.protected, item.enabled, !live.hiddenSelectionOrField,
                  let frame = item.facts.frame, frame.usable,
                  window.facts.frame?.intersects(frame) == true, live.within(ref, live.front.window),
                  !Restrictions.sensitive(item.label), !live.restricted, live.dialogs.isEmpty,
                  try sameFacts(ref, item, live),
                  try transport.label(ref, facts: item.facts, dialog: false) == item.label else {
                throw FreeglideError.ambiguous
            }
            object = ref
            operation = app == "com.apple.Notes" ? .deleteNote(item.label) : .trashFile(item.label)
        case Brand.fixtureBundleID:
            let form = try fields(in: live, gate: gate, names: [
                "recipient": ["mottaker"], "amount": ["beløp"], "currency": ["valuta"]
            ])
            guard let recipient = form["recipient"], let raw = form["amount"], let currency = form["currency"],
                  raw.range(of: #"^[0-9]{1,9}([.,][0-9]{1,2})?$"#, options: .regularExpression) != nil,
                  let amount = Decimal(string: raw.replacingOccurrences(of: ",", with: "."),
                                       locale: Locale(identifier: "en_US_POSIX")) else { throw FreeglideError.ambiguous }
            observedValues = [raw]
            operation = .payment(recipient: recipient, amount: amount, currency: currency)
        default: return nil
        }
        guard let value = Consequence(operation, bundleID: app, observedValues: observedValues),
              try transport.front() == live.front else { throw FreeglideError.ambiguous }
        return (value, object)
    }

    private func sameFacts(_ ref: AXHandle, _ node: Node, _ live: Observation) throws -> Bool {
        try transport.facts(ref, pid: live.front.process.pid) == node.facts
    }

    private func fields(in live: Observation, gate: AXDeadline,
                        names: [String: [String]], optional: String? = nil) throws -> [String: String] {
        guard !live.hiddenSelectionOrField, !live.restricted, live.dialogs.isEmpty,
              let window = live.nodes[live.front.window]?.facts.frame else { throw FreeglideError.ambiguous }
        var fields = [String: AXHandle]()
        for ref in live.order {
            guard let node = live.nodes[ref], !node.protected else { throw FreeglideError.protectedField }
            guard !["AXAttachment", "AXToken", "AXTokenField"].contains(node.facts.role) else {
                throw FreeglideError.ambiguous
            }
            guard node.facts.isField else { continue }
            let label = Matching.key(node.label).trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            var name = names.first(where: { $0.value.contains(label) })?.key
            // The editor in Mail is a web page. The text area in it has no name of its own.
            if name == nil, label.isEmpty, names["body"] != nil, node.role == .textArea,
               live.path(to: ref).contains(where: { live.nodes[$0]?.facts.role == "AXWebArea" }) { name = "body" }
            guard let name, fields[name] == nil,
                  node.enabled, let frame = node.facts.frame, window.intersects(frame),
                  node.role == (name == "body" ? .textArea : .textField),
                  live.within(ref, live.front.window) else { throw FreeglideError.ambiguous }
            fields[name] = ref
        }
        guard names.keys.allSatisfy({ fields[$0] != nil || $0 == optional }) else { throw FreeglideError.ambiguous }
        var result = [String: String]()
        for (key, ref) in fields {
            try gate.check()
            guard let node = live.nodes[ref] else { throw FreeglideError.staleTarget }
            let facts = try transport.facts(ref, pid: live.front.process.pid)
            guard facts == node.facts, facts.isField, !facts.protected,
                  try transport.front() == live.front,
                  try transport.label(ref, facts: facts, dialog: false) == node.label
            else { throw FreeglideError.staleTarget }
            if key == "body" { try requirePlainText(ref, pid: live.front.process.pid, gate) }
            let value = try transport.approvalValue(ref, facts: facts)
            // A leftover attachment mark is something that the card would not show.
            guard !value.contains("\u{FFFC}") else { throw FreeglideError.ambiguous }
            result[key] = value
        }
        return result
    }

    private func requirePlainText(_ body: AXHandle, pid: Int32, _ gate: AXDeadline) throws {
        var queue = try transport.visit(body, pid: pid).children
        var seen = 0
        while let ref = queue?.popLast() {
            try gate.check()
            seen += 1
            let item = try transport.visit(ref, pid: pid)
            guard seen <= 1_000, Names.plainText.contains(item.facts.role), let more = item.children else {
                throw FreeglideError.ambiguous
            }
            queue?.append(contentsOf: more)
        }
        guard queue != nil else { throw FreeglideError.ambiguous }
    }

    /// No blind copy field was found in a window that was read in full. That is only proof
    /// together with Mail's own menu, which shows whether the field is turned on.
    private func hidesBcc(_ live: Observation, _ gate: AXDeadline) throws -> Bool {
        guard let bar = live.front.menuBar else { return false }
        func children(_ ref: AXHandle) throws -> [(ref: AXHandle, facts: AXFacts)] {
            try gate.check()
            guard let refs = try transport.visit(ref, pid: live.front.process.pid).children else {
                throw FreeglideError.ambiguous
            }
            return try refs.map { ($0, try transport.facts($0, pid: live.front.process.pid)) }
        }
        func named(_ items: [(ref: AXHandle, facts: AXFacts)], _ names: [String]) throws -> [AXHandle] {
            try items.filter {
                try names.contains(Matching.key(transport.label($0.ref, facts: $0.facts, dialog: false)))
            }.map(\.ref)
        }
        let titles = try named(children(bar), Names.viewMenu)
        guard titles.count == 1 else { return false }
        var found: [AXHandle] = []
        for menu in try children(titles[0]) { found += try named(children(menu.ref), Names.bccItem) }
        guard found.count == 1 else { return false }
        return try transport.menuMark(found[0]).isEmpty
    }
}
