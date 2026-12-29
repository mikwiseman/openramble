Settings show first what most people ever change, and the search in the list finds every one of them.

- **On the Mac the first page has six rows:** the dictation key, the microphone, Only me, Read my lips, the language, and Start at login. Under them are four doors: **Recordings**, **Shortcuts**, **Privacy** and **Advanced**. Each opens a page in the same place, with a way back, and under its name stands what is behind it.
- Advanced has everything that works well as it is. Only there, headings part the blocks.
- A row on the first page is worth it only if nearly everybody changes it once. A new setting starts behind a door, and a fifth door is not made.
- On Windows, Linux and the phones Settings are one page in four groups: Dictation, Recordings, Privacy and General. They follow when each is next worked on.
- A setting that a search found lights up for a moment.

## In code

| Where | Name | File |
| --- | --- | --- |
| Windows, Linux | `settingsPage` | `apps/desktop/ui/window/settings.js` |
| Windows, Linux, the list | `SETTINGS` | `apps/desktop/ui/window/settings-list.mjs` |
| Mac | `SettingsPage` | `apps/macos/OpenRamble/UI/Window/SettingsPage.swift` |
| Mac, which row is where | `SettingsPart`, `SettingsPlan` | `apps/macos/OpenRamble/UI/Window/SettingsRules.swift` |
| Mac, the list | `Setting` | `apps/macos/OpenRamble/UI/Window/Setting.swift` |
| iPhone | `SettingsView` | `apps/ios/OpenRamble/UI/SettingsView.swift` |
| Android | `SettingsScreen` | `apps/android/app/src/main/java/com/waiwai/openramble/ui/screens/SettingsScreen.kt` |
