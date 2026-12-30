One window: everything that was said on the left, one page beside it, and Record at the foot of the list.

- **On the Mac** the list stands on glass that shows what lies behind the window. The page shows it too, and its groups lie on that as panes of light paper. Only a page of long text (a dictation, a recording, words as they are said, the game) is `sheet`, solid, from edge to edge. A hairline parts list and page.
- **The dock** is one bar of glass at the foot of a page, 52 high and 520 wide: the sound, the main button, the three dots. The words go away as they come near to it. Everything that can be done with a page is in it and nowhere else, and a button has the same place on every page.
- **One middle.** The words of every page stand in the middle of it, no wider than 748 and aligned at their start. Where the list is away, Record lies at the end of the dock, and both together are as wide as the words. The dock, Record and the bar of a recording that runs have the same middle, and all of them stand on one line, 12 over the edge of the window, as Record stands 12 from its side.
- **Elsewhere** the window is `ground` with one `sheet` on it, 8 from the edge, with corners of 20, until each platform is next worked on. There is one sheet and never a second one on it.
- No cards in cards and no panels.
- On a page the words are above and the voice is below. What is read comes first.
- A page has a title or a sentence, not both. It is read no wider than 860.
- Under 860 the list lies over the page. Under it nothing else changes its place. On the Mac it is a pane of dense glass then, with corners of 20.
- **The first run** has no list. It and every page that is not paper stand on the Mac's own material for a window (`StageGround`), not on glass. No strip of paper lies there: words that scroll fade under the title and over Record by a mask, and on Home they end.
- **A page that was opened from another one** has a round button of glass with an arrow back before its title, as the Mac's own apps do. The pointer and VoiceOver say where it leads: "Settings", "Home".
- On the Mac ⌃⌘S hides the list and brings it back, as the button at the top does.
- The strip at the top belongs to the window's own buttons. Nothing to press stands there.
- Nothing opens a second window. What needs a moment alone (teaching a voice, the year, the guide) is a page with a way back.

## In code

| Where | Name | File |
| --- | --- | --- |
| Windows, Linux | `theWindow` | `apps/desktop/ui/window/frame.js` |
| Windows, Linux, where it is | `go`, `leave`, `shape` | `apps/desktop/ui/window/place.mjs` |
| Mac | `RambleWindow` | `apps/macos/OpenRamble/UI/Window/RambleWindow.swift` |
| Mac, where it is | `WindowPage` | `apps/macos/OpenRamble/UI/Window/WindowPage.swift` |
| Mac, a page | `PageScroll`, `Pane`, `DeskFade`, `PageWithFoot`, `PageTitle`, `OpenedTitle` | `apps/macos/OpenRamble/UI/Window/WindowControls.swift` |
| Mac, what floats, and the grounds | `floats`, `Dock`, `FloatingGroup`, `SidebarGround`, `StageGround` | `apps/macos/OpenRamble/UI/Floating.swift` |
| Mac, one thing at a time | `CalmStage`, `StageFoot`, `StageButton` | `apps/macos/OpenRamble/UI/Window/CalmStage.swift` |
| iPhone | `RootView` | `apps/ios/OpenRamble/UI/RootView.swift` |
