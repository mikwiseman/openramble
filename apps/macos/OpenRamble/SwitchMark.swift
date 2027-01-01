enum MainSwitch: CaseIterable, Identifiable, Sendable {
    case onlyMe, lips

    var id: Self { self }
}

/// One answer for the menu, the listening window, Home and Settings. Only capability
/// determines which rows exist. The other facts change their line or their next click.
struct SwitchMark: Equatable, Sendable {
    enum Voice: CaseIterable, Sendable { case unknown, known, unreadable }
    enum Camera: CaseIterable, Sendable { case ready, ask, refused, unavailable }
    enum Files: Equatable, Sendable {
        case ready, missing(Int64), coming(Int), checking
    }
    enum Line: Equatable, Sendable {
        case purpose, addVoice, again, together, download(Int64), downloading(Int), checking
        case camera, blocked, noCamera, missedCamera, late, next, after, unavailable
    }
    enum Click: Equatable, Sendable { case on, off, teach, download, allow, help, cancel, none }

    let one: MainSwitch
    let line: Line
    let click: Click
    var isOn: Bool { click == .off }

    /// A spoken confirmation has no second line.
    init(one: MainSwitch, isOn: Bool) {
        self.init(one, .purpose, isOn ? .off : .on)
    }

    private init(_ one: MainSwitch, _ line: Line, _ click: Click) {
        self.one = one
        self.line = line
        self.click = click
    }

    struct Facts {
        var supported = MainSwitch.allCases
        var voice = Voice.known
        var onlyMe = true
        /// The person's choice survives switching to everyone.
        var lips = false
        var voiceFiles = Files.ready
        var lipFiles = Files.ready
        var camera = Camera.ready
        var next = false
        var missedCamera = false
        var late = false
        var waiting: MainSwitch?

        var marks: [SwitchMark] { supported.map(mark) }

        func mark(_ one: MainSwitch) -> SwitchMark {
            guard supported.contains(one) else { return SwitchMark(one, .unavailable, .none) }
            func row(_ line: Line, _ click: Click) -> SwitchMark {
                guard waiting == one else { return SwitchMark(one, line, click) }
                return SwitchMark(one, .after, click == .off ? .off : .cancel)
            }
            guard voice != .unreadable else { return row(.again, .teach) }
            if one == .onlyMe || voice == .known {
                switch voiceFiles {
                case .ready: break
                case let .missing(bytes): return row(.download(bytes), .teach)
                case let .coming(percent): return row(.downloading(percent), .teach)
                case .checking: return row(.checking, .teach)
                }
            }
            if one == .onlyMe {
                guard voice == .known else { return row(.addVoice, .teach) }
                return row(.purpose, onlyMe ? .off : .on)
            }
            let rests = voice == .known && !onlyMe
            let turn: Click = lips && !rests ? .off : .on
            switch lipFiles {
            case let .missing(bytes): return row(.download(bytes), .download)
            case let .coming(percent): return row(.downloading(percent), turn)
            case .checking: return row(.checking, turn)
            case .ready: break
            }
            switch camera {
            case .ask: return row(.camera, .allow)
            case .refused: return row(.blocked, turn == .off ? .off : .help)
            case .unavailable: return row(.noCamera, turn)
            case .ready: break
            }
            if rests { return row(.together, .on) }
            if lips && next { return row(.next, .off) }
            if lips && missedCamera { return row(.missedCamera, .off) }
            if lips && late { return row(.late, .off) }
            return row(.purpose, turn)
        }
    }
}
