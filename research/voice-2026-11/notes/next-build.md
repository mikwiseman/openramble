# What makes a dictation app state of the art in November 2026, and where OpenRamble stands

Research notes, read on 30 November 2026. The question is what separates the best dictation apps from the rest apart from raw recognition accuracy, and where OpenRamble stands in each direction. Background noise is covered in `crowd-noise.md` and is left out here.

Every claim carries one of two marks. "Checked" means that the source was opened during this research and the fact was seen in the page, the paper or the source code. "Unchecked" means that the fact comes from a search summary or from a page that could not be opened. Five research passes ran in parallel, and I opened their saved pages again for most of the numbers that the ranked list depends on. The last section names the facts that I did not open again myself. A vendor's number is the vendor's own claim unless the row says that someone else measured it.

OpenRamble's side of each comparison comes from `README.md` as it stands on 30 November 2026. The speed figures are our own measurement on an M4 Pro, where half of all takes have their text 181 to 210 ms after the key is released and 95% have it within 500 to 600 ms.

## The gaps, ranked

I ranked the gaps by the strength of the evidence that people feel the difference, by the distance between OpenRamble and the best app, and by whether the work fits what we will not build. OpenRamble has no score on Voice Arena's clips yet. The 151 public clips make that measurement possible now, and it would give the size of gaps 1, 3, 7 and 9.

### 1. Hedges and restarts stay in the text

- **The best app.** Function Voice 1, Aqua Voice, Fireflies Talk, Willow Voice and Wispr Flow remove hedge words such as "I mean" and "kind of", and repeated starts such as "I think we, we should", with a language model in the cloud. On Voice Arena's clips with hedges, 65% to 77% of their drafts need no edit, and on clips with restarts 82% to 86% need none. Spokenly removes filler words with rules and without a rewriting model, and it gets 29% and 58%.
- **OpenRamble today.** Clean Verbatim removes "uh" and "um", short stutters such as "the the", restarts such as "a, uh, a", and whatever the person takes back with "scratch that". The README lists no rule for "like", "you know", "I mean" or "kind of", and none for an opening "Okay" or "So".
- **Evidence.** Hedges are the hardest kind of clip for 16 of the 19 tools on the board. The tools that write nearly word for word, which are ChatGPT, Claude, Cursor, Perplexity, Monologue, Superwhisper and Apple Dictation, get 0% to 9% on hedge clips and 10% to 46% on restart clips. The judges count a leftover hedge as an edit, and they do not count punctuation, capital letters or the form of a number.
- **On the device.** Yes, in part. Removing a hedge or a repeated start only deletes words, which is what Clean Verbatim already promises. Rules can cover repeated phrases and the hedges that people rarely mean. A word such as "like" is often meant, so its rule needs the same care as the German "um". A small model that only marks words for deletion would fit the device and the promise, because a model of that kind cannot write a new word (question 3).

### 2. Names and terms from the app the person is writing in

- **The best app.** Wispr Flow reads text from the focused area of the app, names on the screen and the text around a selection, and it uses them to spell names. The feature is on by default on the Mac and runs in the cloud. Granola does the same by default. VoiceInk does it on the device, where it reads the selected text, the clipboard and the text of the window, and the names it finds join the vocabulary. FluidVoice has the same kind of setting for its local cleanup model, off by default.
- **OpenRamble today.** The personal dictionary maps a sound to a spelling, the speech model leans toward the spellings in it, and a built-in list covers common technical terms. OpenRamble reads nothing from the app before it recognizes speech. With "Learn from your edits" on, it reads only the field it pasted into, after the paste.
- **Evidence.** In Voice Arena's published sample with the library name "Pydantic", six of the first ten apps misspelled the name. The judges count every wrong person name, product name and code name. A study of eleven streaming speech systems found that names are written correctly less often than other words. Google measured that a list of 150 terms cut the error rate on its test with those terms from 9.6% to 2.4%, and that a list of 3,000 terms raised the error rate on unrelated speech from 1.7% to 2.3%.
- **On the device.** Yes. The Accessibility permission that OpenRamble already holds lets an app read the value and the selected text of the focused field. The read fails or misleads in secure fields, in Chromium and Electron apps that have not turned their accessibility on, in Google Docs and in terminals that return the whole scrollback (question 4). The list given to the model has to stay short, because long lists cause false matches. The README's privacy section would have to change, because it says that OpenRamble reads no other field.

### 3. Exact text such as e-mail addresses, links, code names and numbers

- **The best app.** Aqua Voice gets 82% of its drafts on code clips through without an edit. On the device, Superwhisper's S1-mini and Spokenly's Cleanup 1 are language models of about 0.6 billion parameters, trained further to write digits, dates, times, money, e-mail addresses and links. FluidVoice has English rules for money and a local cleanup model.
- **OpenRamble today.** The README describes no formatting of numbers, dates, money, e-mail addresses or links. It says that cleanup leaves text in backticks, file paths and code identifiers alone, and that an exact dictionary entry applies there.
- **Evidence.** The judges require an e-mail address, a link, a file name, a version in code and a product name to match exactly. They accept an ordinary number in words or in digits. On code clips Apple Dictation gets 22% and Aqua Voice gets 82%. FluidVoice names better spoken number formatting among the highlights of its current release.
- **On the device.** Yes. NVIDIA's rule grammars for writing spoken forms as written forms have an Apache-2.0 license and cover English, Russian and Hebrew. A rule of that kind changes only the spoken form it matches, so it cannot reword a sentence.

### 4. Bluetooth microphones

- **The best app.** Handy's maintainer reports about 80 ms from the key press to an open microphone after a fix. FluidVoice keeps recording through a brief change of the AirPods audio route, and it warns when a Bluetooth microphone will lower the sound quality of the headphones. Wispr Flow recommends the built-in microphone and says that AirPods start slowly.
- **OpenRamble today.** The README says nothing about AirPods, about choosing a microphone, or about a microphone that changes during a take. We have not measured the time from the key press to the first recorded sample with AirPods.
- **Evidence.** Microphone problems are the fourth most common complaint in the three open issue trackers. A keyword count finds them in 209 of 2,358 issues, and 86 of those name AirPods or Bluetooth. Hacker News users report a wait of one to two seconds with AirPods.
- **On the device.** Yes. The work starts with a measurement.

### 5. Words on screen while speaking, and recognition before key-up on every take

- **The best app.** FluidVoice shows a live preview by default. It decodes the recording again every 0.6 seconds, and at stop it decodes only the unfinished tail. FluidVoice reports that a one-minute dictation was done about 0.04 seconds after the audio stopped on an M5 Max, for recognition alone. VoiceInk, Handy and Superwhisper added live text in 2026, and Aqua Voice offers it on its Max plan. Willow claims 190 to 230 ms for takes of any length.
- **OpenRamble today.** Half of all takes have their text 181 to 210 ms after key-up, and 95% have it within 500 to 600 ms. The README says that OpenRamble starts transcribing during a long dictation. It shows no words while the person speaks.
- **Evidence.** A public harness from a rival app maker measured local apps at a median of 123 to 324 ms and cloud apps at 587 to 630 ms, so OpenRamble's median is already in the fastest group. Wispr writes that its users expect text within 700 ms. A person can still feel the slowest 5% of takes and the lack of words on screen during a long take. I found no study that shows people prefer live text.
- **On the device.** Yes. Step 5 of `PLAN.md` already covers recognition while speaking.

### 6. An iPhone keyboard

- **The best app.** Wispr Flow, Aqua Voice and Willow Voice have dictated inside their own keyboards since 19 to 24 November 2026, so the person no longer jumps to the app and back. Their recognition runs in the cloud. FluidVoice's iPhone beta has a keyboard with a speech model on the phone.
- **OpenRamble today.** The iPhone app is not in the App Store. The person taps to record, and the words are copied for pasting. A take can start from the Dynamic Island, the Lock Screen, Control Center, the Action button, Siri and Shortcuts. There is no keyboard.
- **Evidence.** Of 300 posts in Wispr Flow's Reddit forum between 26 July and 30 November 2026, 49 mention the iPhone or its keyboard. The jump to the main app was the main complaint until the vendors removed it, and reviews of Typeless still complain about swiping back each time.
- **On the device.** Recognition can stay on the phone, in the app's own process. The author of KeyboardKit reports a memory cap of 60 to 70 MB for a keyboard extension, so the model cannot load inside the keyboard. The app would record in the background and the keyboard would insert the text. Recording inside the keyboard depends on a web view method that Apple's documentation does not describe, and Apple may close it.

