// Probe, not to be merged: what a long List costs on an older macOS.
// swiftc -parse-as-library -swift-version 5 -O [-D FLAG…] list.swift -o list
// ./list <rows> <days> <first|later> [sample]
import AppKit
import QuartzCore
import SwiftUI

struct Item: Identifiable, Equatable {
    let id: UUID
    let text: String
    let time: String
    let place: String
}

struct Part: Identifiable, Equatable {
    let id: Int
    let title: String
    var items: [Item]
}

@MainActor enum Count {
    static var rows = 0, heads = 0, grounds = 0, lines = 0
    static func reset() { rows = 0; heads = 0; grounds = 0; lines = 0 }
    static var said: String { "rows \(rows) headings \(heads) grounds \(grounds) lines \(lines)" }
}

@MainActor @Observable final class Model {
    var parts: [Part] = []
    var runs = false
    var hovered: UUID?
    var chosen: Set<UUID> = []
    @ObservationIgnored var waiting: [Part] = []
}

/// A layer of its own, as the reeds have.
struct Line: NSViewRepresentable {
    final class Surface: NSView {
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            Count.lines += 1
        }
        required init?(coder: NSCoder) { fatalError() }
    }
    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) {}
}

struct Ground: View {
    let id: UUID
    let model: Model
    var body: some View {
        let _ = Count.grounds += 1
        RoundedRectangle(cornerRadius: 10)
            .fill(model.chosen.contains(id) ? Color.gray.opacity(0.3) : model.hovered == id ? Color.gray.opacity(0.1) : .clear)
            .padding(.horizontal, 12)
            .padding(.vertical, 1.5)
    }
}

struct Row: View {
    let item: Item
    let model: Model

    var body: some View {
        let _ = Count.rows += 1
        VStack(alignment: .leading, spacing: 3) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.text).font(.system(size: 14)).lineLimit(1).truncationMode(.tail)
                HStack(alignment: .bottom, spacing: 0) {
                    Text(item.time).fixedSize().frame(minWidth: 64, alignment: .leading)
                    #if !NOLINE
                    Line().frame(width: 60, height: 18)
                    #endif
                    Text(item.place).lineLimit(1).truncationMode(.tail).padding(.leading, 8)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .font(.system(size: 11))
                .frame(height: 18)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 8)
            .padding(.bottom, 7)
            .padding(.horizontal, 8)
            .contentShape(.rect)
            #if !NOHOVER
            .onHover { isOver in if isOver { model.hovered = item.id } else if model.hovered == item.id { model.hovered = nil } }
            #endif
            #if !NOHELP
            .help(item.time)
            #endif
            #if !NOMENU
            .contextMenu {
                Button("Copy") {}
                Button("Pin") {}
                Divider()
                Button("Delete") {}
            }
            #endif
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(item.text)
        }
        #if FIXED
        .frame(height: 57)
        #endif
    }
}

/// Where the letters of a heading stand.
struct Mark: NSViewRepresentable {
    final class Place: NSView {}
    func makeNSView(context: Context) -> Place { Place() }
    func updateNSView(_ view: Place, context: Context) {}
}

let isExact = if #available(macOS 26, *) { true } else { false }
let room: EdgeInsets? = isExact ? EdgeInsets() : nil

struct Heading: View {
    let title: String
    var isFirst = true
    var body: some View {
        let _ = Count.heads += 1
        Text(title).font(.system(size: 11)).textCase(nil).frame(height: 16)
            #if !NOMARK
            .background(Mark())
            #endif
            #if APP
            .padding(.leading, 8).padding(.top, (isFirst ? 8 : 21) - (isExact ? 0 : 4)).padding(.bottom, 2 - (isExact ? 0 : 4))
            #elseif SMALL
            .padding(.leading, 8).padding(.top, isFirst ? 8 : 21).padding(.bottom, 2)
            #else
            .padding(.leading, 10).padding(.top, 8).padding(.bottom, 2)
            #endif
            .accessibilityAddTraits(.isHeader)
    }
}

struct Rows: View {
    let model: Model

