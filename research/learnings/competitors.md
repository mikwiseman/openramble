# Other dictation apps

[Research index](../README.md) · [Model notes](models.md) · [Ideas](ideas.md)

Reviewed 27 December 2026. These are observations from public product pages and repositories. They describe what the products offer. They do not establish who is more accurate.

| Example | What to learn | How to compare it fairly |
| --- | --- | --- |
| [OpenWhispr](https://github.com/OpenWhispr/openwhispr) | Local speech, local editing, a dictionary and speaker separation can coexist with optional hosted services. Make it clear what runs offline and what has to download. | On the same Mac, finish setup, disconnect, then dictate a name, correct it and use it in another app. Count steps, bytes, time to editable text and edits. Test hosted options separately. |
| [Wispr Flow](https://wisprflow.ai/) | A short before-and-after example makes a self-correction visible. | Try a false start, a deliberate repetition and a changed amount. Have independent readers check the final intent. |
| [Superwhisper](https://superwhisper.com/) | Offline use and preset writing modes make different output styles explicit. | Dictate one thought into a chat, an email and a code editor. Check names, numbers, line breaks and whether the user can see the chosen mode. |
| [VoiceInk](https://github.com/Beingpax/VoiceInk) | A personal dictionary, smart modes and global shortcuts help frequent users. | Mix a technical term with an ordinary word that sounds similar. Measure helpful replacements and damaging ones separately. |
| [Handy](https://github.com/cjpais/Handy) | The shortcut and the final paste are distinct points of control. Its documentation also calls out keyboard differences. | Switch from the built-in keyboard to an external one. Try to find and change the shortcut, then check where text lands if focus changes. |
| [Apple Dictation](https://support.apple.com/guide/mac-help/use-dictation-mh40584/mac) | The built-in experience is the starting point for many Mac users. | Measure time from a clean profile to first successful insertion. Include system permissions and language setup. |
| [ДИКТАТР on Product Radar](https://productradar.ru/product/diktatr/) | A Russian audience can already find local Apple dictation and translation. | Let people try a Russian sentence with an English name, a nearby voice and a pause. Record what they changed afterward. |

## Whispering beside people who talk

> **31 Dec 2026 · Mac · Wispr Flow, Typeless, Superwhisper, Apple Dictation · ready, nothing recorded**
> How many words of 100 does each app get wrong when 25 people whisper beside two voices? The rule, both counting programs and the recording app are finished before anybody records. [Rule and tools](../whisper-round-2026-12/README.md). Tried with made-up people only. Nobody may try a model on its 40 sentences before the count.

## What to show in a launch

The [Product Hunt category](https://www.producthunt.com/categories/ai-dictation-apps) is useful for finding alternatives and reading how people describe their needs. Rankings, comments and download size are poor proxies for dictation quality.

Demonstrate one difference a person can hear. Use a recording cleared for public use with a pause and a second voice. Play the same take twice. Show the resulting text with **Everyone here** and **Only me**, the build, microphone, language, setup and a failure case. Include a way to try it on the released build. Keep camera, whisper and multilingual claims tied to their own evidence.

Ask one question after a release. “When you paused, did Ramble pick up someone else, miss your next words or get both right?” Collect the version, microphone, setting and answer. Keep audio and private text off the public issue tracker. [Report feedback](https://github.com/mikwiseman/openramble/issues/new/choose).
