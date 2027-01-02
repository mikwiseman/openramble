import AppKit
import VoicesMac

@MainActor
final class Delegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var shell: Shell?
    private var window: NSWindow?
    private let menu = ShareMenu()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let isRussian = Bundle.main.preferredLocalizations.first == "ru" || Locale.preferredLanguages.first?.hasPrefix("ru") == true
        let say = { (english: String, russian: String) in isRussian ? russian : english }
        // Only the two rounds with their own papers and camera entitlement get an eye.
        let talk = Bundle.main.object(forInfoDictionaryKey: "TalkRound") as? Bool == true
        let whisper = Bundle.main.object(forInfoDictionaryKey: "WhisperRound") as? Bool == true
        let title = talk ? "Talk Round" : whisper ? "Whisper Round" : say("Voices for Ramble", "Голоса для Ramble")
        NSApp.mainMenu = Self.menus(title, say)

        let pages = Bundle.main.resourceURL!.appending(path: "pages")
        let eye = talk || whisper ? MacEye(bitRate: talk ? 1_900_000 : 2_500_000) : nil
        let shell = Shell(pages: pages, ear: MacEar(usesThree: !talk), eye: eye, talk: talk) { [menu] file, words, view in
            await menu.give(file, saveWords: words, in: view)
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1_000, height: 760), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = title
        window.contentMinSize = NSSize(width: 420, height: 560)
        window.contentView = shell.view
        window.isReleasedWhenClosed = false
        window.center()
        window.setFrameAutosaveName("voices")
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(shell.view)
        (self.shell, self.window) = (shell, window)
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        shell?.hush()
        shell?.forget()
    }

    private static func menus(_ title: String, _ say: (String, String) -> String) -> NSMenu {
        let bar = NSMenu()
        func add(_ name: String, _ items: [(String, Selector, String)]) {
            let menu = NSMenu(title: name)
            for (words, does, key) in items { menu.addItem(withTitle: words, action: does, keyEquivalent: key) }
            let item = NSMenuItem()
            item.submenu = menu
            bar.addItem(item)
        }
        add(title, [
            (say("Hide", "Скрыть"), #selector(NSApplication.hide(_:)), "h"),
            (say("Quit", "Завершить"), #selector(NSApplication.terminate(_:)), "q"),
        ])
        add(say("Edit", "Правка"), [
            (say("Undo", "Отменить"), Selector(("undo:")), "z"), (say("Cut", "Вырезать"), #selector(NSText.cut(_:)), "x"),
            (say("Copy", "Скопировать"), #selector(NSText.copy(_:)), "c"), (say("Paste", "Вставить"), #selector(NSText.paste(_:)), "v"),
            (say("Select All", "Выбрать все"), #selector(NSText.selectAll(_:)), "a"),
        ])
        add(say("Window", "Окно"), [
            (say("Minimize", "Свернуть"), #selector(NSWindow.performMiniaturize(_:)), "m"), (say("Close", "Закрыть"), #selector(NSWindow.performClose(_:)), "w"),
        ])
        return bar
    }
}

let app = NSApplication.shared
let delegate = Delegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
