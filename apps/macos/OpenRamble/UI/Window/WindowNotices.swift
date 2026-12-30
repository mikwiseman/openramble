import DictationCore

/// What Ramble's window says by itself. The answer to a click stands over Record for a moment. What
/// went wrong while nobody had the window before them, and what the start of the app found, stands
/// on Home until somebody has read it.
struct WindowNotices: Equatable {
    struct Item: Equatable, Identifiable {
        /// The same sentence said again is another one, and has all of its time.
        let id: Int
        let notice: DictationNotice
        /// Nobody has seen it yet.
        fileprivate(set) var isUnread: Bool
    }

    /// For so long it stands over Record.
    static let lasts: Duration = .seconds(6)

    private var items: [Item] = []
    private var count = 0

    /// `page` is what the person has before them: nil while the window is closed or lies behind
    /// another app.
    mutating func take(_ notice: DictationNotice, on page: WindowPage?) {
        guard let place = notice.topic.page, page?.saysItself(notice.topic) != true else { return }
        let isUnread = page == nil || place == .home
        // VoiceOver has said that it went well, and more is not needed.
        if isUnread, place == .overRecord, notice.kind == .info { return }
        // What went well makes room at once. What went wrong has its time first.
        items.removeAll { $0.notice.message == notice.message || $0.notice.kind == .info && !$0.isUnread }
        count += 1
        items.append(Item(id: count, notice: notice, isUnread: isUnread))
    }

    /// Whoever comes back to another page than Home finds there what they missed.
    func overRecord(on page: WindowPage) -> Item? {
        items.first {
            $0.notice.topic.page == .overRecord && !page.saysItself($0.notice.topic) && !($0.isUnread && page == .home)
        }
    }

    var onHome: Item? { items.first(where: \.isUnread) }

    mutating func end(_ item: Item) { items.removeAll { $0.id == item.id } }

    mutating func windowClosed() {
        items.removeAll { $0.notice.kind == .info && !$0.isUnread }
        for index in items.indices { items[index].isUnread = true }
    }
}

private extension WindowPage {
    /// It has a line of its own for this, beside what was pressed.
    func saysItself(_ topic: NoticeTopic) -> Bool {
        switch topic {
        case .dictionary: self == .dictionary
        case .setting: self == .settings
        default: false
        }
    }
}
