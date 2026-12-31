# Mac findings and decisions

[Research index](../README.md) · [Earlier studies](archive.md) · [Proposed tests](ideas.md) · [Model sources](models.md)

27 December 2026. These are engineering decisions. Only a published release and a working download establish delivery. Local pilot numbers below are summaries of development runs. Their trial builds and evaluation material are outside this repository. Use them to design repeat tests. Use the [published benchmarks](../../docs/benchmarks.md) for reproducible comparisons.

## Voice Lock setup and discoverability

[Mac 0.69.2](https://github.com/mikwiseman/openramble/releases/tag/v0.69.2) shipped the lesson and search changes below. The first item in the [Sparkle feed](https://mikwiseman.github.io/openramble/appcast.xml) served build 139 on 27 December. We downloaded the disk image and verified its signature with the public key from 0.69.1. The microphone array, camera and personal model experiments remain separate.

- **Keep quiet words during setup.** The old progress check could miss speech between polls. Replaying rescaled speech at −47 dBFS let 2 of 9 people finish the ordinary lesson. Counting the strongest fresh block at the lesson’s own threshold raised that to 8 of 9. At original volume both versions finished 8 of 9. This is a setup result. Speaker matching still has to be measured separately.
- **Teach and select are separate actions.** Someone who has taught a voice can still want a whole group. Make the active audience explicit. Before [Mac patch 355](https://github.com/mikwiseman/openramble/pull/355), 52 searches for the two visible choices in 26 languages missed the setting. After the change all 52 found it.
- **What would change the decision?** Compare how often new and returning users reach the right mode, without coaching, using the same microphone in a quiet room and with a second voice. Count failed setups and false starts.

## What people reported

- **[A keyboard without right Ctrl](https://github.com/mikwiseman/openramble/issues/193).** A person can click the key in the sentence on Home. In the [desktop preview](../../apps/desktop/tests/window-home.test.mjs), switching to left Ctrl changed the sentence and its accessible label in both Windows and Linux layouts. This verifies that the menu works once found. Check the real shortcut on each target OS separately. The [guide](../../docs/guide.md#the-key) now names the alternatives.
- **[An extra period in chat](https://github.com/mikwiseman/openramble/issues/235).** The report concerns Mac 0.57.2. [Chat style](https://github.com/mikwiseman/openramble/pull/253) now keeps capitals and drops the last full stop. [More clients](https://github.com/mikwiseman/openramble/pull/262) gained this behavior. Check [which app received the text](../../Packages/DictationCore/Sources/DictationCore/PromptMode.swift), the [tone rules](../../core/ramble-text/src/tone.rs) and the [tests](../../Packages/DictationCore/Tests/DictationCoreTests/ToneProfileTests.swift). A web chat can inherit the browser’s style. Ask which client and mode failed before changing every sentence.
- **[Words from the wrong person](https://github.com/mikwiseman/openramble/issues/149).** A contributor tested the bare Voice v3 command line on 85 synthetic clips. The engine wrote words for all 10 English bystander-only clips and none of six Russian ones. This was a different pipeline from the Mac app with an enrolled voice. Include a silent owner and count unwanted words per minute by language in every isolation test. A lower overall error rate can hide this failure.

In [the 0.70.0 examples](../../docs/release-notes/0.70.0.md), returning users can try the difference between “Only me” and “Everyone here” and see where to start a recording. A preview leaves the microphone and settings alone. The [feedback form](https://github.com/mikwiseman/openramble/issues/new?template=dictation.yml) asks for the outcome. A closed issue means a fix landed. Count a user success only when someone tries it and reports what happened.

## Keeping a long thought intact

- **Hands-free dictation.** [Finding the shortcut](https://github.com/mikwiseman/openramble/issues/352) and [waiting through a pause](https://github.com/mikwiseman/openramble/issues/353) came from the same reporter. [A contributed hint](https://github.com/mikwiseman/openramble/pull/354) puts the gesture beside the key. [Mac 0.70.0](https://github.com/mikwiseman/openramble/releases/tag/v0.70.0) shipped [#357](https://github.com/mikwiseman/openramble/pull/357). It explains how to finish, keeps the Fn warning visible and offers 2, 5, 10 or 30 seconds of quiet. A pause with no mic samples could carry an old timer into the next sentence. Reset the timer at both edges of a pause. Ask whether the speaker could finish a thought without holding a key.
- **Two notes in a row.** [0.70.1](../../docs/release-notes/0.70.1.md) keeps the last words with their own recording, even when the next note has started. Reproduce the delay with a blocked recognizer. Switch the speaker choice once and switch the microphone away and back before unblocking it. The recorded samples determine which voice to follow. On a missing section, show what needs another try and keep the sound. This tests the handoff in software. Check live microphone changes separately.

- **Large libraries.** Keep this fix separate. Reopening a 300-item library with rows 3, 151 and 300 selected worked locally on macOS 27. [The same revision on macOS 26](https://github.com/mikwiseman/openramble/actions/runs/52090157454/job/161074068254) retained one row. Require all three in the native table and the page model, including after a search. Preserve this check when comparing opening times. A later change preserved the choice through a long search and let a simulated click select a single row. All 44 local checks passed on macOS 27. Repeat on macOS 26 and try keyboard and VoiceOver during initial loading.

## Quiet voices and crowded rooms

**Test three microphones and lip movement together. Keep automatic selection off.** In a simulated moving room, 40 English speakers formed 20 pairs. The same 80 takes were scored under each condition. Each column below reports word errors per 100 intended words. The first microphone is the control. A simulated whisper is a processed recording of ordinary speech.

| Condition | One mic | Three mics | Change with three mics |
| --- | ---: | ---: | ---: |
| Ordinary speech, audio only | 20.98 | 16.34 | −4.64 |
| Ordinary speech, matched video | 20.57 | 14.61 | −5.96 |
| Simulated whisper, audio only | 78.67 | 81.77 | +3.10 |
| Simulated whisper, matched video | 77.85 | 81.52 | +3.67 |

With three mics, adding the matched video saved about 11% of the **remaining** speech errors in this simulation. The microphone change also increased output while the intended speaker was silent, from 113 words on five takes to 132 on six. Eleven simulated whispers went blank. A lower average error rate alone would have picked an unsafe default.

From one microphone to three with video, the same ordinary speech went from 20.98 to 14.61 word errors per 100 words. That is about 30% fewer errors in this simulation. It tells us to try a real café. We still need to test real whispers.

**The order of the speaker check can erase a potential gain.** On 27 December we replayed 20 pairs of [LibriSpeech test-clean](https://www.openslr.org/12/) readers. Each reader took a turn as the target and as the competing speaker. Two separate enrollment lines let 37 of 40 readers finish the lesson. We simulated a moving room with the competing voice 5 dB louder, then removed either speaker in turn. This trial used one raw channel as the control. We still need to compare against the normal Mac input.

| Speaker check before mixing | Raw channel | Three channels after raw approval |
| --- | ---: | ---: |
| Noisy, all enrolled readers, 518 intended words | 328 errors | 362 errors |
| Noisy, 16 readers with both outputs, 227 words | 63 errors | 71 errors |
| Target alone, 518 words | 11 errors | 10 errors |
| Target absent, 37 attempts | 16 unwanted words | 16 unwanted words on the same attempt |

A refusal costs every missed word. The raw pass blocked 19 readers in noise and 259 words with them. Even a perfect second pass could never reach the goal of at most 246 errors, a 25% reduction from 328. It also skipped 36 of 37 absent-speaker controls. In noise the difference was +6.56 errors per 100 words (95% interval −3.08 to +18.45, 10,000 resamples of whole pairs). The interval allows gains or losses. Seven newly missing endings and one bystander transcript rule out releasing this version.

**New readers, independent checks.** We then let the raw sound steer the array before requiring a transcript. We selected 40 different LibriSpeech dev-clean readers and tested the silent speaker first. At attempt 14 (13 enrolled), one mic produced 15 words when only the other person was speaking. The combined signal returned no words. Both passed the speaker check. A blank result cannot tell us why the words disappeared.

We stopped on that first false admission, before trying any target speech. This gives no estimate of accuracy for the new method. Before requiring two microphones or models to agree, measure the owner's correct words lost, newly silent attempts and missed endings alongside unwanted speech. Count errors across all eligible attempts, including an empty result.

**Separating both voices can make this worse.** A different two-recognizer trial on the same speech reduced errors from 25.00 to 12.37 per 100 by always separating speakers. Unwanted output on silent controls grew from 141 words on seven takes to 219 on eleven. Do not combine the gains from the two experiments.

**Voice filters need silence tests.** With TinyASR on both sides, GTCRN-Lock reduced matches to a nearby speaker’s unique words from 755 to 437 of 1,509. Target matches fell by 28, blank turns rose from 31 to 40, and a wrong voice profile still yielded text on 65 of 80 solo clips. A filter can reduce noise without reliably deciding who is speaking.

**The next comparison** needs synchronized real speech and genuine whispers, including owner silence, the wrong face, a covered camera, turning away and a group that wants everyone heard. Test each signal alone, then combinations, on identical takes. Report lost endings and unwanted words separately.

**Lips help a whisper when they bring a sentence of their own.** English whispers beside two talking colleagues, films in computed rooms, 13 people nobody had chosen anything on, read once: the English model alone 8.8 word errors per 100, the best way without a camera 7.3, one of three whole sentences (Voice Lock, English model, lips) picked by lips and English model 4.6. Searching ear and lips together for seconds brought only 4.3. With somebody else's mouth in the picture the same rule made 72 to 84 errors, so a mouth has to say what Voice Lock heard before it counts: of 153 such takes none got through. A fourth sentence, the English model following the person's voice, brings 8.7 instead of 12.7 beside a loud colleague on the 29 practice people it was chosen on, and 16.7 instead of 27.5 when the mouth was never seen before. See [the lip team](../lip-team-2026-12/README.md).

**Lips help somebody who talks aloud too, where there is only one microphone.** Louder colleagues beside the person, films in computed rooms, 45 people nobody had chosen anything on, read once: 21.3 to 13.2 word errors per 100 (38% fewer), 34 people better, 4 worse, and no harm in quieter rooms. With three aimed microphones Ramble has 6.6 there without a camera, and letting the English model listen once more for the person brought nothing sure (6.5), although 13 practice people had shown 10.8 to 5.2. Decide on new people, and on enough of them. [Table and doubts](../aimed-talking-2026-12/README.md)

**A long ramble has to be aimed too, piece by piece.** The network that aims a MacBook's three microphones hears half a minute, so longer takes were read from one microphone, and no count showed it, because all counts used short takes. 50 people nobody had chosen anything on, their own rambles of 36 to 62 seconds, computed rooms, read once: beside louder colleagues 40.7 to 12.1 word errors per 100 (24.1 to 33.0 fewer), all 50 people better; beside softer ones 25.1 to 6.0; alone 8.7 to 3.1. Where the person says nothing for 48 seconds, colleagues' words were written in 45 of 100 takes, now in none. Test a dictation app with takes as long as people really speak. [Table and doubts](../long-rambles-2026-12/README.md)

**A gain reaches nobody while the door before it stays shut.** The step above was in 0.77.0, but the same version opened the three microphones only for whispers, so whoever talks aloud beside others had one. Every test was green, because each looked at its own part. Ask of every counted gain which switch and which last take a person needs to get it. [Who gets it](../long-rambles-2026-12/README.md)

**A sign can go by the hum of the room.** The small network that aims was to say from one microphone whether others talk beside the person. In computed rooms it was right 132 of 132 times beside colleagues and wrong 2 of 113 times alone. In the real app it called every one of 8 people in a quiet room "beside others". The rooms had a louder hum wherever a person was alone, so the lessons and the count shared one giveaway: with a hum 34 dB under the voice, as in a quiet room, it is wrong 13 of 13 times. Before you trust a sign, change by hand everything that shouldn't matter. [Who gets it](../long-rambles-2026-12/README.md#who-gets-it)

**Five minutes of a person's own face teach a lip reader that person.** FLARE alone, no sound, ordinary English speech from free films, ten people nothing was chosen on: 28.4 to 24.7 word errors per 100 (3.7 fewer, range 2.0 to 5.8), nine of ten better. With 15 minutes 24.8 to 19.6, five of five better. The same lesson with a blank picture instead of the face brings nothing, 28.3, and a stranger's five minutes make it worse, 29.8. Not tried on whispers after such a lesson, on a laptop's camera, or together with the ear. The whole reader taught by 895 free films of other people: ordinary speech 34.9 to 31.8, 14 of 15 people better, whispers no better (free mouths 27.0 to 27.7). See [lessons for the lip reader](../lip-lessons-2026-12/README.md).

**Suppressing noise can erase a whisper.** In a small replay with the Core ML DeepFilterNet3 port and simulated three-channel inputs, all five noisy solo whisper cases became blank. Errors rose from 18 to 38. These were reused development clips. Compare alternative settings against the same unprocessed input before considering a live test.

**Reject the rule that both microphone paths must agree.** On [Edinburgh VCTK 0.92](https://doi.org/10.7488/ds/2645) the first reader to finish enrollment spoke 12 words. Alone, both paths got all 12. With a second voice 5 dB louder in a simulated room, the single channel had three errors. Requiring exact agreement with the three-microphone mix erased all 12 words. Stop at this first lost sentence as planned. Only one of four attempted enrollments succeeded, and the remaining 12 readers were never evaluated. This exposes a failure, without estimating its frequency. Test a warning that leaves the text editable next.

**Ask many sentences of one person before trusting a whisper check.** A whisper at a desk stands so little over the hiss of the microphone that the app's 11 dB over the room miss most of them. A softer sign (hardly any pitch, 5 dB over the room, twice within an hour) took nobody of 40 ordinary readers beside a computed loud fan for a whisperer while each read four sentences. With up to 60 sentences each, 20 an hour, it took 10 of 18. Letting a sentence with a clear pitch in between take the first sign back left 5, and 2 of those pass for a clear whisper by the older rule too. So this sign may offer the whisper lesson, once, and never touch a text. Counted on 1,038 sentences of LibriSpeech dev-clean, one made-up fan for each reader, 3 to 12 dB under the voice. No real fan was recorded.

## Who said what in a meeting

**One voice is many voices to a computer, and a paragraph is not one person.** 31 December, [test and tools](../who-said-what-2026-12/README.md). On eight recorded English meetings of four people about 30 of 100 words stood under the wrong name in 0.79.1. Four people had become 96 to 239 voices, and a paragraph with two people in it got one name. Joining stray bits of a voice to their person and parting a paragraph where somebody else takes over leaves 5.1 of 100 on the four meetings that had no part in choosing the rules (29.0 before), and 5.8 of 100 when they are cut into recordings of 5 minutes (26.4 before). The times of the words matter: parting by the length of the words alone leaves 13.1. Match the words on the page and the words with times as a whole: word by word, one that was heard differently puts the next ones out of step (7.7 instead of 5.7). The hardest stretch, quiet and with people talking at once, went through the app on a Mac: 24 of 100 there, 51 in 0.79.1. Repeat with Russian meetings and with real calls, which were not measured.

## When two recognizers disagree

On 80 English turns with 1,964 reference words and the intended speaker present, a vote across two recognizers and up to three audio inputs fixed one word and broke another. The original and the vote each made 475 errors. A Qwen3 0.6B check kept only the bad change (476 errors). Qwen3 4B Base rejected both (475). Keep the first draft. To earn a switch, a helper needs to reduce errors on previously unheard speech without adding bystander words. Count every changed word, including damage to correct text.

## Small speech models

On an M4 Pro, TinyASR ran offline at 58.6× real time across 120 public practice items, 293 seconds of audio, four threads, beam four, full context, language detection restricted to English and Russian. The comparison uses archived whole-app results, so it cannot isolate the model from preprocessing.

| Input | TinyASR | Archived Ramble output |
| --- | ---: | ---: |
| 40 English readings, 276 words | 20 edits | 10 edits |
| 40 Russian readings, 235 words | 7 edits | 1 edit |

Joining these readings into 40 bilingual cases gave 163 errors over 511 words on a single pass. Splitting near a pause reduced that to 141. Both recovered only 12 of 40 word pairs across the switch. Count the boundary directly. A convincing test needs spontaneous, same-speaker switches without an edit or a scripted pause.

A second reader sometimes blocks good corrections too. On an independent name test, agreement blocked five bad substitutions but preserved just one of eight useful changes. Include a dictionary-only control, incorrect hints and ordinary words that sound like names.

## Cleanup and commands

- **A cleaned phrase is still a phrase.** [0.70.2](../../docs/release-notes/0.70.2.md) checks the words just before a saved shortcut expands. Removing “um” can make the shortcut match. A later “Send it” from the shortcut must never authorize a keystroke. Check the [shared text tests](../../Packages/DictationCore/Tests/DictationCoreTests/TextPipelineTests.swift) and the [Mac destination](../../apps/macos/OpenRambleTests/AppStateTakeDestinationTests.swift) with a fake keyboard. Include a real, separate command to catch unnecessary refusals.

- **Punctuation.** On 128 English and 128 Russian sentences the existing pipeline matched the reference 156 times. Adding one missing final period reached 188, EmpirioLabs 192 and mmBERT 190. Scoring ignored case and repeated whitespace. On 96 authored, completely unpunctuated passages a period matched 18 versus 75 with EmpirioLabs. Choose the baseline that resembles the input. Keep the original question intent.
- **Optional rewriting.** The small Voice2Text specialist handled a currency correction but reversed a decision to print posters. It preserved 47 of 48 controls with the existing checks. One reversed instruction is enough to keep automatic rewriting off. Test corrections, retractions, negatives, numbers and unchanged text independently.
- **What a preview saves.** On 80 new fictional English notes we compared Qwen3.5 0.8B with the [Voice2Text specialist](models.md). Each saw the same prompt and words. The specialist with its checks fixed 10 of 40 messy notes exactly but changed formatting in 10 of 40 clean notes. Requiring a single deletion that could be previewed and undone preserved all 40 clean notes, with six exact repairs. The base model and agreement each gave three exact repairs with the same restriction. Six missed our goal of ten. Leave automatic editing off. Compare against the app’s existing cleanup first.

- **Speech versus action.** An action word can be a quote, a question or the remainder of a longer sentence after speaker filtering. Exercise the final keystroke as well as the text. Count unwanted send and delete operations separately. Use a fake destination. Keep destructive actions behind confirmation and ordinary dictation editable.

## Personal learning

Better transcription and better speaker selection are different outcomes. In an exploratory one-speaker comparison, a personalized voice reduced errors against a machine reference while admitting more bystander speech. A later fit also lost some of the gain. Keep model changes local and optional. Compare against both the shared model and the last good personal version on later sessions. See [earlier proposals](../know-you-2026-12/README.md) and [the next test](ideas.md#personal-learning).

- **A lesson on one's own lips, with the ear beside it.** Lips alone, 5 minutes of a person's films take 13 of 100 mistakes away. Once ear and lips vote, nothing of it is left for words spoken aloud: ten people beside colleagues, 16.2 wrong of 100 without a lesson, 15.9 after one (1.7 more to 2.0 fewer). It breaks nothing either. A gain of one part has to be counted again in the whole. See [lip lessons](../lip-lessons-2026-12/README.md#with-the-ear-beside-it).
- **A lesson from one's own whispers.** Five minutes of a person's whispered film took 11% of the wrong words away when the lips are read alone (28 people, 92 whispers, 45.7 to 40.6 of 100, range over people from slightly worse to clearly better). 20% was the line, so it missed, and Ramble offers no such lesson. A stranger's film made it worse. See [lip lessons](../lip-lessons-2026-12/README.md#do-somebodys-own-whispers-teach).
- **Russian for an English lip reader.** 60 hours of free Russian films taught FLARE to read Russian lips with 67.4 wrong words of 100, on 30 people whose voices no lesson had. 65 was the line, so it missed. 30 hours gave 73.9 and all 79.7 hours 66.4, so more film alone may not be enough while the eyes stay frozen. See [lip lessons](../lip-lessons-2026-12/README.md#russian-lips).
- **One model that hears and sees at once.** The English model with 11 million numbers of our own that carry FLARE's view of the lips into it, taught in five hours on 930 free talks. Alone it missed: beside loud colleagues 20.1 to 12.7 wrong words of 100, but a quiet room went from 2.3 to 4.4 and it wrote for a silent person. Asked only where Ramble's two English readings disagree it takes 39 of 100 mistakes away on practice whispers and harms nobody, and it passed one count on other people. Our engine writes as well as the graphics card with a file of 11.6 MB. Not in the app yet. A model that fails alone can still be the best voice in a vote. See [hears and sees](../hears-and-sees-2026-12/README.md).
- **An iPhone on the table as a second ear.** Joined with the Mac's sound it takes 16 to 23% of the wrong words away in noise. 25% was the line, and cleaning the Mac's sound alone gives as much, so it was dropped. Three microphones of one device, joined the same way, did better: 22.1 to 8.4 wrong words of 100 on a real table. See [second ear](../second-ear-2026-12/README.md).
- **A cleaner that keeps only the owner's voice.** With a stranger over the owner 12.7 to 7.8 wrong words of 100 in English and 23.1 to 16.9 in Russian, quiet rooms unharmed. One row, long Russian dictations, left out 1.9 more of the owner's words where 0.3 was allowed, so real dictations have to settle it. A plain C version is there, its weights aren't. See [voice cleaner](../voice-cleaner-2026-12/README.md).
