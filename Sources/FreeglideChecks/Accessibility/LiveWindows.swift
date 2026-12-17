import ApplicationServices
import Foundation

/// Windows with the structure, size and faults that were measured in real apps.
extension LiveState {
    static let frame = CGRect(x: 100, y: 80, width: 1_000, height: 700)

    private mutating func start(_ app: String, _ title: String) -> Int {
        process = .init(42, 500, app)
        return add(Element("AXWindow", title, Self.frame, subrole: "AXStandardWindow"))
    }

    private static func rect(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> CGRect {
        CGRect(x: frame.minX + x, y: frame.minY + y, width: width, height: height)
    }

    /// The toolbar in Finder and Calculator answers -25200 for the subrole of some groups.
    private mutating func toolbar(_ names: [String], in window: Int) {
        let bar = add(Element("AXToolbar", "", Self.rect(0, 0, 1_000, 50)), to: window)
        for (index, name) in names.enumerated() {
            let frame = Self.rect(20 + Double(index) * 90, 10, 80, 30)
            var group = Element("AXGroup", "", frame)
            group.errors = [kAXSubroleAttribute: .failure]
            let parent = add(group, to: bar)
            var button = Element("AXButton", "", frame)
            button.about = name
            button.errors = [kAXTitleAttribute: .failure, kAXSubroleAttribute: .failure]
            add(button, to: parent)
        }
    }

    private mutating func scrollBar(_ frame: CGRect, in area: Int) {
        var bar = Element("AXScrollBar", "", frame)
        bar.number = 0
        let id = add(bar, to: area)
        items[area]?.vertical = id
    }

    /// Finder: sidebar, a divider of width 0 and a list where only some rows are in view.
    /// The same cells are listed under both rows and columns.
    mutating func finder(files: Int = 120) {
        let window = start("com.apple.finder", "Dokumenter")
        toolbar(["Tilbake", "Frem", "Del"], in: window)
        let split = add(Element("AXSplitGroup", "", Self.rect(0, 50, 1_000, 650)), to: window)
        let sidebar = add(Element("AXScrollArea", "", Self.rect(0, 50, 200, 650)), to: split)
        let outline = add(Element("AXOutline", "", Self.rect(0, 50, 200, 800)), to: sidebar)
        for index in 0..<20 {
            let frame = Self.rect(0, 50 + Double(index) * 28, 200, 28)
            let row = add(Element("AXRow", "", frame, subrole: "AXOutlineRow"), to: outline)
            let cell = add(Element("AXCell", "", frame), to: row)
            add(Element("AXImage", "", Self.rect(4, 54 + Double(index) * 28, 16, 16)), to: cell)
            add(Element("AXStaticText", "", frame), to: cell)
        }
        add(Element("AXSplitter", "", Self.rect(200, 50, 0, 650)), to: split)
        let area = add(Element("AXScrollArea", "", Self.rect(201, 50, 799, 650)), to: split)
        let list = add(Element("AXOutline", "", Self.rect(201, 50, 799, Double(files) * 24)), to: area)
        var rows: [Int] = [], cells: [[Int]] = [[], [], [], []]
        for index in 0..<files {
            let y = 50 + Double(index) * 24
            var item = Element("AXRow", "Fil \(index).txt", Self.rect(201, y, 799, 24), subrole: "AXOutlineRow")
            item.selected = index == 3
            let row = add(item, to: list)
            rows.append(row)
            for column in cells.indices {
                let frame = Self.rect(201 + Double(column) * 200, y, 199, 24)
                let cell = add(Element("AXCell", "", frame), to: row)
                cells[column].append(cell)
                var name = Element(column == 0 ? "AXTextField" : "AXStaticText", "", frame)
                name.value = "Fil \(index).txt"
                add(name, to: cell)
            }
        }
        for column in cells {
            let id = add(Element("AXColumn", "", Self.rect(201, 50, 199, 2_000)), to: list)
            items[id]?.children = column
        }
        items[list]?.rows = rows
        items[list]?.visibleRows = Array(rows.prefix(27))
        scrollBar(Self.rect(985, 50, 15, 650), in: area)
        focus = list
    }

    /// Calculator: names are in the description, and the focus is outside the window's own tree.
    mutating func calculator() {
        let window = start("com.apple.calculator", "Kalkulator")
        toolbar(["Vis sidekolonne", "Modus"], in: window)
        let display = add(Element("AXScrollArea", "", Self.rect(0, 50, 400, 80)), to: window)
        var text = Element("AXStaticText", "", Self.rect(10, 60, 380, 60))
        text.value = "0"
        add(text, to: display)
        for (index, name) in ["1", "2", "3", "Pluss", "Er lik", "Slett alt"].enumerated() {
            let frame = Self.rect(Double(index % 3) * 70, 150 + Double(index / 3) * 70, 60, 60)
            var button = Element("AXButton", "", frame)
            button.about = name
            add(button, to: window)
        }
        focus = add(Element("AXGroup", "", Self.rect(0, 0, 400, 500)))
    }

    /// TextEdit: the description of the text area answers -25200.
    mutating func textEdit() {
        let window = start("com.apple.TextEdit", "Uten navn")
        let area = add(Element("AXScrollArea", "", Self.rect(0, 30, 1_000, 670)), to: window)
        var text = Element("AXTextArea", "", Self.rect(0, 30, 985, 3_000))
        text.value = "Hei"
        text.errors = [kAXDescriptionAttribute: .failure]
        focus = add(text, to: area)
        scrollBar(Self.rect(985, 30, 15, 670), in: area)
    }

    /// A page in WebKit: deep groups, empty frames, most of the page below the fold, and
    /// fields without any subrole. Chromium nests deeper and has no scroll area of its own.
    mutating func page(links: Int = 400, nesting: Int = 8, app: String = "com.apple.Safari") {
        let window = start(app, "(2) Nyheter")
        toolbar(["Tilbake", "Frem", "Last inn"], in: window)
        let area = add(Element("AXScrollArea", "", Self.rect(0, 50, 1_000, 650)), to: window)
        var web = Element("AXWebArea", "Nyheter", Self.rect(0, 50, 985, Double(links) * 30 + 200))
        web.document = 1
        var parent = add(web, to: area)
        focus = parent
        for level in 0..<nesting {
            // Every other group has no size of its own, only children that do.
            let size = level.isMultiple(of: 2) ? Self.rect(0, 50, 985, 0) : Self.rect(0, 50, 985, 12_000)
            parent = add(Element("AXGroup", "", size), to: parent)
        }
        add(Element("AXTextField", "Navn", Self.rect(20, 60, 300, 24)), to: parent)
        add(Element("AXButton", "Meld deg på", Self.rect(340, 60, 120, 24)), to: parent)
        var clock = Element("AXStaticText", "", Self.rect(600, 60, 80, 24))
        clock.value = "12:00:01"
        add(clock, to: parent)
        var section = parent
        for index in 0..<links {
            let frame = Self.rect(20, 120 + Double(index) * 30, 400, 24)
            if index.isMultiple(of: 25) {
                section = add(Element("AXGroup", "", Self.rect(0, 120 + Double(index) * 30, 985, 750)), to: parent)
            }
            let item = add(Element("AXGroup", "", frame), to: section)
            let link = add(Element("AXLink", "Sak \(index)", frame), to: item)
            add(Element("AXStaticText", "", frame), to: link)
        }
        scrollBar(Self.rect(985, 50, 15, 650), in: area)
    }

    /// Mail: recipients are attachments in the address fields, the body is a web page, and
    /// the blind copy field is hidden. The menus are closed, so they have no size.
    mutating func mail() {
        let window = start("com.apple.mail", "Møte")
        toolbar(["Send", "Legg ved"], in: window)
        for (index, name) in ["Til:", "Kopi:", "Emne:"].enumerated() {
            var field = Element("AXTextField", name, Self.rect(80, 60 + Double(index) * 30, 900, 24))
            field.value = ["\u{FFFC}\u{FFFC}", "", "Møte"][index]
            let id = add(field, to: window)
            guard index == 0 else { continue }
            for name in ["kari@example.com", "ola@example.com"] {
                var token = Element("AXTextField", "", Self.rect(80, 60, 100, 20), subrole: "AXTextAttachment")
                token.value = name
                add(token, to: id)
            }
        }
        add(Element("AXPopUpButton", "Fra:", Self.rect(80, 150, 300, 24)), to: window)
        let area = add(Element("AXScrollArea", "", Self.rect(0, 180, 1_000, 520)), to: window)
        let web = add(Element("AXWebArea", "", Self.rect(0, 180, 1_000, 520)), to: area)
        var body = Element("AXTextArea", "", Self.rect(0, 180, 1_000, 520))
        body.value = "Vi ses klokka ti."
        focus = add(body, to: web)
        add(Element("AXStaticText", "", Self.rect(0, 180, 200, 20)), to: focus)
        menus([("Arkiv", ["Nytt vindu", "Lagre"]), ("Vis", ["Kopiadressefelt", "Blindkopiadressefelt"])])
    }

    /// A dialog with a title and a message, attached to the window.
    mutating func sheet(_ title: String, _ text: String) {
        let sheet = add(Element("AXSheet", title, CGRect(x: 300, y: 200, width: 400, height: 200)), to: 1)
        add(Element("AXStaticText", text, CGRect(x: 310, y: 210, width: 300, height: 20)), to: sheet)
    }

    /// A menu bar whose menus are closed. macOS still lists their items, with a size of 0.
    mutating func menus(_ titles: [(String, [String])]) {
        let top = add(Element("AXMenuBar", "", CGRect(x: 0, y: 0, width: 1_500, height: 24)))
        for (index, (title, names)) in titles.enumerated() {
            let frame = CGRect(x: 50 + index * 60, y: 0, width: 55, height: 24)
            let item = add(Element("AXMenuBarItem", title, frame), to: top)
            let menu = add(Element("AXMenu", "", .zero), to: item)
            for name in names { add(Element("AXMenuItem", name, .zero), to: menu) }
        }
        bar = top
    }
}
