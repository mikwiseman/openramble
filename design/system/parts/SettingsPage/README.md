Settings are one page that scrolls, in a few groups, and the search in the list finds each of them.

- The groups are Dictation, Recordings, Privacy and General. The Mac has Shortcuts too.
- A new setting goes into the group it belongs to and never into a new one.
- A setting that a search found lights up for a moment.

## In code

| Where | Name | File |
| --- | --- | --- |
| Windows, Linux | `settingsPage` | `apps/desktop/ui/window/settings.js` |
| Windows, Linux, the list | `SETTINGS` | `apps/desktop/ui/window/settings-list.mjs` |
| Mac | `SettingsPage` | `apps/macos/OpenRamble/UI/Window/SettingsPage.swift` |
| Mac, the list | `Setting` | `apps/macos/OpenRamble/UI/Window/Setting.swift` |
| iPhone | `SettingsView` | `apps/ios/OpenRamble/UI/SettingsView.swift` |
| Android | `SettingsScreen` | `apps/android/app/src/main/java/com/waiwai/openramble/ui/screens/SettingsScreen.kt` |