### 7. Long drafts of a minute or more

- **The best app.** Function Voice 1 gets 70% of its long drafts through without an edit, and Wispr Flow gets 59%. Wispr Flow allows 20 minutes per take, keeps the audio for 14 days and can transcribe a failed take again from its History.
- **OpenRamble today.** A take can run longer than five minutes, and OpenRamble transcribes while the person speaks. The Library keeps the audio of recent takes and can recognize a take again. In our own test on one hour of English, 2.71% of the spoken words were missing.
- **Evidence.** Long drafts are the hardest kind of clip for all 19 tools, and Apple Dictation gets 0% on them. A lost or shortened take, most often a long one, is the second most common complaint in the open trackers, with 307 issues in the keyword count.
- **On the device.** Yes. The ten long clips in the public set would show where OpenRamble stands.

### 8. Learning from edits is off by default

- **The best app.** FluidVoice watches the field it pasted into for 30 seconds, finds a single corrected word and offers to save the pair. The feature is on by default and runs on the device. Granola shows a small notice with an undo when it adds a word. Wispr Flow, Typeless and VoiceInk also learn from corrections.
- **OpenRamble today.** "Learn from your edits" exists and is off by default. It reads the pasted field 8 seconds and 25 seconds after the paste.
- **Evidence.** Five of the twelve apps under question 4 learn from edits, and no vendor publishes how much the feature helps. FluidVoice's own test found that matching a learned word by its text did the work, and that matching it by its sound added almost nothing.
- **On the device.** Yes, and it already runs there. The gap is the default setting and the visible confirmation.

### 9. Corrections said in ordinary words

- **The best app.** Function Voice 1 and Wispr Flow resolve a spoken correction such as "Tuesday, no wait, Wednesday", and they get 80% on clips with self-corrections. Superwhisper's S1-mini and Spokenly's Cleanup 1 resolve corrections with a local model in English.
- **OpenRamble today.** "Scratch that" removes the sentence or phrase before it, in English only.
- **Evidence.** The bench never counts a kept self-correction as an error, so the effect on its score is small. Spokenly keeps the correction in the text and still gets 76% on those clips. In daily use the person has to delete the wrong half by hand.
- **On the device.** In part. Rules can resolve a correction that replaces a value with a value of the same kind, such as a day with a day, by deletion alone. The general case needs a language model that rewrites, which we will not use.

### 10. No public score on the dictation board

- **The best app.** Nineteen tools have a public score on Voice Arena's board, and Wispr Flow and Aqua Voice cite the board on their own sites. Willow now publishes a zero-edit rate from its own test. Apple Dictation is the only tool on the board that runs on the device, and it is last.
- **OpenRamble today.** The README publishes word error rates on FLEURS and recognition times. It has no score for drafts that need no edit.
- **Evidence.** A score on the board changes what a person who compares apps can find, and it changes nothing in the app. Voice Arena accepts requests through a form on the board.
- **On the device.** The app stays on the device. Scoring sends the drafts of public clips to a judge model through OpenRouter, so it needs an API key and uses nobody's own speech.

## Question 1. The Voice Arena Dictation Bench

All sources for question 1 were opened on 30 November 2026:

- The board at https://voicearena.com/dictation-bench, read in a browser because the page is drawn by script (checked).
- The white paper linked from the board, 78 pages (checked).
- The harness at https://github.com/VoiceArenaAI/Dictation-harness (checked).
- The scoring tool at https://github.com/VoiceArenaAI/AMEND (checked).
- The public clips at https://huggingface.co/datasets/VoiceArena/Dictation_Dataset (checked).

The board has grown since `crowd-noise.md` was written. The first version of the white paper covered ten apps on 761 clips. The version served on 30 November covers 19 tools on 759 clips, because Voice Arena added ten tools between 12 and 25 November and removed two clips after a review. Voice Arena also released 151 of the clips with their audio on 18 November, so the sentence in `crowd-noise.md` that the audio stays private no longer holds for that part.

### What the two measures count

Each clip has two references. The spoken text is what the speaker said, word for word, and the intended text is the message the speaker meant to send. A judge, which is a large language model, receives both references and the tool's draft. The judge returns the draft with the fewest edits that make it serve the same purpose as the intended text. Code then lowercases both texts, strips sentence punctuation from the edges of words, and counts the characters that differ.

- **Share of drafts that need no edit.** Voice Arena calls it ZER, the Zero Edit Rate. A draft counts when at least three of five judges make no edit. The judges are Claude Opus 5.5, GPT-6 Astra, Gemini 4 Argon, Muse Wonder and Kimi K3.1 Pro, each at its highest reasoning setting. Higher is better (checked, white paper sections 7.5 and 9.1).
- **Share of characters to change.** Voice Arena calls it AMEND. It is the number of character edits over all of a tool's drafts, divided by the number of characters in the judge's corrected texts. The board uses Claude Opus 5.5 alone for it. A long draft weighs more than a short one, and deleting an invented passage costs every character of the passage, so a few large failures can dominate the figure. Lower is better (checked, sections 7.5 and 11.1).

| The judge counts as an edit | The judge leaves alone |
|---|---|
| A wrong or misheard word | Different wording with the same meaning |
| Missing content, extra content and invented content | Punctuation and capital letters |
| A filler or hedge that the intended text left out, such as "like", "you know" or "I mean", and an opening "Okay", "So", "Oh" or "Well" | Line breaks, bullets, numbered lists and markdown |
| A wrong name, and a number or date with the wrong value | An ordinary number in words or in digits, when every digit is right |
| Anything that must be exact, such as a code identifier, a file name, a command, a version in code, an e-mail address, a link, and a product or proper name | Standard abbreviations, hyphens, contractions, and US or UK spelling |
| A wrong unit or a slang unit | A self-correction that the draft kept, with its cue words |

The table is from section 7.2 and Appendix B of the white paper (checked). The clips limit what the scores show. Speakers read every clip from a script in a quiet room, and the harness plays the file into each tool through a virtual audio device, so there is no noise and no physical microphone. The scripts contain no "um" or "uh", because readers cannot say them naturally from a script, so the bench gives no credit for removing those two words (checked, section 2.1).

### The ranking

The first ten apps and their first-round scores come from the earlier copy of the white paper that this program saved. The other columns come from the copy of 30 November. Tools with the same score share a rank.

| # | Tool | Drafts that need no edit, % | 95% interval | Characters to change, % | No edit on the 151 public clips, % | First round, no edit and characters |
|---|---|---|---|---|---|---|
| 1 | Function Voice 1 | 82.7 | 80.6 to 85.0 | 0.76 | 83.4 | not in the first round |
| 2 | Aqua Voice | 80.5 | 77.4 to 83.5 | 0.54 | 83.4 | not in the first round |
| 3 | Wispr Flow | 79.3 | 76.6 to 82.1 | 0.40 | 80.8 | 79.4 and 0.40 |
| 4 | Blurt, by AssemblyAI | 78.0 | 75.2 to 80.9 | 0.60 | 79.5 | not in the first round |
| 5 | Fireflies Talk | 76.8 | 73.3 to 79.9 | 1.49 | 77.5 | not in the first round |
| 6 | Willow Voice | 76.5 | 73.6 to 79.4 | 0.65 | 77.5 | 75.7 and 1.88, with an older version |
| 7 | Gemini | 75.8 | 72.1 to 79.1 | 1.23 | 76.2 | 75.8 and 1.22 |
| 8 | Spokenly | 73.8 | 70.3 to 77.2 | 0.64 | 75.5 | not in the first round |
| 9 | Granola | 71.9 | 68.9 to 74.9 | 1.03 | 73.5 | 71.7 and 1.04 |
| 10 | Kivi | 69.3 | 65.9 to 72.6 | 1.34 | 70.2 | not in the first round |
| 10 | Meta AI | 69.3 | 65.9 to 72.4 | 2.56 | 69.5 | 69.4 and 2.54 |
| 12 | Monologue | 64.3 | 60.6 to 67.8 | 1.03 | 65.6 | not in the first round |
| 12 | ChatGPT | 64.3 | 60.3 to 68.0 | 1.15 | 64.9 | 64.3 and 1.15 |
| 14 | Claude | 64.0 | 60.6 to 67.5 | 0.92 | 65.6 | 64.0 and 0.93 |
| 15 | Elchi | 63.6 | 60.6 to 66.6 | 1.69 | 63.6 | not in the first round |
| 16 | Superwhisper | 59.8 | 56.2 to 63.4 | 1.45 | 61.6 | 59.8 and 1.44 |
| 17 | Cursor | 54.7 | 50.9 to 58.4 | 1.52 | 55.6 | not in the first round |
| 18 | Perplexity | 52.7 | 49.3 to 55.9 | 1.85 | 53.0 | 52.7 and 1.85 |
| 19 | Apple Dictation | 34.5 | 31.1 to 38.0 | 2.60 | 35.1 | 34.6 and 2.60 |