    @ViewBuilder var body: some View {
        if model.runs { Text("Running").frame(height: 50).listRowSeparator(.hidden) }
        #if FLATSWITCH
        ForEach(lines) { line in
            switch line {
            case let .heading(_, title): Heading(title: title).selectionDisabled().listRowSeparator(.hidden)
            case let .item(item): row(item)
            }
        }
        #elseif FLAT
        // One run of rows, the headings among them. Each is one view, whatever it holds.
        #if ONCE
        let first = model.parts.first.map { Entry.ID.heading($0.id) }
        #endif
        ForEach(lines) { line in
            #if ONCE
            let isFirst = line.id == first
            #else
            let isFirst = line.id == .heading(model.parts[0].id)
            #endif
            LineRow(line: line, model: model, isFirst: isFirst)
                .tag(line.tag)
                .selectionDisabled(line.isHeading)
                #if APP
                .listRowInsets(line.isHeading ? room : nil)
                #elseif !NOROOM
                .listRowInsets(line.isHeading ? EdgeInsets() : nil)
                #endif
                .listRowSeparator(.hidden)
                .listRowBackground(LineGround(line: line, model: model))
        }
        #elseif NOSECTION
        ForEach(model.parts.flatMap(\.items)) { item in row(item) }
        #else
        ForEach(model.parts) { part in
            Section {
                ForEach(part.items) { item in row(item) }
            } header: {
                Heading(title: part.title)
            }
        }
        #endif
    }

    private var lines: [Entry] { model.parts.flatMap { part in [Entry.heading(part.id, part.title)] + part.items.map(Entry.item) } }

    private func row(_ item: Item) -> some View {
        Row(item: item, model: model)
            #if !NOTAG
            .tag(item.id)
            #endif
            #if !NOSEPARATOR
            .listRowSeparator(.hidden)
            #endif
            #if !NOGROUND
            .listRowBackground(Ground(id: item.id, model: model))
            #endif
    }
}

enum Entry: Identifiable {
    enum ID: Hashable { case heading(Int), item(UUID) }
    case heading(Int, String)
    case item(Item)
    static let none = UUID()

    var id: ID {
        switch self {
        case let .heading(id, _): .heading(id)
        case let .item(item): .item(item.id)
        }
    }
    var tag: UUID { if case let .item(item) = self { item.id } else { Self.none } }
    var isHeading: Bool { if case .heading = self { true } else { false } }
}

struct LineRow: View {
    let line: Entry
    let model: Model
    var isFirst = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch line {
            case let .heading(_, title): Heading(title: title, isFirst: isFirst)
            case let .item(item): Row(item: item, model: model)
            }
        }
    }
}

struct LineGround: View {
    let line: Entry
    let model: Model
    var body: some View {
        if case let .item(item) = line { Ground(id: item.id, model: model) } else { Color.clear }
    }
}

struct Whole: View {
    @Bindable var model: Model

    var body: some View {
        HStack(spacing: 0) {
            ScrollViewReader { reader in
                List(selection: $model.chosen) { Rows(model: model) }.modifier(Dress(model: model))
            }
            .frame(width: 288)
            Text("Page").frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { if !model.waiting.isEmpty { model.parts = model.waiting } }
    }
}

/// As the app tends the table when a part comes or goes.
struct Tends: NSViewRepresentable {
    let parts: [Int]
    func makeNSView(context: Context) -> Tender { Tender() }
    func updateNSView(_ view: Tender, context: Context) {
        guard view.parts != parts else { return }
        view.parts = parts
        view.tend()
    }

    final class Tender: NSView {
        static var log: [String] = []
        var parts: [Int]?
        var turn = 0

        /// How the table is asked, chosen as the program runs.
        static var way = "none"

