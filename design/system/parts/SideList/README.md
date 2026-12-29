The list on the left holds the search, three places, and everything that was ever said, the newest first.

- **A row goes somewhere.** One click opens it on the page beside the list. On the Mac the chosen row is a quiet block (`RowBlock`), without a card and without a shadow. Elsewhere it is raised, white on the ground.
- A row is two lines: the words, and under them the time, the line of the voice and how long it is. Nothing else, and no buttons that come up under the pointer.
- On the Mac a row is only words: when it was, and the app or the length. The grass is for the moment in which somebody speaks. Elsewhere the voice line in a row goes when that app is next worked on.
- The search looks through words, settings and the dictionary at once.
- What the list shows, everything or only dictations or only recordings, is chosen on the Mac with the sign at the end of the search. Whatever is left out is said under the places, and a click shows it again.
- On the Mac the list stands on glass. Record lies over its foot as paper, and the rows end before it. The search is round at both ends, and its signs are 28 wide.
- There are three places: Home, Dictionary, Settings. A new feature is not a fourth one. It lives on the page it belongs to.
- Under 860 the list goes away and comes back over the page with the button at the top.

## In code

| Where | Name | File |
| --- | --- | --- |
| Windows, Linux | `side` | `apps/desktop/ui/window/side.js` |
| Windows, Linux, the voice in a row | `rowLine` | `apps/desktop/ui/window/row-line.js` |
| Mac | `ListRow`, `FindRow`, `RowBlock` | `apps/macos/OpenRamble/UI/Window/ListRow.swift` |
| Mac, what it stands on | `SidebarGround` | `apps/macos/OpenRamble/UI/Floating.swift` |
| iPhone | `HistoryLine` | `apps/ios/OpenRamble/UI/HistoryLine.swift` |
| Android | `TakeLine` | `apps/android/app/src/main/java/com/waiwai/openramble/ui/components/Line.kt` |
