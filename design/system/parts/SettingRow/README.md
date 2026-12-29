A row of Settings has a name on the left and, on the right, what changes it.

- On the Mac rows that belong together stand in one quiet block, with a hairline between them (`SettingsBlock`). A row that opens a page has an arrow at its end (`DoorRow`). No setting has a window of its own.
- The name says what the person gets, in their words. The hint under it is small and secondary, one sentence, and only where it is needed.
- On the right stands one thing: a switch, a word that can be changed, a pill, or a fact that cannot be changed here. On the Mac they are all of one height.
- What is wrong is said in the row itself, with the sign, and with the button that helps.
- Every row is in the list of settings with the names it had before, so that the search finds it.

## In code

| Where | Name | File |
| --- | --- | --- |
| Windows, Linux | `settingRow` | `apps/desktop/ui/window/controls.js` |
| Windows, Linux, the pieces | `drawnRow`, `fact`, `hint`, `wrong` | `apps/desktop/ui/window/settings-rows.js` |
| Windows, Linux, the list | `SETTINGS` | `apps/desktop/ui/window/settings-list.mjs` |
| Mac | `SettingRow`, `Hairline` | `apps/macos/OpenRamble/UI/Window/WindowControls.swift` |
| Mac, the block and the door | `SettingsBlock`, `DoorRow` | `apps/macos/OpenRamble/UI/Window/SettingsPieces.swift` |
| Mac, the list | `Setting` | `apps/macos/OpenRamble/UI/Window/Setting.swift` |