All rows are checked against section 10.1 and section 10.6 of the white paper and against the board. The white paper adds the following about the ranking (checked, sections 5, 10.2 and Appendix C):

- Function Voice 1 and Aqua Voice are statistically tied for first place.
- Function Voice 1 is a keyboard for iPhone with no Mac app, so Voice Arena ran it through a build of the open-source Blurt app.
- Every tool except Apple Dictation recognized speech in the cloud.
- Spokenly ran without a rewriting language model. It sent the audio to ElevenLabs Scribe and applied its own filler removal and automatic numbers.
- Superwhisper ran in its default mode, with a cloud speech model and a cleanup model that is set to make the smallest possible changes.

### Which edits separate the top from the bottom

Punctuation, capital letters, paragraphs, list layout and the form of ordinary numbers separate nothing on this board, because the judges do not count them. The table shows the share of drafts that need no edit for each kind of clip, for the leaders, for the rule-based Spokenly, and for tools that write nearly word for word (checked, section 10.4).

| Tool | Hedges, 101 clips | Restarts, 125 | Self-corrections, 125 | Lists, 108 | None of these, 282 | Code, 123 | Long drafts, 56 |
|---|---|---|---|---|---|---|---|
| Function Voice 1 | 74.3 | 85.6 | 80.8 | 83.3 | 84.4 | 79.7 | 69.6 |
| Aqua Voice | 74.3 | 84.8 | 72.8 | 70.4 | 83.7 | 82.1 | 48.2 |
| Wispr Flow | 65.3 | 81.6 | 80.0 | 77.8 | 85.1 | 74.0 | 58.9 |
| Blurt | 53.5 | 59.2 | 76.0 | 75.9 | 86.5 | 74.8 | 55.4 |
| Willow Voice | 72.3 | 84.0 | 65.6 | 74.1 | 80.9 | 70.7 | 41.1 |
| Spokenly | 28.7 | 57.6 | 76.0 | 64.8 | 80.5 | 73.2 | 39.3 |
| Granola | 16.8 | 43.2 | 76.0 | 65.7 | 83.7 | 71.5 | 25.0 |
| ChatGPT | 1.0 | 24.0 | 67.2 | 57.4 | 77.3 | 67.5 | 37.5 |
| Superwhisper | 8.9 | 39.2 | 61.6 | 54.6 | 70.6 | 57.7 | 19.6 |
| Apple Dictation | 0.0 | 15.2 | 28.8 | 23.1 | 46.1 | 22.0 | 0.0 |

The kinds of edit rank as follows, from the widest spread to the narrowest:

- **Hedges and fillers.** The spread is 0% to 77%, the widest on the board. Hedges are the hardest kind of clip for 16 of the 19 tools. A tool that keeps "I mean" or "kind of" loses the draft.
- **Restarts.** The spread is 10% to 86%. In the published sample, the tools that kept a repeated "Can you" lost 8 characters and the draft.
- **Long drafts.** The spread is 0% to 70%, and long drafts are the hardest application for all 19 tools.
- **Exact names in code and technical text.** The spread on code clips is 22% to 82%. In the published "Pydantic" sample, the drafts with a misspelled library name needed 3 to 17 characters of edits.
- **Plain recognition.** On clips with none of the listed behaviours the spread is 46% to 87%, so wrong words and wrong names still separate tools when there is nothing to clean up. The recognition part belongs to the model program and is outside this note.
- **Self-corrections.** The spread is 29% to 81%. A kept correction costs nothing, so the tools differ mostly through the other errors on those clips.
- **Invented text.** Three tools sometimes answered a dictated request and did not type it. In the first round the paper counted 10 such drafts for Meta AI, 4 for Superwhisper and 2 for Willow Voice, and 71% of Willow's character edits came from 5 drafts (checked, first copy of the white paper, sections 10.2 and 10.5). A tool without a generating model cannot fail in that way.
- **Text on silence.** Only Kivi typed words on the five clips without speech (checked, section 10.5).

Word error rate does not predict the ranking. ChatGPT has 2.1% word errors against the spoken text and 64.3% of drafts that need no edit. Wispr Flow has 6.3% against the spoken text, because it removes words on purpose, and 79.3% (checked, section 10.5).

### Whether we can run it ourselves

We can run the 151 public clips. The run needs the following parts:

- **Clips.** The public set has 151 clips, 0.73 hours, 71 speakers, FLAC at 44.1 kHz, with the spoken text, the intended text and the domain of each clip. It is not gated, and its license is CC BY-NC 4.0 (checked, dataset card and Hugging Face API).
- **Harness.** It needs an Apple silicon Mac that is signed in, awake and unlocked, the `uv` tool, and the BlackHole 2ch virtual audio device. The app that runs the scripts needs Accessibility permission and permission to automate TextEdit and System Events. The Mac's automatic text corrections have to be off. The harness sends key presses and takes the front window, so it has to run on a Mac that nobody is using. Its license is MIT (checked, harness README).
- **A driver for OpenRamble.** The repository holds one Python driver for each of the first ten tools and none for OpenRamble. A driver starts and stops the tool and waits for a sign that the tool is listening. The published drivers use a link, a menu item, on-screen buttons or a key. The README names no link that starts a take in OpenRamble, so a driver would press the dictation key (checked for the harness, my inference for OpenRamble).
- **Judge.** The scoring tool installs with `pip install amend-va==0.2.1` and needs Python 3.11 or later. It calls the judge through OpenRouter, so it needs an OpenRouter API key in `OPENROUTER_API_KEY`. The default judge is `anthropic/claude-opus-5.5` at the highest reasoning effort. Any model that OpenRouter serves can be the judge, and the README warns that scores from different judges are not comparable. Batch mode costs about half. The tool's license is Apache-2.0, not MIT (checked, AMEND README).
- **The five-judge figure.** The scoring tool prints the share of drafts with no edit for one judge. The board's figure needs the same prompt run with all five judges. In the first round, Claude Opus 5.5 alone was within 1.2 points of the five-judge figure for each of the ten apps (my arithmetic from the table in section 10.3).
- **Volume.** In the first round Claude Opus 5.5 used 14.0 million input tokens and 8.0 million output tokens for 5,176 requests. The 151 public clips would therefore need about 0.4 million input tokens and 0.23 million output tokens for one judge (my arithmetic from section 8.1).

The scoring tool reads a table of texts, so it can also score drafts that were made by giving the audio files straight to a recognizer, without the virtual audio device. The README says that the `openramble` command writes the model's text without the app's dictionary or cleanup, so that route would measure the model alone unless a tool runs the app's whole text pipeline on a file. A score from files would help development and would not be comparable with the board, where every tool hears the clip through its microphone path.

The public clips should stay a test set. Voice Arena keeps 608 clips private so that no tool can be tuned to the whole benchmark, and rules tuned on the 151 public clips would make our own score on them meaningless.

The harness also records the time from the end of the tool's audio capture to the last change of the text. The board lists latency as "coming soon" (checked, harness README and board).

### Whether an app can ask to be included

An app can ask. The board has an "Add Your Model" button that opens a form with three fields, which are a work e-mail address, a company or lab, and a sentence about what is being built. The form says that Voice Arena will reply about evaluating the model on the bench (checked in the browser, nothing was sent). Voice Arena ran each tool at its default settings and chose a paid plan where the free plan uses a weaker model (checked, section 5). OpenRamble would be the second tool on the board that recognizes speech on the device.

## Question 2. Speed that people feel

### What each app does and what it publishes

