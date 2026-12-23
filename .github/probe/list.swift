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

struct Heading: View {
    let title: String
    var body: some View {
        let _ = Count.heads += 1
        Text(title).font(.system(size: 11)).textCase(nil)
            .padding(.leading, 10).padding(.top, 8).padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }
}

struct Rows: View {
    let model: Model

    var body: some View {
        #if FLAT
        // One run of rows, the headings among them.
        ForEach(model.parts.flatMap { part in [Entry.heading(part.id, part.title)] + part.items.map(Entry.item) }) { entry in
            EntryRow(entry: entry, model: model)
                .selectionDisabled(entry.isHeading)
                .listRowSeparator(.hidden)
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

#if FLAT
enum Entry: Identifiable {
    case heading(Int, String)
    case item(Item)
    var id: AnyHashable {
        switch self {
        case let .heading(id, _): AnyHashable(id)
        case let .item(item): AnyHashable(item.id)
        }
    }
    var isHeading: Bool { if case .heading = self { true } else { false } }
}

struct EntryRow: View {
    let entry: Entry
    let model: Model
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch entry {
            case let .heading(_, title): Heading(title: title)
            case let .item(item): Row(item: item, model: model).background(Ground(id: item.id, model: model))
            }
        }
    }
}
#endif

struct Whole: View {
    @Bindable var model: Model

    var body: some View {
        HStack(spacing: 0) {
            ScrollViewReader { reader in
                #if FLAT
                List { Rows(model: model) }.modifier(Dress(model: model))
                #else
                List(selection: $model.chosen) { Rows(model: model) }.modifier(Dress(model: model))
                #endif
            }
            .frame(width: 288)
            Text("Page").frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { if !model.waiting.isEmpty { model.parts = model.waiting } }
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
        print("rows \(rows) days \(days) \(words[3]): \(line)")
        fflush(stdout)
        sample?.waitUntilExit()
        withExtendedLifetime((window, warm)) {}
        exit(0)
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
