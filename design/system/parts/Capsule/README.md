While the key is held a small capsule floats over the other app: the reeds, red because the microphone is open, and one word or the time.

- It is all that is seen of Ramble while somebody dictates, so it says one thing and takes no click. The editor stays in front and keeps the keyboard.
- It arrives in 150 ms from the moment the key goes down, and is gone in 200 when the words have landed.
- For ten seconds it says "Listening", then the time. The width stays the same.
- On the Mac it is one width for a whole dictation: getting ready, listening and writing change in place. Only a pause, and a take with the key let go, make it wider, because there it says what the key does: "Space to go on", "⌘ to finish". It glides there.
- On the Mac it is Liquid Glass with a sheet of paper on it (`PaperOnGlass`), so its words can be read over every page. The paper ends before the edge: the rim stays clear, with light on it from above and a shade outside it, so that it floats also over a page of its own colour. With the pointer on it, it grows for the two switches.
- When the words could not land, it becomes a small panel that keeps them, and says so.
- It comes in three sizes, chosen in Settings. Normal is the one from the start. **Small** is the reeds alone, 84 by 32, and with the hands free the key that finishes. **Tiny** is 44 by 18 and only ever the reeds.
- Only a dictation that goes well is made smaller. A notice, words that wait and how they ended look the same in every size: the window grows for them. A screen reader hears the same in every size.
- While it writes there are three plain dots, and in a pause two bars. In the two smaller sizes no word stands beside them, so they have a contrast of at least 3 to 1.
- Who chooses a size in Settings sees the capsule itself for two seconds, where it will stand. Its reeds are in ink then, because red says that the microphone is open.
- On the Mac it speaks only while it listens and writes, when words did not arrive, when a guess can be taken back, and when the person has to do something. One dictation has one message at most, and the next one takes it away. `NoticeTopic` is the whole list: what shows, with which button, and for how long.
- After words that Ramble wasn't sure of, it is one button for eight seconds: **Undo**.
- A new feature does not write into the capsule. What it has to say waits on Home. What Ramble's own window answers stands in that window.

## In code

| Where | Name | File |
| --- | --- | --- |
| Windows, Linux | `drawTake`, `drawSample`, `drawEnding`, `drawWaiting` | `apps/desktop/ui/take.html` |
| Mac | `OverlayView` | `apps/macos/OpenRamble/UI/DictationOverlay.swift` |
| Mac, the sizes | `DictationOverlaySize` | `apps/macos/OpenRamble/UI/OverlaySize.swift` |
| Mac, what it says | `NoticeTopic` | `Packages/DictationCore/Sources/DictationCore/NoticeTopic.swift` |
| Android, over other apps | `NoticeCapsule` | `apps/android/app/src/main/java/com/waiwai/openramble/ui/components/Signs.kt` |
