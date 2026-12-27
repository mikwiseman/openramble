# Ideas worth the next test

[Research index](../README.md) · [Findings](results.md) · [Outside leads](models.md) · [App comparisons](competitors.md)

27 December 2026. These are proposed tests. Start on Mac. Once a change earns its place, check it on iPhone before adapting it to the other platforms. Keep each change small enough to evaluate and reverse independently.

## What can reach people first?

| Problem | Try | A reason to stop |
| --- | --- | --- |
| People miss Voice Lock or Record after an update | Show a dismissible, repeatable example on Home. Contrast two invented voices with “Only me” and “Everyone here”. Show how to start a voice note. | Returning users take longer to dictate, confuse the example with active settings, or see it during a recording. |
| “Should I send it?” can sound like an instruction | Let a person explicitly choose where commands are allowed. Check the original words before corrections, and keep text editable after a speaker cut. | Any unrequested Return, deletion or setting change. Test with fake destinations. |
| A saved phrase ends with “Send it” | Try a name corrected by a dictionary, then a longer snippet ending in the command. Test a hyphen before the first word too. Compare the inserted text with commands off. | A keystroke or a lost draft in either the live display or History. |
| A guest joins a solo note | Switch from Only me to Everyone here while the first word is still buffered. Repeat after a pause and during a transcription retry. | The earlier passage uses the new speaker choice, or a later group passage never gets written. |
| People want to change settings by voice | Start with an explicit local command window and reversible choices. Compare a reserved phrase against a key. Show the expected effect and ask before acting. | Ordinary speech, quoted commands or a bystander can change a setting. Measure wrong actions per hour and missed commands separately. |
| Cleanup can change meaning | Offer an optional side-by-side rewrite. Preserve the original and make undo immediate. Compare deterministic edits, a small specialist and the unchanged text. | Any altered quantity, currency, negative, name or condition. Also measure time to correct a real draft. |
| A long thought loses its ending | Replay long pauses, rapid restarts, short final words and offline failures. Verify recording recovery, history and insertion together. | The speaker has to repeat words, text lands twice or recovery overwrites a newer take. |

## Can the signals help each other?

**Freeze a baseline and use the same takes.** Make separate comparisons for a busy café, a shared office, a whisper, ordinary quiet speech and an intentional group discussion. For each room, include a silent target and a nearby speaker. Only use consented recordings. Split by speaker and recording session before selecting settings.

| Variable | Compare | Watch separately |
| --- | --- | --- |
| Microphone | Normal input, each available raw channel and a fixed three-mic mix | Failed starts, sample drift, battery, lost first and last words, external mics, unsupported hardware |
| Camera | Off, synchronized mouth movement, unrelated face, shifted frames, covered lens | Added value on real whispers, false activation, power, latency and immediate return to the audio path |
| Audience | Everyone, Voice Lock, an incorrect enrollment, no enrollment | Unwanted words per silent minute, wanted words lost and group members excluded |
| Recognition | One multilingual model, Russian and English specialists, a second opinion on uncertain spans | Natural changes of language, script, names, extra time and installed size |
| Text | Unchanged, lightweight rules, a local language model, a second model that can only veto | Literal quotes, commands, polarity, amounts, proper names and changes on already correct text |

Start with single changes. For the best pairs compare neither, A, B and both. Keep the best single option as a control when adding a third. Reuse cached outputs only where the audio and context are identical. Report uncertainty across speakers. Never add percentages from different datasets.

**Score the user’s result.** Count words inserted, missing or changed per 100 intended words, unwanted output when the target is silent, time to editable text at the median and slowest 5%, memory and corrections per finished message. Show losses by language, speaker and room. Inspect blank results even when the mean improves.

## Learning from people

- **Optional reading game.** Play and score locally by default. Let the user review the exact short prompt and opt in separately for each contribution. Never treat personal dictation as a donation. Compare the added coverage of accents, natural language switches and genuine whispers with a conventional reading task.
- **Shared model.** Compare new training against the strongest existing version on unchanged speakers and separate new voices. Record data rights, cost per useful hour, failure cases and deployment size. An improvement on one person is a personal result.
- **Mobile.** Compare a phone close to the mouth with a laptop at normal distance. Test interruptions, screen lock, Bluetooth route changes, battery and background limits. Do not assume Mac hardware or the same camera permission is available.

## Personal learning

After the shared baseline is stable, offer one clear opt-in during setup and a reversible control in Settings. Start with confirmed corrections. Test voice adaptation and optional lip timing separately. Camera use needs its own permission and an obvious active state. Keep learning local and support pause, reset and deletion.

Evaluate a candidate silently on later sessions against the shared version and the best saved personal version. Protect names, mixed speech, real whispers and silence. A disagreement between teachers is a reason to skip a sample. Agreement can still be wrong. Reject changes that increase unwanted speech or repeatedly undo the user’s intent. Aim for fewer edits without asking the person for lessons.