| App | Live text while speaking | Recognition before the key is released | Published time from release to text | Source | Mark |
|---|---|---|---|---|---|
| Wispr Flow | No. Text appears after release | The vendor does not describe it | Wispr writes that users expect recognition and formatting within 700 ms of the end of speech. Baseten's case study says that the whole pipeline runs in under 700 ms | https://wisprflow.ai/research/technical-challenges and https://www.baseten.co/resources/customers/wispr-flow/ | checked |
| Aqua Voice | Realtime mode on the Max plan shows words live in Aqua's own toolbar, and the text lands in the app at the end. The default mode shows nothing until release | Realtime mode streams the audio | A median of 365 ms from release of the stop key to inserted text, in Aqua's own test of 12 trials on a Mac on 12 November 2026, with a range of 156 to 756 ms. Start in under 50 ms | https://aquavoice.com/llms.txt and https://aquavoice.com/realtime | checked |
| Willow Voice | Not stated | Not stated | The home page says text appears in as little as 200 ms. Willow's own benchmark gives 190, 200 and 230 ms for short, average and long dictations, without hardware, network or number of trials | https://willowvoice.com/ and https://willowvoice.com/blog/dictation-accuracy-zero-edit-rate-benchmark | checked |
| Superwhisper | A Realtime switch on the Pro plan shows words as the person speaks, with streaming models that include local Parakeet | With streaming models only | No time. The changelog for 2.16.2 says that the time to paste fell by 300 ms | https://superwhisper.com/docs/common-issues/realtime and https://superwhisper.com/changelog | checked |
| Typeless | No | Not described | None | https://www.typeless.com/help/quickstart/dictate | checked |
| FluidVoice | A Live Preview overlay, on by default | The app decodes the recording again every 0.6 s by default, every 0.2 s with Parakeet Flash and every 0.32 s with Nemotron streaming. At stop it decodes only the unfinished tail | The page for Fluid Speech Mini says that a simulated one-minute dictation finished about 0.04 s after the audio stopped on an M5 Max, for recognition alone | https://github.com/altic-dev/FluidVoice at commit e40db323, files `SettingsStore.swift` and `ASRService.swift`, and https://fluidvoice.com/labs/fluid-speech-mini | checked |
| Apple Dictation and SpeechAnalyzer | Yes. Dictation inserts text live. SpeechTranscriber offers early rough results that final results replace | Yes | Apple publishes no time | https://developer.apple.com/videos/play/wwdc2025/277/ and https://support.apple.com/guide/mac-help/use-dictation-mh40584/mac | checked |
| VoiceInk | A live transcript in its recorder since 1.70 of 9 February 2026, and with local Parakeet since 1.73 | Local streaming decodes again every 1.0 s, confirms a word after three passes agree, and decodes only the unconfirmed tail at stop | None | https://github.com/Beingpax/VoiceInk, files `WordAgreementEngine.swift` and `FluidAudioStreamingProvider.swift` | checked |
| Handy | Streaming models show committed and tentative text in the overlay since 0.9.0 of 1 July 2026 | Since 0.10.0 the other models cut a long recording at pauses, at about 30 s, and decode the pieces while the person speaks. A shorter take is decoded after stop | None | https://github.com/cjpais/Handy, files `policy.rs`, `live.rs` and `chunking.rs` | checked |
| Blurt, by AssemblyAI | No | The app opens its connection during speech and sends one request at stop. AssemblyAI's API can accept audio while the person talks | AssemblyAI publishes a median of 134 ms for short clips, for recognition and rewriting, without saying where it is measured | https://github.com/AssemblyAI/blurt and https://www.assemblyai.com/products/dictation | checked |
| OpenRamble | No | A long take is transcribed while the person speaks. In our journal, 264 of 292 takes were recognized only after key-up | A median of 181 to 210 ms and 95% within 500 to 600 ms, from key release to text, on an M4 Pro | `README.md` and `notes/our-research.md` | our own measurement |

No vendor describes recognition that guesses the end of a take before the key is released. Wispr and Willow do not describe their method at all.

### Measurements by someone other than the vendor

No neutral party has measured these apps. Every measurement below comes from the maker of a rival app or from one user.

| Who measured | Method | Result | Source | Mark |
|---|---|---|---|---|
| Talkify, a rival app, with a public harness | M4 Max, August 2026, one short phrase, 20 trials for each app, from key release to the final visible text | Medians were 123 ms for Talkify on Apple's SpeechAnalyzer, 189 ms for Spokenly with local Parakeet v3, 216 ms for Superwhisper with a local model, 324 ms for VoiceInk with Parakeet v3, 587 ms for Wispr Flow, 630 ms for Aqua Voice and 1,149 ms for MacWhisper with Whisper Large v3 Turbo | https://github.com/tornikegomareli/talkify-latency-bench | checked |
| Ira Voice, an app maker | M5 Max, 40 clips, time after the end of speech, without insertion | Apple's SpeechAnalyzer had a median of 125 to 132 ms and a 95% figure of 194 to 201 ms | https://dev.to/iravoice/apple-speechanalyzer-vs-whispercpp-a-40-speaker-mac-benchmark-40i4 | checked |
| Willow, about its rivals | September 2026, from the end of speech to text on screen, for short, average and long dictations, with no hardware or number of trials | Wispr Flow 400, 900 and 700 ms. Superwhisper 480, 700 and 900 ms. Aqua 550, 600 and 800 ms. Typeless 900 ms and more than 1,000 ms | https://willowvoice.com/blog/dictation-accuracy-zero-edit-rate-benchmark | checked |
| Yapper, an app maker | M3 Pro, 100 trials, from key release to the first character | Apple Dictation 760 ms and Wispr Flow 880 ms. The method is thin | https://yapper-web.pages.dev/blog/fastest-dictation-app-mac-2026/ | checked |
| A study of streaming speech services, which are not apps | A test client streams audio at the speed of speech and measures the wait from the end of the audio to the final text | Median waits of 313 to 760 ms across the systems. Several of them finalize text during speech on 83% to 99% of messages | https://arxiv.org/abs/2611.16919, section 5 and appendix D.1 | checked |

### What the numbers mean for OpenRamble

OpenRamble's median wait is in the same range as the fastest local apps in the Talkify measurement and below every cloud app in it. The measurements used different Macs and different phrases, so the comparison is approximate. The remaining differences are the slowest 5% of takes, the wait after a long take that was not yet transcribed at key-up, and the absence of words on screen while the person speaks. FluidVoice and VoiceInk reach a short wait after long takes with the same method, which is to decode the recording again at a fixed interval and to decode only the tail at stop.

## Question 3. Text that needs no editing

### Apps that format on the device

| App | What it formats without the cloud | How | Source | Mark |
|---|---|---|---|---|
| Apple Dictation | Commas, periods and question marks, spoken punctuation and "new paragraph". In macOS 27 a model on the Mac improves spelling, punctuation and capital letters, in English only, on a Mac with an M3 or later and 12 GB of memory. Apple documents nothing about digits, dates or e-mail addresses | Apple's own models | https://support.apple.com/guide/mac-help/use-dictation-mh40584/mac | checked |
| Apple SpeechAnalyzer | DictationTranscriber has options for punctuation and emoji. SpeechTranscriber has an option only for polite replacements of offensive words. Neither page mentions numbers or dates | Apple's own models | https://developer.apple.com/documentation/speech | checked |
| FluidVoice | English rules write money with its symbol and handle spoken punctuation and a few fixed phrases. A local model named Fluid 1.1 removes fillers and false starts and formats lists. Its two sizes, Ripple and Splash, are about 600 MB and 750 MB, and both are research previews | Rules and a local model | https://github.com/altic-dev/FluidVoice, release 1.6.13 | checked |
| VoiceInk | Rules remove a filler list, split paragraphs, fix spacing and capital letters at insertion, and replace words. Numbers and dates need a language model, which can be VoiceInk Refine V1 on the Mac. Refine V1 is Qwen3.5-2B trained further, 1.06 GB, English, for Apple silicon with 16 GB | Rules, and an optional local model | https://github.com/Beingpax/VoiceInk and https://huggingface.co/beingpax/VoiceInk-Refine-V1 | checked |
| Handy | Rules match custom words by spelling distance and sound, remove fillers by language and collapse stutters. Handy has no rules for numbers and ships no cleanup model. An optional step sends the text to a cloud model, to Apple Intelligence or to a local server | Rules | https://github.com/cjpais/Handy | checked |
| Superwhisper | S1-mini writes punctuation, capital letters, numbers, dates, times, money and e-mail addresses, removes fillers, resolves self-corrections and formats lists. It is Qwen3-0.6B trained further, 596 million parameters, 462 MiB, English only, on the Pro plan. The weights are public under Apache 2.0 with a clause about the name | A local language model | https://huggingface.co/superwhisper/s1-mini | checked |
| Spokenly | Local Model Cleanup is off by default. Spokenly Cleanup 1 removes fillers and repeats, resolves spoken corrections and writes punctuation, capital letters, digits, e-mail addresses and links. It is Qwen3-0.6B-Base trained further, Apache-2.0, 768 MB on disk and about 600 MB in memory. One or two sentences take about 0.2 s, and several hundred words take 5 to 15 s. It is best in English, weaker in Russian and five other languages, and has no Hebrew | A local language model | https://spokenly.app/docs/local-model-cleanup and https://huggingface.co/spokenly/cleanup-1 | checked |
| MacWhisper | No cleanup model of its own. A dictation prompt goes to a service the person chooses, which can be local | The person's own model | MacWhisper release notes | checked |
| Willow Voice | An offline mode exists on Mac and iPhone. Willow does not document what it formats offline | Not documented | https://willowvoice.com/ | checked |
| OpenRamble | Clean Verbatim deletes fillers, stutters, restarts and "scratch that". "New paragraph" and a pause of about a second and a half start a paragraph in writing apps. The README describes no formatting of numbers, dates, money, e-mail addresses or lists | Rules | `README.md` | checked |