        func tend() {
            turn += 1
            let mine = turn
            func then(_ wait: Double, _ act: @escaping (NSTableView) -> Void) {
                DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                    guard let self, self.turn == mine, let table = self.table else { return }
                    act(table)
                    Self.log.append("\(wait) s: \(table.numberOfRows) rows, first \(table.rect(ofRow: 0).height)")
                }
            }
            func ask(_ table: NSTableView, _ rows: Range<Int>) {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0
                    table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: rows))
                }
            }
            func sight(_ table: NSTableView) -> Range<Int> { Range(table.rows(in: table.visibleRect)) ?? 0..<0 }
            let place = self.table.map { "\($0.numberOfRows) rows at \($0.visibleRect.minY)" } ?? "no table"
            Self.log.append("update: \(place)")
            let atTop = self.table.map { $0.numberOfRows > 0 && ($0.enclosingScrollView?.contentView.bounds.minY ?? 1) <= 0.5 } ?? false
            switch Self.way {
            case "app": then(0) { table in
                if atTop, let list = table.enclosingScrollView, list.contentView.bounds.minY > 0.5 {
                    list.contentView.scroll(to: .zero)
                    list.reflectScrolledClipView(list.contentView)
                }
                ask(table, sight(table))
            }
            case "sight": then(0) { ask($0, sight($0)) }; then(0.1) { ask($0, sight($0)) }
            case "from the top": then(0) { ask($0, 0..<sight($0).upperBound) }; then(0.1) { ask($0, 0..<sight($0).upperBound) }
            case "made": then(0.1) { _ = $0.view(atColumn: 0, row: 0, makeIfNecessary: true); $0.layoutSubtreeIfNeeded(); ask($0, 0..<sight($0).upperBound) }
            case "reload": then(0.1) { $0.reloadData(forRowIndexes: [0], columnIndexes: [0]); ask($0, 0..<sight($0).upperBound) }
            case "scroll": then(0.1) { $0.scroll(NSPoint(x: 0, y: -200)); ask($0, 0..<sight($0).upperBound) }
            case "alone": then(0.1) { ask($0, 0..<1) }
            default: break
            }
        }

        var table: NSTableView? {
            var ancestor = superview
            while let view = ancestor {
                if let table = Probe.tables(in: view).first { return table }
                ancestor = view.superview
            }
            return nil
        }
    }
}

struct Dress: ViewModifier {
    let model: Model
    func body(content: Content) -> some View {
        content
            #if PLAIN
            .listStyle(.plain)
            #elseif INSET
            .listStyle(.inset)
            #else
            .listStyle(.sidebar)
            #endif
            .scrollContentBackground(.hidden)
            #if !NOMINIMUM
            .environment(\.defaultMinListRowHeight, 10)
            #endif
            #if APP
            .transformEnvironment(\.sidebarRowSize) { if isExact { $0 = .small } }
            #elseif SMALL && !NOSIZE
            .environment(\.sidebarRowSize, .small)
            #endif
            .background(Tends(parts: (model.runs ? [-9] : []) + model.parts.map(\.id)))
            .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: 88).allowsHitTesting(false) }
    }
}

@MainActor final class BusyClock {
    private(set) var total = 0.0
    private var woke: CFTimeInterval? = CACurrentMediaTime()

    init() {
        // The turn after a change comes before the first wait.
        observe([.entry, .afterWaiting], .min) { if $0.woke == nil { $0.woke = CACurrentMediaTime() } }
        observe([.beforeWaiting, .exit], .max) { clock in
            guard let woke = clock.woke else { return }
            clock.woke = nil
            clock.total += CACurrentMediaTime() - woke
        }
    }

    private func observe(_ moment: CFRunLoopActivity, _ order: CFIndex, _ note: @escaping @MainActor (BusyClock) -> Void) {
        let observer = CFRunLoopObserverCreateWithHandler(nil, moment.rawValue, true, order) { [unowned self] _, _ in
            MainActor.assumeIsolated { note(self) }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    /// Milliseconds of work on the main thread, from now until it is quiet.
    func work(_ act: () -> Void) -> Double {
        let start = CACurrentMediaTime()
        act()
        let own = CACurrentMediaTime() - start
        woke = nil
        total = 0
        var calm = 0
        while calm < 4, CACurrentMediaTime() - start < 90 {
            let before = total
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
            calm = total - before < 0.004 ? calm + 1 : 0
        }
        return (own + total) * 1_000
    }
}

@main @MainActor enum Probe {
    static func parts(_ rows: Int, _ days: Int) -> [Part] {
        let each = max(1, rows / days)
        return (0..<days).map { day in
            Part(id: day, title: "Day \(day)", items: (0..<each).map { index in
                Item(id: UUID(), text: "What was said \(day) \(index), and a few more words of it", time: "\(index % 24):15", place: "Notes")
            })
        }
    }

    static func main() {
        let words = CommandLine.arguments
        if words[1] == "heights" { return heights() }
        let rows = Int(words[1])!, days = Int(words[2])!, isLater = words[3] == "later"
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let clock = BusyClock()

        // What the first window of a program costs whatever is in it.
        let warm = open(Model())
        _ = clock.work { warm.layoutIfNeeded() }

        var sample: Process?
        if words.count > 4 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
            process.arguments = ["\(getpid())", "6", "-mayDie", "-file", words[4]]
            try? process.run()
            sample = process
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.5))
        }

