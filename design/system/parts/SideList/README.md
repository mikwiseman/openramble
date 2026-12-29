The list on the left holds the search, three places, and everything that was ever said, the newest first.

- **A row goes somewhere.** One click opens it on the sheet beside the list. The chosen row is raised, white on the ground.
- A row is two lines: the words, and under them the time, the line of the voice and how long it is. Nothing else, and no buttons that come up under the pointer.
- On the Mac a row is only words: when it was, and the app or the length. The grass is for the moment in which somebody speaks. Elsewhere the voice line in a row goes when that app is next worked on.
- The search looks through words, settings and the dictionary at once.
- There are three places: Home, Dictionary, Settings. A new feature is not a fourth one. It lives on the page it belongs to.
- Under 860 the list goes away and comes back over the page with the button at the top.

## In code

| Where | Name | File |
| --- | --- | --- |
| Windows, Linux | `side` | `apps/desktop/ui/window/side.js` |
| Windows, Linux, the voice in a row | `rowLine` | `apps/desktop/ui/window/row-line.js` |
| Mac | `ListRow`, `FindRow` | `apps/macos/OpenRamble/UI/Window/ListRow.swift` |
| iPhone | `HistoryLine` | `apps/ios/OpenRamble/UI/HistoryLine.swift` |
| Android | `TakeLine` | `apps/android/app/src/main/java/com/waiwai/openramble/ui/components/Line.kt` |
