# Privacy and offline guarantees

Ramble never sends your voice or your text to a server. It turns speech into text on your own device, so dictation works without the internet once the speech model is installed. Ramble has no account, no analytics, no telemetry, no crash reporting service and no cloud sync, and it never writes dictated text, words or keystrokes to its logs.

[When Ramble uses a network](#when-ramble-uses-a-network) · [What Ramble stores](#what-ramble-stores) · [Check it yourself](#check-the-network-limits-yourself)

A few things pass between your own devices:

- From version 0.66, if you add another device of yours, your dictionary, with its snippets, and your numbers are kept the same on both, over your own network and never over the internet. [What the two devices say to each other](sync.md).
- A dictation spoken on Apple Watch goes to your iPhone, and its words come back.
- While a dictation is open on the iPhone, Apple's Handoff offers its text to your other devices nearby that use the same Apple Account. The Mac app takes it only when you click the Handoff icon. You can turn Handoff off in the iPhone's settings.

On the Mac, Ramble reads text in another app only in these cases, and never sends it anywhere:

- **Learn the words I fix by hand**, off by default, reads the text field Ramble pasted into 8 seconds and 25 seconds after the paste, to learn a word you corrected. From version 0.68 it also sees there whether you write ё or е, and Вы or вы, in the words you typed beside the dictation. Of that it keeps four numbers and no words.
- **Read the field I dictate into, to spell its names right**, off by default, reads the field you dictate into when you start, to spell the names in it right. It is forgotten after the dictation.
- **Editing by voice** reads the text you selected when you press its shortcut.
- In a terminal or a code editor, Ramble asks which file or folder the front window shows, to spell the names of that project right. See "Names from your project" below.

## When Ramble uses a network

The Mac app connects to the internet only to download a speech model and to check for and download updates.

| Action | When | Goes to | What the service can see |
|---|---|---|---|
| Download the speech model | When you start a download | Hugging Face, with GitHub Releases as a fallback | Your IP address and the download request |
| Download the speaker model (14 MB) | Together with the speech model | Hugging Face | Your IP address and the download request |
| Download the optional Hebrew model | When you start that download | Hugging Face | Your IP address and the download request |
| Download the optional teacher for Learn my voice and the recordings of other people it is held to (0.94 GB) | When you switch on Learn my voice | Hugging Face | Your IP address and the download request |
| Check for updates | About once a day, unless turned off in Settings | GitHub Pages | Your IP address and the app version |
| Download an update | Only after you click | GitHub Releases | Your IP address and the download request |

The update check sends no report about your Mac, its system version, or its language. Ramble asks for one exact revision of each model and checks every file against its SHA-256 checksum before it is used.

- **Windows and Linux:** Connects to the internet only when you start the download of the speech model (Hugging Face first, GitHub Releases fallback). A 7 MB speaker model (Hugging Face) comes with it. Every file is checked against its SHA-256 checksum before installing. Ramble does not look for updates there.
- **iPhone:** Connects to the internet only when you tap Download, for the speech model (Hugging Face first, GitHub Releases fallback) and the 14 MB speaker model for Voice Lock (Hugging Face), verifying every SHA-256 checksum before installing. The Dictation Keyboard makes no connection at all. It hears through a web view, the only microphone iOS gives a keyboard, and that view shows one page built into the keyboard, which can load nothing.
- **Android:** Connects to the internet only when you tap Download, for the speech model (Hugging Face first, GitHub Releases fallback) and a 7 MB speaker model (Hugging Face), verifying every byte against its SHA-256 checksum before installing.
- **In the browser, at [ramble.is/talk](https://ramble.is/talk):** The page connects only to download the speech model from Hugging Face when you press Download, and checks it against its SHA-256 checksum. Recognition runs inside the tab, and the page's own policy tells your browser to refuse every other address.
- **Linux transcription server (`apps/cli`):** Accepts connections from your own applications on one local port and opens no outbound connections. See [docs/server.md](server.md).

On every platform with a screen, Ramble also talks to the devices you added yourself: after you choose Add a device, on your local network only, encrypted, and on a phone only while the app is on the screen. Without an added device nothing is opened or announced. The devices are kept in `devices.json` beside the app's other data, with the keys that let them recognize each other, the shared dictionary and each device's daily numbers. The file is readable only by you, and phones and the Mac leave it out of backups. Choosing Forget removes a device's key. From ten minutes later your other devices remove it too, when they next meet the one where you chose it.

## Check the network limits yourself

On every pull request and every push to main, CI runs [`scripts/check-network-surface.sh`](../scripts/check-network-surface.sh). The check fails the build if app code uses a network API outside the model download code, the update code, the connection to your own devices, and the two files that open local recordings. Apple's connection between the watch and the iPhone is allowed in one file on each side. The connection to your own devices is one file on each platform, and the check fails if that file stops asking whether an address is local. The page of the Windows and Linux app may name no address at all, in any of its files. The iPhone keyboard's web view lives in one file, and the check fails if that file opens anything but its built-in page or if the page allows any load. In the browser version one file asks for the model, and the check fails if any other file asks another server for anything or if the page's policy allows it.

On a Mac with the model installed, you can also see it work without a network:

```bash
./scripts/test-zero-network.sh
./scripts/test-zero-network-trace.sh
```

The program that learns your voice is built with [MLX](https://github.com/ml-explore/mlx-swift), a library that also has code for talking to other computers. Ramble does not use that code, and the program shuts the network for itself before it does anything else: from then on macOS refuses every connection it could try. The check fails if that is no longer the first thing it does. For every release the finished program tries to reach your own Mac and a public address, and has to be refused both. You can ask it yourself, and it answers `network shut`:

```bash
/Applications/OpenRamble.app/Contents/MacOS/ramble-lessons --check-network
```

## What Ramble stores

### On the Mac

Everything is in `~/Library/Application Support/OpenRamble`:

- **Dictation history.** Keeps your dictations with their sound, so you can play, copy or delete them. By default it keeps every one (Keep my dictations: Forever); you can choose 30 days, 7 days, 24 hours or Never. Pinned dictations stay until you delete them. A dictation that Ramble could not finish, because it was closed in the middle of it or the microphone went away, is in the list too, with its sound, and stays like any other. Up to version 0.67.1 such a sound was kept outside the list and deleted after seven days, and with Never it still is. From the day after, the sound of a dictation is stored as FLAC: every sample is the same, in less than half the space. For ten seconds after you delete a dictation you can bring it back with Undo. Then its sound is erased, or earlier when you quit Ramble. When Voice Lock hears another voice, none of its words are shown or kept, but the sound of the dictation stays in the list like any other, in case the lock missed yours. Recognizing it again still leaves the other voice out. With Never, Ramble says that your voice wasn't heard, or that nothing was recognized, and the sound stays only until you quit Ramble. If the list of dictations is ever damaged, Ramble keeps what it can still read, lists the sound of the others so that it can be recognized again, and sets a copy aside in the same folder (`history-unreadable-….json`). The copy goes when Keep my dictations says so, and with Delete all. Deleting one dictation takes its words out of it. Ramble also works out from this list how it spells the names you say in Russian (iPhone, not айфон). It keeps them only while it runs, and a deleted dictation no longer counts.
- **Recordings.** Keeps each meeting, screen recording, or imported file copy with its audio and transcript until you delete it (deleting moves it to Trash). The sound takes about 43 MB an hour once it is written down. **A page with words and sound** writes one more file, only when you ask for it: the words, the names, the summary if there is one, and the sound, in your Downloads folder. The page loads nothing from the internet and tells nobody that it was opened. Ramble does not send it; whoever you give the file to has all of that recording. **For an AI app** copies the words of a recording. For a screen recording it also saves up to 24 pictures of the screen into that recording's own folder, only when you ask for it, and the copied text says where they are. They are deleted with the recording. Ramble does not send them; an AI app you give the text to can open them.
- **Learn my voice.** From version 0.69, on Macs with Apple silicon. It is off until you switch it on.
  - **What it does.** At night, while the Mac is charging and nobody uses it, or when you ask for it, Ramble learns from the dictations in your history that still have their sound. It never uses recordings, such as meetings and files, and it learns nothing while History is set to keep nothing. Dictations in which somebody else talks are left out. The teacher you downloaded listens to them and writes down what you said, and a copy of the speech model learns from that. The copy is then tried on dictations it did not learn from, and stays only if it makes fewer mistakes there. All of it happens on this Mac.
  - **What it keeps.** The version that learned, in `Models/Personal`. It is one file of about 0.9 GB. On an APFS disk, which every Mac starts from, it shares the parts that did not change with the standard model and takes less room. Only your user account can read it (mode `0600`), it is left out of backups, and it stays until you delete it. Ramble's settings keep a few numbers about the last lesson: when it was, how it ended, the date of the newest dictation it had, how many minutes taught and tested, and how many words of the test were wrong. The journal of technical events notes the steps of a lesson and the same counts.
  - **What it never writes to the disk.** Words, copies of your dictations, or what the teacher wrote.
  - **What deleting does.** The file holds the numbers of the speech model and no text or sound. But what Ramble learned from a dictation stays in it after you delete that dictation. Delete what was learned to remove that too: it takes the version, the numbers and the teacher off the disk. If you delete a dictation while a lesson is using it, the lesson ends.
- **Backups.** Your dictations and recordings are in Time Machine like any other document of yours. Versions 0.64 and 0.65 left them out by mistake. Left out are the models, the sound of a dictation that is being written, sound saved after an error, your voice profiles, crash drafts, your numbers, and the keys of the devices you add.
- **Voiceprints, Voice Lock, and Spotlight.** Local Voiceprints (`voiceprints.json`) are created only when you choose "Remember this voice locally", and the optional Voice Lock profile (`voice-lock-profile.json`, about 1 KB) is made only when you turn Voice Lock on or open **My voice**. Ramble then learns your voice from up to 20 of your newest dictations on this Mac, where at least ten of them, and more than half, are in one voice, and otherwise from the lines you read aloud. It is learned once, for every microphone, and reading aloud again replaces it. Both files stay on this Mac and can be deleted in one click. Optional local Spotlight indexing is off by default and clears immediately when turned off.
- **Technical events and error reports.** Ramble keeps a journal of technical events, timings and error codes for up to 7 days and 5 MB. **Keep a problem log on this Mac** in Settings, Ramble turns it off and clears it. **Save a report** under it writes a local ZIP with that journal and scrubbed crash reports. Neither contains audio, transcripts, or clipboard contents, and Ramble never uploads them. See [docs/diagnostics.md](diagnostics.md).
- **Local numbers and recovery.**
  - **Your numbers (local stats)** stores only numeric counters and calendar dates (`YYYY-MM-DD`), never a single spoken word. Only the devices you add yourself are told the counts. The picture of your year is drawn from them on your device, and nobody gets it unless you give it to them.
  - **How you write** is four numbers in the app's settings (`writingHabits`): how often you wrote ё and how often е in its place, Вы and вы. They are counted from words you correct in Ramble's own window, and where you turned on **Learn the words I fix by hand** from the words you change or type beside a dictation. No word is kept, and nobody is told the numbers.
  - **Crash recovery drafts** keep local checkpoints of in-progress or Esc-canceled takes until cleared or recovered, until Keep my dictations says that a take of that age goes, or until you choose Delete all in Settings.
  - **Beside a take** Ramble keeps when each word was said, and any moments you flagged with their labels. Deleting the take deletes them too. A recording made in 0.64 may also hold the notes you typed beside it; they stay with it until you delete it.
  - **Names from your project** in terminals and code editors: the project's file names, its branch, `CLAUDE.md`, `AGENTS.md` and `.github/dictation.md`. They stay in memory for that dictation and are never written to disk or to a log.
  - **The server for AI apps (`plugins/openramble`)** talks to the app that started it over `stdio`. It opens no connection.

### On Windows and Linux

Everything is in `%LOCALAPPDATA%\OpenRamble` on Windows and `~/.local/share/openramble` on Linux:

- **Dictations** with their sound, for as long as **Keep my dictations** says. A dictation that could not be written down stays there with its sound, to be tried again. Under **Never** you find it in the list only until you delete it or quit Ramble, and so with one that Voice Lock left out. While you speak, the sound is also written to a private file in `Unfinished`, so that a crash or a power cut takes nothing from you: Ramble deletes that file as soon as the words are written or you discard the dictation, under **Never** too, and after a crash it brings the dictation back at the next start. Words that could not be pasted and are nowhere else keep it until you have them. While Ramble cannot read its settings, it stores no dictation. From them Ramble works out how it spells the names you say in Russian (iPhone, not айфон). It keeps them only while it runs, and a deleted dictation no longer counts.
- **Recordings** in `Recordings/<UUID>/`, in the same format as on the Mac (`audio.wav`, `meta.json`, `transcript.json` and `peaks.bin`), until you delete them. The name you give one is in its `meta.json`. The moments you mark are kept too, and go with the recording.
- **What you delete** is gone for good after ten seconds. Ramble does not ask first, so for that long Undo brings it back. Until then its files stay where they were, and the list and the search leave it out. Then Ramble erases them. They do not go to the Recycle Bin or the Trash. It erases them sooner when you delete something else or quit Ramble. If Ramble or the computer crashes in those ten seconds, what you deleted is in the list again at the next start. If something cannot be erased, Ramble says so and it stands in the list again. **Delete all** asks first and cannot be undone.
- **Your settings** in `preferences.json`. If you choose a microphone, its name and the id the system gives it are there too, so that Ramble finds it again after it was unplugged.
- The dictionary, the models, and the optional Voice Lock profile (`voice-lock-profile.json`, about 1 KB, for every microphone). One click in Settings deletes it.
- A file that was damaged, as when the computer stopped while it was written, is kept beside the new one with `damaged` and the time in its name, and Ramble says so. A damaged list of dictations is deleted by **Delete all** and by **Keep my dictations**, and deleting one dictation takes its words out of it.

Recording and writing down work without the internet. Only the dictionary and the counts go to the devices you add yourself.

### On iPhone and iPad

Dictations, word times, the dictionary, the models and the optional Voice Lock profile (`voice-lock-profile.json`, about 1 KB, removable in one tap) stay on the device and are left out of iCloud Backup. Dictations stay until you delete them, or for as long as **Keep dictations** says. From the day after, the sound of a dictation is stored as FLAC: every sample is the same, in less than half the space. For a dictation from Apple Watch that time begins when the iPhone first shows it, so that one from a day away is not gone before you have seen it. Under **Never** it stays for one hour after that. A dictation without words, because writing it failed or Voice Lock could not check whose voice it is, keeps its sound so that you can try again, under **Never** too, until you delete it. One in which Voice Lock did not hear your voice stays, under **Never**, only until you close Ramble: the next start removes its sound. A copy of a damaged list is set aside for as long as dictations are kept, and goes with Delete all. Deleting one dictation takes its words out of it. Ramble also works out from this list how it spells the names you say in Russian (iPhone, not айфон). It keeps them only while it runs, and a deleted dictation no longer counts. Only the dictionary and the counts go to the devices you add yourself.

The Dictation Keyboard writes in the app you are typing in, with the same speech model. It shares a local folder with the main app (an App Group container). A dictation spoken into the keyboard waits there, with its sound and its words, until you next open Ramble, which moves it into your dictations. Under **Never** Ramble keeps nothing of it, and shows words that never reached the text field until you clear them or close the app. The folder also holds a copy of your dictionary and, only if you turn on **Show recent dictations on the keyboard**, the text of your last six dictations. The keyboard has no Voice Lock and makes no network connection.

### On Apple Watch

From iPhone version 1.11. A recording stays on the watch until your iPhone has saved it, and then the watch deletes its copy. It is left out of backups. It travels over Apple's own connection between your watch and your iPhone, and the words come back the same way. The watch shows the words of the last dictation while the app is open and keeps no text. The watch app has no speech model and makes no network connection of its own.

### On Android

Dictations, sound, the dictionary, the models and the optional Voice Lock profile (`voice-lock-profile.json`, about 1 KB, for every microphone, removable in one tap) stay in the app's private storage, with cloud backup turned off (`allowBackup="false"`). From your dictations Ramble works out how it spells the names you say in Russian (iPhone, not айфон); it keeps them only while it runs, and a deleted dictation no longer counts. Copied text is marked `EXTRA_IS_SENSITIVE` on Android 13 and newer. With **Keep dictations** set to Never, a dictation is deleted as soon as its words are on the page, in the text field or copied. One in which nothing was heard, or that Voice Lock left out, stays in the list with its sound until you close Ramble, so that you can try again; if Android ends the app first, it is deleted at the next start. A sound file you open or share into the app becomes a temporary file, deleted when you close its sheet, or at the next start in the same way. A recording you pause is listed at once, so it is still there to write down if Android ends the app. Three things stay under Never until you have opened or copied them, or delete them: a recording that Android cut off or that could not be written down, which is tried again at the next start, words that found no text field when you dictated with the Ramble keyboard, and words that nobody could read when they were ready, because Ramble was not on the screen or its text was covered, and that were not copied.

### In the browser

At [ramble.is/talk](https://ramble.is/talk). The speech model (489 MB) and the text on the page are kept in this browser, for this site only. The text, and the words you had before Ramble shaped them, stay until you press Clear. Sound is never stored: it is in the tab's memory until its words are on the page, and closing the tab before that asks you first.

Clearing the site's data in the browser removes the model and the text. Safari does it by itself after seven days in which you used Safari and did not open the page. The model then has to be downloaded again and the text is gone, so copy what you want to keep. A private window of Safari or Firefox cannot keep the model: it is held in the tab's memory and downloaded again on the next visit. Nothing stays after you close a private window.
