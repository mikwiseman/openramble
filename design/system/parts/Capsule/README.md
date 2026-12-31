While the key is held a small capsule floats over the other app: the reeds, red because the microphone is open. On Windows and Linux one word or the time stands beside them.

- It is all that is seen of Ramble while somebody dictates, so it says one thing and takes no click. The editor stays in front and keeps the keyboard.
- It arrives in 150 ms from the moment the key goes down, and is gone in 200 when the words have landed.
- On the Mac it says nothing by itself. While the pointer rests on it, it says all it can, in every size: the word or the time, the key that finishes, and the two switches. It glides there and back.
- Which key finishes a take without holding is shown once, and once more for another key.
- With details, and on Windows and Linux: for ten seconds it says "Listening", then the time. The width stays the same.
- On the Mac it is one width for a whole dictation: getting ready, listening and writing change in place. Only what a key does makes it wider: "Space to go on", "⌘ to finish".
- On the Mac it is Liquid Glass with a sheet of paper on it (`PaperOnGlass`), so its words can be read over every page. The paper ends before the edge: the rim stays clear, with light on it from above and a shade outside it, so that it floats also over a page of its own colour.
- When the words could not land, it becomes a small panel that keeps them, and says so.
- It comes in three sizes, chosen in Settings. **Small** is the reeds alone, 84 by 32, and in a pause the key that goes on. **Tiny** is 44 by 18 and only the reeds. The third one has words: **With details** on the Mac, **Normal** on Windows and Linux. The Mac starts with Small, Windows and Linux with Normal, where Small still shows the key that finishes every time.
- Only a dictation that goes well is made smaller. A notice, words that wait and how they ended look the same in every size: the window grows for them. A screen reader hears the same in every size.
- While it writes there are three plain dots, and in a pause two bars. In the two smaller sizes no word stands beside them, so they have a contrast of at least 3 to 1.
- Who chooses a size in Settings sees the capsule itself for two seconds, where it will stand. Its reeds are in ink then, because red says that the microphone is open.
- On the Mac it speaks only while it listens and writes, when words did not arrive, when a guess can be taken back, and when the person has to do something. One dictation has one message at most, and the next one takes it away. If words did not arrive and the person has already begun the next one, that is said afterwards, as "The dictation before: …". `NoticeTopic` is the whole list: what shows, with which button, and for how long.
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
