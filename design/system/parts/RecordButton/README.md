Record is always in the same place, at the foot of the list, and it is the only red dot in a calm window.

- It isn't the way to dictate, and doesn't call for a click: on the Mac its dot is 11 across at rest and 16 while it records, in the same place, and its hint says "Voice note or meeting".
- A click starts and stops a recording. Holding it records for as long as it is held.
- While it runs, the same button is the clock, with a flag for this moment, pause and Stop. Try it: the clock runs here too.
- On the Mac a soft red round the dot grows with every voice that is recorded, from 14 to 32 across, and in silence it is gone. With Reduce Motion it doesn't grow and only gets clearer. No bars and no grass: the red already says that the microphone is open.
- What else can be recorded is behind the small arrow. A new way to record goes there and gets no button of its own.
- What passes by stands right over it: "Deleted" with Undo, and for six seconds the answer to a click that the page has no place for. The pointer holds it there.
- On the Mac it lies on the list, which is glass, as paper with a fine edge. When the list is away it is glass itself and floats over the page: at the end of a dock, or at the foot of a page that has none. The arrow stays with it, and only in the smallest window is it the dot and one word there. On the page of the recording that runs it is the dock.

## In code

| Where | Name | File |
| --- | --- | --- |
| Windows, Linux | `recordPill` | `apps/desktop/ui/window/record-pill.js` |
| Mac | `RecordPill` | `apps/macos/OpenRamble/UI/Window/RecordPill.swift` |
| Mac, the red that follows a voice | `VoiceGlow` | `apps/macos/OpenRamble/UI/Window/VoiceGlow.swift` |
| iPhone | `RecordButton`, `RecordingDock` | `apps/ios/OpenRamble/UI/RecordControls.swift` |
| Android | `RecordBlock` | `apps/android/app/src/main/java/com/waiwai/openramble/ui/components/Blocks.kt` |