On the device, the most complete formatting in November 2026 comes from a language model of about 0.6 billion parameters that was trained further for the task, and it works in English first. A model of that kind writes the whole text again, so it can change a word, and no vendor publishes how often its model does. FluidVoice does not use the rule library of FluidInference, which is a different organisation with a similar name (checked, FluidVoice's dependencies).

### Open rule sets and models

Inverse text normalization means writing a spoken form such as "three thirty pm" in its written form, "3:30 PM". The first four rows are rule sets for it, and the other rows are models for punctuation and capital letters.

| Name | What it does | Size and speed | English, Russian, Hebrew | License | Source | Mark |
|---|---|---|---|---|---|---|
| NVIDIA NeMo-text-processing | Rule grammars for inverse text normalization. A script exports them as grammar files that run without Python | Small. The compiled English grammar in the Rust port is about 0.45 MB compressed | English yes. Russian yes, with numbers, dates, time, money, measures, phone numbers and e-mail. Hebrew yes, with numbers, dates, time and measures | Apache-2.0 | https://github.com/NVIDIA/NeMo-text-processing | checked |
| FluidInference text-processing-rs | A Rust port of the NeMo grammars with Swift and C bindings | About 8 MB for each processor type, plus 12 MB of grammars. A sentence takes 1 to 25 ms | English yes. Russian no. Hebrew no | Apache-2.0 | https://github.com/FluidInference/text-processing-rs | checked |
| sherpa-onnx | A C++ runtime that loads any rule grammar file | Only a Chinese number grammar of 26 KB is published | A grammar for each of the three would have to be supplied | Apache-2.0 | https://github.com/k2-fsa/sherpa-onnx | checked |
| WeTextProcessing | Rule grammars with a C++ runtime | Small | The package covers Chinese, English and Japanese. The source tree also has Russian and Hebrew | Apache-2.0 | https://github.com/wenet-e2e/WeTextProcessing | checked |
| sherpa-onnx online punctuation, English | Punctuation and capital letters, streaming | A 30.7 MB archive | English only | Apache-2.0 | https://github.com/k2-fsa/sherpa-onnx, release tag `punctuation-models` | checked |
| 1-800-BAD-CODE punct_cap_seg_47_language | Punctuation, capital letters and sentence breaks | 233 MB as ONNX | English yes. Russian yes. Hebrew no | Apache-2.0 | https://huggingface.co/1-800-BAD-CODE/punct_cap_seg_47_language | checked |
| 1-800-BAD-CODE xlm-roberta_punctuation_fullstop_truecase | The same three tasks | 1.11 GB as ONNX | English yes. Russian yes. Hebrew no | Apache-2.0 | https://huggingface.co/1-800-BAD-CODE/xlm-roberta_punctuation_fullstop_truecase | checked |
| RUPunct, in three sizes | Punctuation and capital letters | 711, 340 and 117 MB | Russian only | MIT | https://huggingface.co/RUPunct | checked |
| kontur-ai sbert_punc_case_ru | Period, comma, question mark and capital letters | 852 MB | Russian only | Apache-2.0 | https://huggingface.co/kontur-ai/sbert_punc_case_ru | checked |
| verbit hebrew_punctuation | Punctuation | 559 MB | Hebrew only | Apache-2.0 | https://huggingface.co/verbit/hebrew_punctuation | checked |
| Silero text enhancement v2 | Punctuation and capital letters | 91.7 MB | English yes. Russian yes. Hebrew no | CC BY-NC-SA, so not for commercial use | https://github.com/snakers4/silero-models | checked |
| Parakeet TDT 0.6B v3 | The model card promises punctuation and capital letters and does not mention digits | 627 million parameters | English yes. Russian yes. Hebrew no | CC BY 4.0 | https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3 | checked |

Speed is published for almost none of the punctuation models. Dicta publishes no Hebrew punctuation model (checked on its Hugging Face list).

### Published measurements of a small local model that fixes punctuation and numbers without changing the words

One paper measures both the gain and the rate of changed words for models of about 2 billion parameters. It is a WNUT 2025 paper on Latvian transcripts, https://aclanthology.org/2025.wnut-1.15 (checked, tables 2 and 3). The F1 scores and the added word error rate below are for clean transcripts.

| Model | Punctuation F1 | Capital letters F1 | Utterances with a changed word | Word error rate added |
|---|---|---|---|---|
| gemma-2-2b-it, trained further | 81.6 | 88.3 | 1.7% | 0.4 |
| EuroLLM-1.7B, trained further | 82.8 | 89.6 | 2.7% | 0.4 |
| GPT-4o, not trained further | 80.5 | 86.4 | 16.4% | 3.0 |
| XLM-RoBERTa tagging model | 77.4 | 84.3 | 0.0% | 0.0 |

A tagging model labels each word and writes none, so it cannot change a word, and it scored 4 to 5 points lower on punctuation than the trained language models. The authors report that training cut the rate of changed text by about ten times. Other findings are thinner:

- Superwhisper's model card for S1-mini reports 94.8% token accuracy on 7,519 held-out English cases and gives no rate of changed words (checked, https://huggingface.co/superwhisper/s1-mini).
- A paper on punctuation with LLaMA uses a forward pass without generation, reports a speedup of 19.8 times, and says that the method cannot invent text because it generates none (checked from the abstract, https://arxiv.org/abs/2408.11845).
- A paper on removing disfluencies from Switchboard finds that small models delete fluent words more often than large models (checked, https://arxiv.org/abs/2509.20321).
- GSR-Bench, the paper that Voice Arena cites, tests Chinese speech models and not a local text editor. For recognition followed by a language model, its judge rated readability higher, from 4.02 to 4.71, and fidelity lower, from 4.86 to 4.80 (checked, https://arxiv.org/abs/2610.41292).

I found no published rate of changed or invented words for any cleanup model that ships in a dictation app, and no measurement of local cleanup in Russian or Hebrew.

## Question 4. Knowing the person's words

### What each app does

| App | Dictionary | Learns from edits after the paste | Reads the screen, the field or the clipboard | Contacts | Where it runs | Source | Mark |
|---|---|---|---|---|---|---|---|
| Wispr Flow | Words with one correction each, import of up to 1,000, synced | Yes. A corrected spelling is added | Context Awareness is on by default on Mac and Windows. It reads text from the focused area, names on screen and text around a selection. A screenshot option is off by default. It skips standard password fields and banking apps | No | Cloud | https://docs.wisprflow.ai/articles/4678293671-feature-context-awareness and https://docs.wisprflow.ai/articles/4052411709-teach-flow-your-words-with-the-dictionary | checked |
| Superwhisper | Vocabulary hints sent with the audio, and exact replacements. The docs advise a short list | No | For each mode it can read the selected text, the clipboard, the text of the field and the window title, and it gives them to the language model step | No | Local or cloud | https://superwhisper.com/docs/get-started/interface-vocabulary.md and https://superwhisper.com/docs/common-issues/context.md | checked |
| Aqua Voice | Dictionary and replacements | Not documented | Deep Context takes one screenshot at the start, extracts words and does not keep the image. It is off by default | No | Cloud | https://aquavoice.com/deep-context | checked |
| Willow Voice | Personal and team terms | The site names an auto-learning dictionary. The method is not described | Optional. It reads small pieces of text around the cursor | Google Contacts, optional, for invitations and not for recognition | Cloud | https://willowvoice.com/privacy-policy | checked |
| Typeless | Manual entries and CSV import | Yes. Corrected words appear in a list of automatically added words | The name of the app and relevant text within it | No | Cloud | https://www.typeless.com/help/quickstart/history-and-dictionary | checked |
| Granola voice typing | 300 terms, and replacements | Yes. It watches the field briefly after pasting, checks the fixed word in the cloud, and shows a notice with an undo | Smart context is on by default. It reads text around the cursor, the selection, nearby text, the window title and the address of the page. It takes no screenshots and skips password fields | No | Cloud | https://docs.granola.ai/help-center/voice-typing/spelling-names-and-terms.md | checked |
| VoiceInk | Vocabulary and replacements, and a matcher by sound after decoding | Yes. It observes the pasted field for 60 seconds and offers at most 3 suggestions for each paste | The selected text, the clipboard, and a screenshot of the window read by Apple's text recognition. Names from it join the vocabulary | No | On the device | https://github.com/Beingpax/VoiceInk/tree/main/VoiceInk/Features/Dictionary/AutoLearn | checked |
| FluidVoice | Names, terms and replacements, and vocabulary boosting for Parakeet | Yes, on by default. The next part describes it | A screen context setting, off by default. When recording starts, the app reads the text before the cursor and the text of the window, through Accessibility or text recognition, for its local cleanup model | No | On the device | https://github.com/altic-dev/FluidVoice at commit e40db323 | checked |
| Handy | Custom words, matched after decoding by spelling distance and sound | No | No | No | On the device | https://github.com/cjpais/Handy/blob/main/src-tauri/src/audio_toolkit/text.rs | checked |
| Apple Dictation | None for Dictation. Apple's speech API accepts at most 100 phrases as context | Not documented | Not documented | Yes. Apple says that contact names, nicknames and relationships may be used | On the device where Settings says so | https://www.apple.com/legal/privacy/data/en/ask-siri-dictation/ and https://developer.apple.com/documentation/speech/sfspeechrecognitionrequest/contextualstrings | checked |
| MacWhisper | Find and replace only | No | No | No | The person's own model | https://macwhisper.helpscoutdocs.com/article/37-find-and-replace-in-transcriptions | checked |
| Spokenly | A field of key terms for each cloud model, and replacements | No | Switches for the app name, the clipboard, the selection, the text before and after the cursor, and the address of the page | No | Cloud by default, local as an option | https://spokenly.app/llms-full.txt | checked |
| OpenRamble | Sound and spelling pairs. The model leans toward the spellings. A built-in list of technical terms. Import and export | Yes, off by default. It reads the pasted field 8 and 25 seconds after the paste | No | No | On the device | `README.md` | checked |

Reading context from the app is the default in Wispr Flow and Granola, and all cloud apps send that text to their servers. VoiceInk and FluidVoice show that learning from edits and reading context both run on the device.

### How FluidVoice learns spellings from edits

I read the source at commit e40db323 of 28 November 2026 (checked). The files are `AutomaticDictionaryCorrectionTracker.swift`, `AutomaticDictionaryCorrectionDetector.swift`, `DictionaryCorrectionEditPolicy.swift` and `SettingsStore.swift`.

- The setting is on unless the person turns it off.
- After a paste, the app finds the focused element through Accessibility. It stops if the element is a secure text field or if its text is longer than 100,000 characters.
- The app reads the element's text and finds the pasted text in it, with up to 20 tries that are 50 ms apart.
- The app registers an Accessibility observer on the element for a changed value, a changed selection and a changed focus. It watches for 30 seconds after an ordinary dictation.
- When the text changes inside the pasted part, the app finds the changed span by the common start and the common end of the old and new text, and it widens the span to whole words.
- It keeps a pair only when both sides are a single word of at most 40 characters. It drops English changes of form, such as a plural or an "-ing" ending. It keeps a change of capital letters alone, as a brand name.
- It shows a suggestion after a delay of 3 seconds by default. The person can accept, ignore or dismiss it. A dismissed pair is not offered again for 7 days.
- A pair that is already a dictionary entry is not offered.

FluidVoice also has an experimental feature that stores the audio of the corrected word and searches later recordings for the same sound. The README of its evaluation tool reports the result on a small multilingual set. Matching by text gave 19 true and 2 false replacements, matching by sound gave 3 true and 1 false, and the combination was no better than text alone (checked, `tools/DictionaryLearningEvaluation/README.md`).

OpenRamble's version differs in three ways. It is off by default, it reads the field twice at fixed times where FluidVoice reacts to each change, and the README describes no prompt that the person confirms.

### What macOS lets an app with Accessibility permission read

| Fact | Source | Mark |
|---|---|---|
| The value attribute holds the contents of an editable field. Editable text also has to offer the selected text, the selected range and the number of characters. A parameterized attribute returns the text of a range | https://developer.apple.com/documentation/applicationservices/kaxvalueattribute | checked |
| A secure text field has its own subrole. WebKit returns one bullet for each character of a password input. A password field that a web page or app built itself and did not mark as secure reads as normal text | https://developer.apple.com/documentation/applicationservices/kaxsecuretextfieldsubrole and https://github.com/WebKit/WebKit/blob/main/Source/WebCore/accessibility/AccessibilityNodeObject.cpp | checked |
| What a native secure text field returns as its value | not found | unchecked |
| Chromium keeps accessibility off by default. Chrome turns the full mode on for VoiceOver or when another tool sets `AXEnhancedUserInterface` on the app | https://github.com/chromium/chromium/blob/main/docs/accessibility/overview.md | checked |
| An Electron app exposes its text after another tool sets `AXManualAccessibility` on the app element | https://github.com/electron/electron/blob/main/docs/tutorial/accessibility.md | checked |
| Setting `AXEnhancedUserInterface` has side effects. Window moves animate and report wrong frames, and Chromium starts expensive work. The window manager Rectangle turns the attribute off while it moves a window | https://github.com/rxhanson/Rectangle/blob/main/TerminalCommands.md | checked |
| Google Docs draws its text on a canvas, and its screen reader support has to be turned on | https://workspaceupdates.googleblog.com/2021/05/Google-Docs-Canvas-Based-Rendering-Update.html and https://support.google.com/docs/answer/6282736 | checked |
| Wispr lists more limits in browsers. A selection across two blocks in Chrome, Arc or Slack cannot be read, a very large field gives no usable context, and an empty editor in Safari or Firefox gives no page text | https://docs.wisprflow.ai/articles/4678293671-feature-context-awareness | checked |
| Ghostty exposes a text area whose value is the whole screen and the scrollback | https://github.com/ghostty-org/ghostty/pull/7601 | checked |
| iTerm2 exposes the last 1,000 lines by default, and its settings say that accessibility can make it slow | https://github.com/gnachman/iTerm2/blob/master/sources/Settings/iTermAdvancedSettingsModel.m | checked |
| A developer reported in 2022 that Warp offers no standard accessibility text | https://github.com/warpdotdev/Warp/discussions/1704 | checked |
| The behaviour of Apple's Terminal | not found | unchecked |
| An app can set a timeout for Accessibility calls. VoiceInk uses 0.1 to 0.2 seconds | https://developer.apple.com/documentation/applicationservices/1459345-axuielementsetmessagingtimeout | checked |
| While any process has Secure Event Input on, keyboard events do not reach event taps. Apple's note covers keyboard events only | https://developer.apple.com/library/archive/technotes/tn2150/_index.html | checked |

### Published measurements of biasing toward a list of terms

| Paper | Model | Source and number of terms | Gain | Harm | Source | Mark |
|---|---|---|---|---|---|---|
| Google, biasing with Knuth-Morris-Pratt matching | Transducer | Lists of 150, 600 and 3,000 terms | Word errors on the biased test fell from 9.6% to 2.4%, 2.7% and 3.6% | Word errors on unrelated speech went from 1.7% to 1.7%, 1.8% and 2.3% | https://arxiv.org/abs/2310.00178 | checked |
| Meta, deep biasing with a prefix tree | Transducer | Lists of 100, 500, 1,000 and 2,000 terms, and contact lists of 876 names on average | Errors on the biased words fell from 30.6% to 14.1%, 15.1%, 17.2% and 18.9% | Errors on other words stayed flat | https://arxiv.org/abs/2104.02194 | checked |
| NVIDIA, word spotting with CTC | Hybrid transducer and CTC | 100 phrases, and 1,000 with distractors | For the transducer, the score for finding the phrases rose from 0.44 to 0.87 and word errors fell from 13.06% to 9.90% | Precision fell from 0.98 to 0.89, and decoding time rose from 9 to 21 seconds | https://arxiv.org/abs/2406.07096 | checked |
| NVIDIA, phrase boosting on the GPU | CTC, transducer and attention models | Lists of 200 to 20,000 phrases | The score for finding the phrases rose by 8 to 10 points with greedy decoding | From 200 to 20,000 phrases the score fell from 81.1 to 78.4 and word errors rose from 9.86% to 11.42% | https://arxiv.org/abs/2508.07014 | checked |
| Apple, personalization of a CTC model | CTC | The person's contacts | Errors on contact names fell from 7.18% to 4.25% | Up to 0.75% more errors, in relative terms, on other speech | https://arxiv.org/abs/2310.09988 | checked |
| SlideSpeech | CTC with attention | 50 keywords read from slides | Errors on the keywords fell from 12.70% to 9.32% | None reported | https://arxiv.org/abs/2309.05396 | checked |
| ScreenASR-Bench | Speech models that take the screen as extra input | 2,002 test cases | Recall of the key words rose from 48.18% to 62.20% | Word errors improved from 6.02% to 5.19% | https://arxiv.org/abs/2610.16260 | checked |

A list of up to a few hundred terms gives a large gain with little harm, and a list of thousands starts to cause false matches. I found no paper that uses the text of a phone or desktop screen as a bias list for a transducer. ScreenASR-Bench is the closest, and its models read the screen as input and do not use a list. NVIDIA's documentation for phrase boosting states no maximum list size (checked, https://docs.nvidia.com/nemo/speech/latest/asr/asr_customization/word_boosting.html).

## Question 5. What reviews and users praise or complain about

### The five most common complaints

The counts come from a keyword search over all 2,358 issues in the trackers of Handy (886), VoiceInk (718) and FluidVoice (754), in any state, up to 30 November 2026. A count includes feature requests, and one issue can match several themes, so the counts show the order of the themes and not exact sizes (checked, through the GitHub API).

| # | Complaint | Issues | Examples | What the best app does | What OpenRamble's README says |
|---|---|---|---|---|---|
| 1 | The text does not land. The paste fails, an old clipboard item is pasted, or the clipboard is overwritten | 365 | https://github.com/cjpais/Handy/issues/502 is Handy's most commented issue, with 94 comments, and is open. https://github.com/altic-dev/FluidVoice/issues/1273 and https://github.com/Beingpax/VoiceInk/issues/1000 are open | FluidVoice 1.6.13 leaves text that was not delivered on the clipboard. Superwhisper restores the earlier clipboard unless the paste failed | Words that cannot be pasted wait on the panel with the reason and one action. The clipboard comes back after the paste, images included. The dictated text stays off Universal Clipboard |
| 2 | A dictation is lost or cut short, most often a long one | 307 | https://github.com/cjpais/Handy/issues/783 and https://github.com/altic-dev/FluidVoice/issues/1304 | Wispr Flow warns at 19 minutes and stops at 20. It keeps the audio for 14 days and can transcribe again from History | Takes can run longer than five minutes. History keeps the audio of the last 5 to 50 takes and can recognize a take again. Audio is saved after a technical failure, up to 10 files for 7 days |
| 3 | Crashes, hangs and things that break after an update | 281 | https://github.com/Beingpax/VoiceInk/issues/700 and https://github.com/altic-dev/FluidVoice/issues/665 | FluidVoice verifies updates, keeps a recovery copy and offers earlier builds | An update installs only after a click. The README describes no way back to an earlier build |
| 4 | The microphone. A Bluetooth microphone starts late, the first words are lost, or the device changes | 209 | https://github.com/cjpais/Handy/issues/1283, with 32 comments, and https://github.com/Beingpax/VoiceInk/issues/996 | Handy's maintainer reports about 80 ms to an open microphone after the fix. FluidVoice 1.6.9 keeps recording through a brief change of the AirPods route | Nothing about Bluetooth or about a change of microphone |
| 5 | The key. The shortcut fails, fires by mistake or stays stuck | 156 | https://github.com/cjpais/Handy/issues/96, with 65 comments, and https://github.com/Beingpax/VoiceInk/issues/735 | Handy 0.9.5 warns when Secure Input blocks the key and falls back. VoiceInk 2.25 added recovery of the shortcut | Seven keys to choose from, and Escape cancels a take. The README says that a password field does not stop a paste. It says nothing about the key while Secure Input is on |

All rows are checked in the trackers and release notes. Complaints 1, 2 and 4 also appear outside the trackers. Hacker News users report a wait of one to two seconds with AirPods (checked, https://news.ycombinator.com/item?id=46630138). One user measured that a missed release of Right Option made Wispr Flow swallow 145 presses of the space bar in ten minutes (checked, https://wensenwu.com/thoughts/wispr-flow-investigation).

### The other themes

| Theme | Evidence | Mark |
|---|---|---|
| AirPods and sound quality | 86 issues. Wispr's help says that music can drop to call quality when a headset microphone records, and that restoring the output on a Mac can lag several seconds. FluidVoice 1.6.6 added a warning about the drop in quality | checked, https://docs.wisprflow.ai/articles/7231650589-auto-mute-music-while-dictating-on-macos-how-audio-detection-works |
| A microphone that changes during a take | 96 issues. In Handy, changing the microphone during a recording discards the audio | checked, https://github.com/cjpais/Handy/issues/2449 |
| Length limits | Wispr allows 20 minutes on a desktop and 5 minutes in the iPhone keyboard. Apple Dictation has no limit and stops after 30 seconds of silence | checked, https://docs.wisprflow.ai/articles/4841123325-longer-dictation-sessions-now-up-to-20-minutes and https://support.apple.com/guide/mac-help/mh40584/mac |
| Memory, processor and battery | 58 issues about memory and 33 about the processor, the battery or the fans. One FluidVoice issue reports a 3.4 GB model that stays in memory and freezes Macs with 8 GB. One VoiceInk issue reports 100% processor use while idle | checked, https://github.com/altic-dev/FluidVoice/issues/548 and https://github.com/Beingpax/VoiceInk/issues/642 |
| The first take after a pause | 50 issues. One VoiceInk issue reports 45 to 55 seconds for the first dictation after idle time, and one Handy issue reports a reload of 70 seconds | checked, https://github.com/Beingpax/VoiceInk/issues/1003 and https://github.com/cjpais/Handy/issues/1841 |
| Permissions and first setup | 98 issues. Handy 0.10.1 reset its permissions and 0.10.2 reverted the change | checked, https://github.com/cjpais/Handy/issues/2546 |
| Paste into particular apps | 39 issues about terminals, 17 about remote desktops and 9 about password fields or Secure Input | checked, for example https://github.com/altic-dev/FluidVoice/issues/479 |
| The wrong language, or mixed languages | 94 issues | checked, for example https://github.com/cjpais/Handy/issues/1572 |
| Text invented on silence | 85 issues, such as a "thank you" that nobody said. Handy 0.10.1 now tells the person when the microphone sent only silence | checked, https://github.com/altic-dev/FluidVoice/issues/762 |
| Price and word limits | Of 53 low-star reviews of Typeless in the App Store, 14 are about price or limits. Typeless costs 30 USD a month, and Wispr Flow Pro costs 15 USD a month or 12 USD a month when paid by the year | checked, App Store review feed and vendor pricing pages |
| Privacy | 133 issues. One FluidVoice issue objected to telemetry in an app described as fully local. An investigation of Wispr Flow in April 2026 reports tracking of apps and addresses, reading of the accessibility tree and hourly uploads | checked for the sources, the findings are the authors' claims, https://github.com/altic-dev/FluidVoice/issues/180 and https://wensenwu.com/thoughts/wispr-flow-investigation |
| Cold start of the Mac app, and onboarding quality | No review was found that compares onboarding across apps | not found |

OpenRamble's README already answers several of these themes. The model stays loaded until an hour passes without use and reloads while the person speaks. Recognition used at most 842 MB of memory in our tests. The model wrote no words on 11 recordings of silence and noise. The app has no telemetry and no account, and the price is zero. The README is silent on Bluetooth microphones, on a microphone that changes during a take and on the key while Secure Input is on.

## Question 6. iPhone

### What each app ships

Between 19 and 24 November 2026 the way iPhone dictation keyboards work changed. An engineer at Raycast showed that a keyboard extension can record through an embedded web view, and Aqua, Willow and Wispr shipped dictation inside the keyboard within days (checked, https://danielsaidi.com/blog/2026/11/24/some-thoughts-following-the-last-crazy-weekend-of-custom-keyboards and https://keyboardkit.com/blog/2026/11/20/raycast-has-solved-keyboard-dictation-without-main-app-round-trip).

| App | Keyboard | How the microphone opens | Where speech is recognized | Action button, Control Center, Live Activity, Shortcuts | Limits | Source | Mark |
|---|---|---|---|---|---|---|---|
| Wispr Flow | Yes | The keyboard records in place. It falls back to opening the app when Lockdown Mode is on, when the sign-in expired or when the option is off | Cloud | The Action button through a shortcut, a Control Center switch, a Siri shortcut, and a Live Activity with a stop button | 5 minutes for each dictation. An idle session stops after 5 minutes by default | https://docs.wisprflow.ai/articles/3634682593 and https://docs.wisprflow.ai/articles/6269634092 | checked |
| Superwhisper | Yes | The docs say that the keyboard button opens the main app, and that since iOS 26.4 the person swipes back by hand. A Reddit thread says that a newer version records in the keyboard | On the phone or in the cloud. Parakeet runs on the iPhone | The Action button through a shortcut, the same shortcut in Control Center, and Siri. It pastes only when its keyboard is open | A session timeout of unstated length | https://superwhisper.com/docs/get-started/ios.md | checked for the docs, unchecked for the newer version |
| Aqua Voice | Yes | Since 1.1.17 of 22 November 2026 the keyboard records by itself, and dictation ends when the keyboard closes | Cloud | The Action button through a shortcut | None stated | https://aquavoice.com/blog/iphone-keyboard-no-swipe-back | checked |
| Willow Voice | Yes | Release 2.13.4 of 24 November 2026 dictates inside the keyboard. Before it, the keyboard opened the app, which kept a microphone session in the background | Cloud | A Live Activity shows and stops the session | 5 minutes for each dictation on the free plan and 8 minutes on the paid plan | https://help.willowvoice.com/en/articles/12855752 | checked |
| Typeless | Yes | Not documented. A user review mentions a screen for swiping back | Cloud | Not found | 9 minutes for each dictation | https://apps.apple.com/us/app/id6749257650 | checked for the page, unchecked for the microphone |
| VoiceInk | Yes | Not documented. A store review describes swiping back | On the phone with Parakeet v2 or v3, or in the cloud with the person's own keys | A Shortcuts action and a widget | None stated | https://apps.apple.com/us/app/id6751431158 | checked |
| FluidVoice | Yes, in a TestFlight beta | Not stated | On the phone, with Fluid Speech Mini in English or with Apple's recognizer | Not stated | Not stated | https://fluidvoice.com/fluid/ios | checked |
| Whisper Notes | Yes, offline | Not stated | On the phone | Lock Screen, widgets, Control Center, Action button and Siri | No cap | https://apps.apple.com/us/app/id6447090616 | checked |
| Handy | No iPhone app | | | | | https://github.com/cjpais/Handy | checked |
| OpenRamble | No. The app copies each take for pasting | The app records | On the phone's processor | Dynamic Island, Lock Screen, Control Center, Action button, Siri and Shortcuts | Not in the App Store | `README.md` | checked |

The public repositories of VoiceInk and FluidVoice hold only the Mac apps, so neither iPhone app is open source (checked).

### What iOS allows

| Fact | Source | Mark |
|---|---|---|
| Apple's current article on custom keyboards lists no microphone access, with or without open access | https://developer.apple.com/documentation/uikit/configuring-open-access-for-a-custom-keyboard | checked |
| The method that works around the rule is a hidden web view inside the keyboard that asks for the microphone through the web API. WebKit's processes capture the audio and pass it to the extension. It uses public APIs, and it needs Full Access and a microphone permission granted in the main app | https://github.com/stephancill/ios-keyboard-dictation | checked |
| The author of KeyboardKit expects that Apple may close the method, and reports a strict memory cap of 60 to 70 MB for a keyboard extension | https://danielsaidi.com/blog/2026/11/24/some-thoughts-following-the-last-crazy-weekend-of-custom-keyboards | checked |
| Apple says that the memory limit of a keyboard varies by device and that the system ends an extension above it. Apple gives no number | https://developer.apple.com/documentation/uikit/creating-a-custom-keyboard | checked |
| No vendor says that a speech model loads inside the keyboard | none found | unchecked |
| A keyboard can open its own app by walking the responder chain and opening the app's link. On iOS 26 the step needs Full Access, and nothing returns the person to the first app | https://developer.apple.com/forums/thread/812091 | unchecked, the forum page did not open |
| iOS 26.4 broke the automatic return to the first app, according to Superwhisper's docs | https://superwhisper.com/docs/get-started/ios.md | checked |
| App Review rule 4.4.1 says that a keyboard must not launch other apps besides Settings | https://developer.apple.com/app-store/review/guidelines/ | checked |
| The audio background mode keeps a recording going in the background. I found no time limit from Apple | https://developer.apple.com/documentation/bundleresources/information-property-list/uibackgroundmodes | checked |
| An intent that records audio has to start a Live Activity and keep it for as long as it records, or the recording stops. The intent type exists since iOS 18 | https://developer.apple.com/documentation/appintents/audiorecordingintent | checked |
| A control can run an app intent from Control Center, the Lock Screen and the Action button | https://developer.apple.com/documentation/widgetkit/controlwidget | checked |
| iOS does not let an app in the background use the GPU. Metal command buffers fail with a "not permitted" error | https://developer.apple.com/documentation/metal/preparing-your-metal-app-to-run-in-the-background | checked |
| Core ML on the Neural Engine in the background is reported to work on iOS 26 and to be broken in the first test version of iOS 27. Apple has made no statement | developer reports | unchecked |
| The continued processing task of iOS 26 starts from an action in the foreground, shows a Live Activity and can be cancelled. Background GPU use needs a supported device and an entitlement | https://developer.apple.com/documentation/backgroundtasks/performing-long-running-tasks-on-ios-and-ipados | checked |
| Apple's feature list shows Russian and Hebrew under dictation on the device. One run of SpeechTranscriber on macOS 26.5.2 returned 30 languages with neither of them | https://www.apple.com/ios/feature-availability and https://github.com/bitwize-ai/Logue/issues/41 | checked |

OpenRamble's choice of the processor for recognition on the iPhone matches the rule about the GPU, and its controls already use the routes that Apple documents. An OpenRamble keyboard would work the way Willow's did before November. The app would hold the microphone and the model in the background, and the keyboard would insert the finished text. The step that the person feels is the first jump to the app in each session.

## Where OpenRamble already matches or leads

- **Text that cannot be pasted.** The words wait on the panel and paste with one tap of the key, which covers the most common complaint in the open trackers.
- **Lost takes.** History keeps audio and can recognize a take again, and audio is saved after a technical failure.
- **Median speed.** The median wait after key-up is in the range of the fastest local apps that anyone has measured.
- **Silence.** The model wrote no words on recordings of silence and noise.
- **No generating model.** OpenRamble cannot answer a dictated request in place of typing it, which cost Meta AI, Superwhisper and Willow whole drafts on the bench.
- **Privacy and price.** Every tool on the board except Apple Dictation sent audio to the cloud, and most are subscriptions.

## What I could not verify

- OpenRamble's own score on the Voice Arena clips. Nobody has run it.
- Whether the Parakeet model writes digits, e-mail addresses and links by itself. The model card does not say, and I ran no test.
- OpenRamble's time from the key press to the first recorded sample with AirPods, and what happens when the microphone changes during a take.
- How Wispr Flow and Willow reach their published times. Neither describes its method.
- A neutral measurement of the wait after key release across apps. Every measurement comes from an app maker or one user.
- A study that shows people prefer live text while they speak.
- A published rate of changed or invented words for any local cleanup model that ships in an app, and any measurement of local cleanup in Russian or Hebrew.
- A paper that uses the text of a desktop or phone screen as a bias list for a transducer model.
- What a native secure text field and Apple's Terminal return through Accessibility.
- How Willow's auto-learning dictionary works, and whether Aqua Voice learns from edits.
- The microphone route of the iPhone apps of Typeless, VoiceInk, FluidVoice and Whisper Notes, and whether the newest Superwhisper records inside its keyboard.
- Apple's statements on the memory limit of a keyboard, on the Neural Engine in the background and on the longest background recording.
- Reviews on Reddit's Mac apps forum, on Trustpilot and on Product Hunt, which did not open. Independent complaints about Aqua Voice, Willow Voice and MacWhisper were not found.
- The prices of the judge models. The token volume under question 1 is my arithmetic from the white paper.

The issue counts under question 5 are keyword matches and were not read one by one. I did not open the following facts again after the research passes reported them: the Reddit post count, the Hacker News reports, the measurements by Ira Voice and Yapper, the App Store pages, the Apple developer pages, and the biasing papers other than Google's. Raw pages that were fetched are in the session scratchpad under `nb/`, and the folder is cleared on restart.
