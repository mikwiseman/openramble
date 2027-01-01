# Adding a feature

Go through this from the top. Most features end at step one.

## 1. Does anybody have to see it?

| The feature | What to do |
| --- | --- |
| Can work by itself for everybody | Let it work. No switch, no page, no news about it. |
| Is needed only at one moment | Show it at that moment, where the person already looks, and nowhere else. |
| Has two right answers for different people | A row in Settings. The better answer is on from the start. |
| Is chosen anew every day | A word in the sentence on Home. There is room for three, so one has to go. |
| Needs something from the person first | A card on Home, one at a time. |

A person who never finds it must lose nothing. If the feature is only good when somebody reads, checks or teaches something each time, think again.

## 2. Where does it live?

There are three places and no fourth. Take the first that fits.

| It is about | It lives |
| --- | --- |
| One thing that was said | On its page, on the Mac in the dock. A button of its own only if it is the one thing people do there, else behind the three dots. |
| Many of them | In the list: the search, the choice of what it shows, or the menu of the right mouse button. |
| A new thing to record | In the menu of Record. On the Mac, right-click Record. The screen sign opens the screen choices directly. |
| How words are written | On the Dictionary page. |
| How Ramble behaves | A row in Settings, in a group that is there. |
| How much and how often | In the line of figures on Home, or on the page of numbers. |
| Something that is wrong or missing | The card on Home. In a row of Settings too, if there is one for it. |
| What happens while the key is held | Nowhere on the screen. The capsule stays as it is, and many see only its reeds. |
| A step that needs quiet, such as teaching a voice | A page with a way back, opened from one of the places above. |

## 3. Which part?

| You need | Take |
| --- | --- |
| To do something | `Pill`: ink once on a page, soft beside it, quiet for the way out |
| One of a few | `ChangeWord`: in a row a capsule with two arrows, in a large sentence an underlined word |
| On or off | `SwitchRow` |
| The same thing shown another way | `TextTabs` |
| A place for what can be done with a page | The dock (`Window`), on the Mac. A page has one. |
| To write something in | `Field` |
| What is needed less often | `Menu` behind three dots |
| To be sure, because it cannot be undone | `Question`. If it can be undone, do it and offer Undo. |
| To say that something is wrong, or done | `Note` where it happened |
| To say how far it is | `Progress`, only for more than some seconds |
| To show a voice | `VoiceLine` where it is played. The reeds move only in the dictation window, and in its small sign on a page that listens |

If none fits, the feature is probably two features. If it really needs a new part, build it from the tokens, put it into the shared file of controls on each platform, and add it here in the same pull request.

## 4. Write the words

1. Write the name of it as the person would say it, then what it does in one sentence. If that sentence needs "and", cut.
2. Windows and Linux: `apps/desktop/src-tauri/l10n/en.json`, `ru.json` and a line in `notes.json` for the translators. The other languages go through `scripts/desktop-l10n.py`.
3. Mac: `L10n.tr("…")` for a text that is there already, `L10n.mac("…")` for a new one, with the whole sentence inside. A new one goes into `Glossary.strings` in all 25 languages beside English, and one that nobody asks for any more leaves them all. A test finds both.
4. iPhone: `Localizable.xcstrings`. Android: `res/values/strings.xml`, with `scripts/android-l10n.py`.
5. Use the word that is already there for the same thing.

## 5. Build it

What is shown when, in which words and in which order is a small pure function with a test. The page only draws what it says. No colour, size or duration is typed as a number: take its name.

A setting, from end to end, as "Pause music while I talk" is made:

**Windows and Linux**

```js
// window/settings-list.mjs: the page draws it, and the search finds it.
{ id: "pauseMusic", group: "dictation", name: "settings.pauseMusic", former: ["dictating.mediaAutoPause"] },

// window/settings-dictation.js: one row.
const pauseMusic = () =>
  turnRow({
    id: "pauseMusic", title: "settings.pauseMusic", says: () => app.say.say("dictating.mediaAutoPauseNote"),
    isOn: () => Boolean(app.preferences.mediaAutoPause), turn: (enabled) => setPreference("set_media_auto_pause", { enabled }),
  });
```

**Mac**

```swift
// Window/Setting.swift: a case, its part of the page and its title.
case .pauseMusic: L10n.mac("Pause music while I talk", language: language)

// Window/SettingsPage.swift: one row.
case .pauseMusic: turn(\.autoPauseMedia, L10n.mac("Music in a browser keeps playing"))
```

A button on the page of a dictation:

```js
pill({ label: say.label("history.continue"), title: say.say("said.continueHint"), does: "continue", act: goOn })
```

```swift
// The page scrolls, and its buttons stand in the dock. They lie flat there by themselves.
ScrollView { words }
    .dock {
        DockVoice(player: player, voice: voice)
        CopyPill(copy: copy)
        MoreMenu(kind: .quiet) { more }
    }
```

Something that needs the person: a new `kind` in `window/needs.mjs`, in its place by how urgent it is, and what it says in `window/needs.js`. On the Mac a new case of `HomeNeed` in `Window/HomeRules.swift`, and what it says in `Window/NeedsYou.swift`.

The phones have the same colours, type, signs, reeds and words. They have their own frame: the system's bars and lists, real glass where the system has it, and a target of 44 points for a thumb.

## 6. Look at it

- Windows and Linux: `node apps/desktop/tests/preview.mjs` opens the real window in a browser. Look at it with `?model=ready`, then with `&language=he`, with `&language=de`, and in the dark.
- Mac: `scripts/window-pictures.sh` takes a picture of every page.
- At 620 and at 1400 wide, with large text, with the keyboard alone, with Reduce Motion, with nothing said yet, and with something broken.
- Put it beside the pages here. If the eye goes to the new thing first, it is too loud.
- Then try to take something away. If nobody would miss it, leave it out.
