While the key is held a small capsule floats over the other app: the reeds, red because the microphone is open, and one word or the time.

- It is all that is seen of Ramble while somebody dictates, so it says one thing and takes no click. The editor stays in front and keeps the keyboard.
- It arrives in 150 ms from the moment the key goes down, and is gone in 200 when the words have landed.
- For ten seconds it says "Listening", then the time. The width stays the same.
- When the words could not land, it becomes a small panel that keeps them, and says so.
- A new feature does not write into the capsule. What it has to say waits on Home.

## In code

| Where | Name | File |
| --- | --- | --- |
| Windows, Linux | `drawTake`, `drawEnding`, `drawWaiting` | `apps/desktop/ui/take.html` |
| Mac | `OverlayView` | `apps/macos/OpenRamble/UI/DictationOverlay.swift` |
| Android, over other apps | `NoticeCapsule` | `apps/android/app/src/main/java/com/waiwai/openramble/ui/components/Signs.kt` |