        let model = Model(), all = parts(rows, days)
        if isLater { model.waiting = all } else { model.parts = all }
        Count.reset()
        var window: NSWindow!
        let opening = clock.work { window = open(model) }
        var line = String(format: "open %6.0f ms (%@)", opening, Count.said)

        func then(_ name: String, _ act: () -> Void) {
            Count.reset()
            let time = clock.work(act)
            line += String(format: " | %@ %.0f ms (%d rows)", name, time, Count.rows)
        }
        then("one more") { model.parts[0].items.insert(Item(id: UUID(), text: "New", time: "1:15", place: "Notes"), at: 0) }
        then("choose") { model.chosen = [model.parts[0].items[1].id] }
        then("a few only") { model.parts = Array(all.prefix(1)) }
        then("all again") { model.parts = all }
        then("a day more") { model.parts.insert(Part(id: -1, title: "New", items: [Item(id: UUID(), text: "New", time: "1:15", place: "Notes")]), at: 0) }
        if let table = tables(in: window.contentView).first {
            let size = NSNumber(value: table.effectiveRowSizeStyle.rawValue)
            line += "\n  size \(size) rows " + (0..<min(9, table.numberOfRows)).map { row in
                let rect = table.rect(ofRow: row)
                return "\(rect.minY)+\(rect.height)"
            }.joined(separator: " ")
            line += "\n  letters " + marks(in: table).map { $0.convert($0.bounds, to: table) }.sorted { $0.minY < $1.minY }
                .map { "x \($0.minX) y \($0.minY) to \($0.maxY)" }.joined(separator: ", ") + "\n "
            window.makeFirstResponder(table)
            func select(_ row: Int) { table.selectRowIndexes([row], byExtendingSelection: false); RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1)) }
            var first = 0
            while first < 6, table.delegate?.tableView?(table, shouldSelectRow: first) == false { first += 1 }
            select(1)
            var path = [table.selectedRow]
            for _ in 0..<4 {
                let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{F701}", charactersIgnoringModifiers: "\u{F701}", isARepeat: false, keyCode: 125)!
                table.keyDown(with: key)
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
                path.append(table.selectedRow)
            }
            line += " | table \(type(of: table)) \(table.numberOfRows) rows, heights \((0..<min(6, table.numberOfRows)).map { Int(table.rect(ofRow: $0).height) }), down \(path)"
            if rows < 2_000 {
                table.selectAll(nil)
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
                line += ", all \(model.chosen.count) of \(model.parts.flatMap(\.items).count) none \(model.chosen.contains(Entry.none))"
            }
        }
        print("rows \(rows) days \(days) \(words[3]): \(line)")
        fflush(stdout)
        sample?.waitUntilExit()
        withExtendedLifetime((window, warm)) {}
        exit(0)
    }

    /// The heights of a list that gets a part while it stands, against one that opens so.
    static func heights() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        func wait(_ time: Double) { RunLoop.main.run(until: Date(timeIntervalSinceNow: time)) }
        func seen(_ window: NSWindow) -> [Int] {
            let table = tables(in: window.contentView).first!
            return (0..<table.numberOfRows).map { Int(table.rect(ofRow: $0).height.rounded()) }
        }
        let all = parts(12, 4), one = Part(id: 9, title: "Today", items: [all[3].items[0]])
        let pinned = [Part(id: 8, title: "Pinned", items: [all[0].items[1]]), Part(id: 0, title: "Day 0", items: [all[0].items[0], all[0].items[2]])]
        let long = Self.parts(60, 4), older = Array(long.dropFirst()), few = [Part(id: 2, title: "Day 2", items: Array(long[2].items.prefix(3)))]
        var fuller = all[0]; fuller.items.insert(one.items[0], at: 0)
        let cases: [(String, [Part], [Part], Double, Bool)] = [
            ("a new day", [all[0]], [one, all[0]], 0, false),
            ("a new day, long list", older, long, 0, false),
            ("one more of the day", [all[0]], [fuller], 0, false),
            ("a pin", [all[0]], pinned, 0, false),
            ("unpin", pinned, [all[0]], 0, false),
            ("few to all", few, long, 0, false),
            ("a recording runs", older, older, 0, true),
            ("a new day, scrolled 5", older, long, 5, false),
            ("a new day, scrolled 700", older, long, 700, false),
        ]
        for (what, from, to, scrolled, runs) in cases {
            for way in ["none", "app"] {
                Tends.Tender.way = way
                let model = Model(); model.parts = from
                let window = open(model); wait(0.9)
                let table = tables(in: window.contentView).first!, clip = table.enclosingScrollView!.contentView
                if scrolled > 0 { clip.scroll(to: NSPoint(x: 0, y: scrolled)); table.enclosingScrollView!.reflectScrolledClipView(clip); wait(0.3) }
                Tends.Tender.log = []
                var past = "", steps: [String] = []
                let start = CACurrentMediaTime()
                model.parts = to
                model.runs = runs
                while CACurrentMediaTime() - start < 0.7 {
                    let now = "\(table.numberOfRows) rows at \(clip.bounds.minY) from \(table.rows(in: table.visibleRect).location)"
                    if now != past { steps.append("\(Int((CACurrentMediaTime() - start) * 1_000)) ms \(now)"); past = now }
                    wait(0.004)
                }
                print("\(what), \(way): \(steps.joined(separator: " > ")) heights \(seen(window).prefix(6)) | \(Tends.Tender.log.joined(separator: "; "))")
                window.close()
            }
        }
        fflush(stdout)
        exit(0)
    }

    /// What the table itself knows of its first row.
    static func told(_ table: NSTableView) -> String {
        let cell = table.view(atColumn: 0, row: 0, makeIfNecessary: false), row = table.rowView(atRow: 0, makeIfNecessary: false)
        let clip = table.enclosingScrollView?.contentView
        return "automatic \(table.usesAutomaticRowHeights) least \(table.rowHeight) gap \(table.intercellSpacing.height) delegate \(table.delegate?.tableView?(table, heightOfRow: 0) ?? -1)"
            + " row \(row?.frame.debugDescription ?? "none") cell \(cell?.frame.debugDescription ?? "none") fits \(cell?.fittingSize.height ?? -1)"
            + " inside \(cell?.subviews.map { "\(type(of: $0)) \($0.frame.height) fits \($0.fittingSize.height) own \($0.intrinsicContentSize.height)" } ?? [])"
            + " clip \(clip?.bounds.minY ?? -1) insets \(table.enclosingScrollView?.contentInsets.top ?? -1) table y \(table.frame.minY)"
            + " all \((0..<table.numberOfRows).map { table.rect(ofRow: $0).minY })"
    }

    static func tables(in view: NSView?) -> [NSTableView] {
        guard let view else { return [] }
        return ((view as? NSTableView).map { [$0] } ?? []) + view.subviews.flatMap { tables(in: $0) }
    }

    static func marks(in view: NSView) -> [Mark.Place] {
        ((view as? Mark.Place).map { [$0] } ?? []) + view.subviews.flatMap { marks(in: $0) }
    }

    static func open(_ model: Model) -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: Whole(model: model)))
        window.isReleasedWhenClosed = false
        window.styleMask = [.titled, .resizable]
        window.setContentSize(NSSize(width: 1_000, height: 660))
        window.setFrameOrigin(NSPoint(x: 0, y: 0))
        window.orderFrontRegardless()
        window.layoutIfNeeded()
        return window
    }
}
