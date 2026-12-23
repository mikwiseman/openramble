The list on the left holds the search, three places, and everything that was ever said, the newest first.

- **A row goes somewhere.** One click opens it on the sheet beside the list. The chosen row is raised, white on the ground.
- A row is two lines: the words, and under them the time, the line of the voice and how long it is. Nothing else, and no buttons that come up under the pointer.
- The voice line is real: its reeds are as loud as the voice was. It is how a person finds a dictation again.
- The search looks through words, settings and the dictionary at once.
- There are three places: Home, Dictionary, Settings. A new feature is not a fourth one. It lives on the page it belongs to.
- Under 900 or so the list goes away and comes back over the page with the button at the top.

## In code

| Where | Name | File |
| --- | --- | --- |
| Windows, Linux | `side` | `apps/desktop/ui/window/side.js` |
| Windows, Linux, the voice in a row | `rowLine` | `apps/desktop/ui/window/row-line.js` |
| Mac | `ListRow`, `FindRow` | `apps/macos/OpenRamble/UI/Window/ListRow.swift` |
| Mac, the voice in a row | `RowLine` | `apps/macos/OpenRamble/UI/Window/RowLine.swift` |
| iPhone | `HistoryLine` | `apps/ios/OpenRamble/UI/HistoryLine.swift` |
| Android | `TakeLine` | `apps/android/app/src/main/java/com/waiwai/openramble/ui/components/Line.kt` |
