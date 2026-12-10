# Product Hunt launch kit for Monday 11 January 2027

DRAFT ONLY. Do not schedule or publish until every `[V4_NUMBER]` placeholder is replaced with final measured Voice v4 numbers and every public page matches the listing.

Why Monday 11 January 2027:

- Mondays are less crowded than Tuesdays (median 899 submissions and 25.5 featured launches on Monday versus 1,432 submissions and 41.5 featured on Tuesday in October to December 2026 data), with a lower #1 upvote median (355 vs 411) and similar top-10 attention (1,891 vs 2,019).
- Mid-January avoids the late-December holiday drop (30% to 40% lower voting after 19 December) while catching the post-holiday return to work.
- Launch day runs from 00:01 PT to 23:59 PT on Monday 11 January 2027 (08:01 UTC to 07:59 UTC; 11:01 Moscow to 11:00 Moscow on Tuesday 12 January).

---

## Listing fields

**Name (40 max):**
OpenRamble

**Primary tagline (52 characters, 9 words, limit 60):**
`Offline dictation that hears you, not the next table`

**Backup tagline (52 characters, 9 words, limit 60):**
`Free offline dictation for busy rooms and long takes`

**Description (470 characters, limit 500):**
You pause to think, people nearby keep talking, and dictation types them. OpenRamble runs its own speech model and C/Metal engine locally with no voice setup. In a simulated four-voice pause test, Voice v3 types 1 word a minute ([V4_NUMBER] in v4) while Whisper and FluidVoice models type 30 to 47. Apple's dictation model types none, but gets 30% of your words wrong when you talk over them (OpenRamble: 8%). No take length cap, offline dev terms, free and open source.

**Category:** AI Dictation Apps
**Topics (3):** Productivity, Open Source, Artificial Intelligence
**Pricing:** Free

**Links:**
- Website: `https://waiwai.is/ramble`
- GitHub: `https://github.com/mikwiseman/openramble`
- App Store (iPhone): `https://apps.apple.com/app/openramble/id6841435208`
- Google Play (Android): `https://play.google.com/store/apps/details?id=is.waiwai.dictation`

**Video (first gallery slot, YouTube embed):**
Upload the uncut 45-second café demo (`cafe-demo-45s-script.md`) to YouTube and attach it as the gallery video.

---

## Six-slide visual storyboard (1270 x 760, Bauspiel system)

All slides follow OpenRamble's Bauspiel palette (`#fbfaf6` paper, `#161616` ink, `#e03a26` red, `#2456c8` blue, `#2f8f5b` green) with Geologica Bold headings and zero gradients or drop shadows. Every slide carries one idea.

### Slide 1: The promise (also serves as link preview)

- **Headline:** `hears you. not the next table.`
- **Visual:** Clean Bauspiel split scene showing a laptop in a café with the red record key held, clean cursor text on the left, and faint background speech waves fading out on the right.
- **Subline:** `Free offline dictation for Mac, iPhone, Android, Windows, and Linux.`

### Slide 2: The pause-leak proof (bar chart)

- **Headline:** `you pause. four people talk.`
- **Visual:** Horizontal bar chart (words typed per minute while you say nothing, 100 English recordings, simulated room from Google FLEURS CC BY 4.0):
  - `OpenRamble Voice v4`: `[V4_NUMBER]` wpm (Voice v3: `1` wpm, green bar)
  - `Apple DictationTranscriber`: `0` wpm, with light-ink note right next to it: `a tie in silence, but 30 of your words in 100 wrong when you talk over them (OpenRamble: 8)`
  - `Apple SpeechTranscriber`: `23` wpm
  - `Fluid Speech Pro`: `30` wpm
  - `Whisper Large-v3 Turbo`: `34` wpm
  - `Fluid Speech Mini`: `35` wpm
  - `TheStage Whisper`: `47` wpm
- **Footnote:** `Simulated room mixtures from Google FLEURS (CC BY 4.0). Reproduce in one command at github.com/mikwiseman/openramble.`

### Slide 3: Real café transcript comparison

- **Headline:** `same recording. three models.`
- **Visual:** One real test recording where another person keeps talking right after you stop, showing actual outputs stacked cleanly:
  - `Apple SpeechTranscriber`: appends the background talker's words in red highlight.
  - `Whisper Large-v3 Turbo`: appends the background talker's words in red highlight.
  - `OpenRamble`: stops cleanly at your last word in ink black.
- **Footnote:** `Fluid Speech Pro, Fluid Speech Mini, and Apple DictationTranscriber also typed this clip clean. Across 100 clips, bad takes are 3 for OpenRamble (v3) vs 4 to 76 for rivals.`

### Slide 4: Built for rambling to AI without limits

- **Headline:** `no 10-minute cap. ums go. terms stay right.`
- **Visual:** Two crisp visual blocks:
  - Top block: Live take timer passing `10:00` with local History search (`⌘K`) and "ums go, nothing reworded" strike-through animation (`"Um, let's compare Qwen 3, Claude, uh, scratch that, compare Qwen 3, Claude, Gemini, and push TestFlight"` -> `"Let's compare Qwen 3, Claude, Gemini, and push TestFlight"`).
  - Bottom callout: `0 real words dropped on 160 blind Clean Verbatim tests. No LLM rewrites your prompt.`

### Slide 5: Own model and own C11/Metal engine (`ore`)

- **Headline:** `our own model. our own engine.`
- **Visual:** Two bold metric tiles side by side:
  - Left tile (`ore` engine): `[V4_NUMBER]` ms key-release wait (52.8 ms median on M4 Pro Metal on base Parakeet v3 weights; 0 external runtime dependencies; CI-verified zero-network symbols).
  - Right tile (`OpenRamble Voice v4`): `0.6B` parameters, `[V4_NUMBER]` MB 4-bit download on Mac and iPhone (v3: 486 MB), 25 European languages, CC BY 4.0 weights that also run in Handy.

### Slide 6: Five platforms, free and open source

- **Headline:** `your voice stays on your device.`
- **Visual:** Real app screenshots arranged cleanly on paper background: Mac menu bar + live pill, iPhone offline voice keyboard typing in place, Android keyboard, and Windows/Linux marked `(early versions)`.
- **Bottom facts line:** `MIT code. CC BY 4.0 weights. No account, no subscription, no analytics in the app.`

---

## Pinned maker first comment (plain writing, under 5,000 characters)

Hi Product Hunt! I am Mik, and I build OpenRamble at WaiWai.

I dictate almost everything I write and most of my prompts to Claude Code and Codex, usually in cafés or open rooms rather than a quiet desk. Every dictation tool I tried broke in the same four places: long 10-minute rambles timed out or disappeared on silence, pausing while nearby people talked dumped their conversation into my cursor, technical names like "Qwen 3" or "TestFlight" came out wrong offline, and cloud AI cleanup rewrote my prompts or dropped the word "not".

So we built OpenRamble from the ground up with our own C11 and Metal speech engine (`ore`, MIT) and our own 0.6B speech model (CC BY 4.0, fine-tuned from Moondream's Parakeet Ultra and NVIDIA Parakeet TDT 0.6B v3).

What is different in daily use:

- **Stays quiet when you pause in a busy room.** You say nothing while four distant voices talk in our simulated room test (pinned Google FLEURS, CC BY 4.0): OpenRamble Voice v3 types 0.97 words per minute in English and 3.03 in Russian (`[V4_NUMBER]` in v4), compared with 23 to 47 for five other local models (Fluid Speech Pro 30, Whisper Large-v3 Turbo 34, Fluid Speech Mini 35, TheStage Whisper 47). On 2,000 recorded non-speech sounds (ESC-50), it writes 0 words.
- **Never cuts off a long ramble.** There is no 10-minute or 20-minute cap in code. Long takes stream locally while you keep talking, every take stays in searchable local History (`⌘K`), and `⌃⌘V` pastes your last take if no field was focused.
- **Offline technical spelling and deletion-only cleanup.** Names like `Qwen 3`, `Claude`, `Gemini`, `TestFlight`, and identifiers from your active input field land spelled right offline without sending screenshots to a server. Clean Verbatim removes "um", "uh", stutters, and "scratch that" (0 real words dropped across 160 blind tests) and never paraphrases your words.
- **Fast on your own hardware.** `ore` has zero third-party runtime dependencies, lands text in `[V4_NUMBER]` ms after key release on Apple Silicon (v3 recognizes 30 seconds in 133 ms idle on an M4 Pro), and runs across Mac, iPhone (app plus offline system keyboard), Android, and early Windows and Linux builds.

The honest limits up front:

- **Apple's DictationTranscriber also types 0 in pauses.** The tradeoff is accuracy while you talk over those same four voices: Apple's dictation model gets 29.7% of your English words wrong (26.5% in Russian) and 12.82% wrong in a quiet room, versus OpenRamble Voice v3 at 8.23% (12.40% in Russian) and 5.28% in quiet.
- **Quiet rooms are not first place.** On clean English speech, Fluid Speech Pro (4.85%) and Whisper Large-v3 Turbo (4.95%) make slightly fewer errors than Voice v3 (5.28%; v4 is `[V4_NUMBER]`%).
- **One clear nearby voice is harder than four voices.** When one person talks clearly across the room during a pause, Voice v3 writes 28 wpm in English (54 to 138 for rivals; v4 is `[V4_NUMBER]` wpm). Someone as loud as you right beside the mic still gets typed.
- **Simulated rooms versus real recordings.** Our crowd pause test uses simulated rooms mixed from public FLEURS audio. You can reproduce every pause-leak number in one command at `github.com/mikwiseman/openramble/tree/main/benchmarks/pause-leak`, and inspect our real-recording Google SVQ numbers (`[V4_NUMBER]` on MSEB) in `benchmarks/leaderboards/`.
- **Occasional empty takes in heavy real noise.** On real SVQ recordings in Voice v3, the model returned empty text on 14 of 730 background-speech clips and 30 of 746 traffic clips (`[V4_NUMBER]` in v4). On Mac and iPhone, OpenRamble keeps the recording locally so you can replay it.
- **Privacy note.** There is no account, no subscription, and no analytics in the app, and CI fails the build if recognition code imports network symbols. Our marketing site (`waiwai.is/ramble`) uses Google Analytics, while the app itself connects online only when you download a SHA-256 verified model or check for Sparkle updates.

Download for Mac, iPhone, Android, and early Windows/Linux at `https://waiwai.is/ramble` (or grab the CC BY 4.0 weights for Handy and `transcribe.cpp` on Hugging Face).

One question for everyone here: where does voice dictation break most for you right now, a loud café, an open office, a long 15-minute prompt to an AI agent, or technical terms it keeps misspelling? Drop your worst test phrase or room below and I will run OpenRamble on it today and reply with the exact output.

---

## Four-hour launch-day execution runbook (Monday 11 January 2027)

Goal: pass featuring cleanly before midnight PT, capture roughly 40% of the day's points during the 4-hour randomized hidden-count window (00:01 to 04:00 PT), and sustain 80 to 150 genuine discussion comments all day so Product Hunt's points formula separates OpenRamble from #2.

### Pre-flight gates (T-72h to T-24h: Friday 8 Jan to Sunday 10 Jan)

1. **Schedule complete draft at least 48 hours early (Saturday 9 January).** Curator Gabe Perez reviews scheduled drafts in advance. Confirm: personal maker account (not company account), zero waitlists, direct working download links on `waiwai.is/ramble` and App Store, YouTube video public/unlisted and playable, all 6 Bauspiel gallery slides uploaded in order, pinned maker first comment saved in the draft.
2. **Public consistency audit (Saturday 9 January).** Confirm `waiwai.is/ramble`, `waiwai.is/ramble/voice-v4` (or `voice-v3`), GitHub `README.md`, Hugging Face cards, and App Store promotional text all cite the exact same version, build number, and benchmark figures, and all scope "no analytics" to the app.
3. **Warm established accounts (Friday 8 Jan to Sunday 10 Jan).** Product Hunt's CTO stated that votes from newly created Gmail accounts with no history count for 0 points. Tell existing OpenRamble users, GitHub stargazers, and `@wisemantalks` readers who already have active or verified Product Hunt accounts that the launch goes live Monday 11 January at 00:01 PT. Ask only for real trials and honest comments, never upvotes.
4. **Prepare rapid-response bench (Sunday 10 January).** Open `if asked.md`, `benchmarks/pause-leak/reproduce.py`, and a live Mac with OpenRamble v4 ready to test reader phrases and post real outputs in replies within 5 minutes.

### Hour 1: 00:01 to 01:00 PT (08:01 to 09:00 UTC | 11:01 to 12:00 Moscow)

- **00:01 PT:** Verify the Product Hunt page is live, **Featured** on the homepage leaderboard, and the pinned maker first comment posted cleanly. If the pinned comment did not auto-post, post it within 2 minutes.
- **00:05 PT:** Post the detailed numbers reply right under the maker comment (pointing to `benchmarks/pause-leak/` and `benchmarks/leaderboards/`).
- **00:10 PT:** Check every link on the live Product Hunt page (Mac DMG download, App Store, Google Play, GitHub, YouTube video audio).
- **00:15 PT:** Publish the `@wisemantalks` Telegram launch post (link directly to `waiwai.is/ramble` and mention the Product Hunt discussion page for feedback and café test phrases; zero vote-asking!).
- **00:30 PT:** Publish the X launch thread with the uncut 45-second café demo video on Tweet 1, linking the Product Hunt discussion and GitHub repo.
- **00:45 PT:** Reply to every single early comment within 5 minutes with specific technical detail and a follow-up question to keep threads multi-turn.

### Hour 2: 01:00 to 02:00 PT (09:00 to 10:00 UTC | 12:00 to 13:00 Moscow)

- **01:00 PT:** Monitor comment velocity (target: 20+ genuine comments by end of Hour 2; remember winners average 0.21 comments per upvote vs 0.16 for runners-up).
- **01:15 PT:** Share the launch in existing personal builder circles (European and Asian morning/afternoon hours are active right now; invite established Product Hunt members to test a hard phrase or noisy room and comment with what it typed).
- **01:30 PT:** Run live tests on any hard terms, languages, or rival models commenters name in the Product Hunt thread and reply with actual screenshots or `reproduce.py` outputs.
- **01:45 PT:** Check server health and GitHub Releases download counts so nothing throttles or 404s.

### Hour 3: 02:00 to 03:00 PT (10:00 to 11:00 UTC | 13:00 to 14:00 Moscow)

- **02:00 PT:** Mid-hidden-window audit. Confirm the pinned maker comment has no unanswered sub-threads and verify all external links in comments are working.
- **02:15 PT:** Post a short personal LinkedIn update in plain language describing the café pause problem and linking the uncut 45-second video and Product Hunt discussion.
- **02:30 PT:** Check whether any big-lab launch dropped unexpectedly on the homepage; do not panic or change rules, stay focused on answering every comment thoughtfully.
- **02:45 PT:** Post a second maker reply on Product Hunt summarizing the best 2 or 3 reader test phrases tried so far and inviting anyone on iPhone or Windows/Linux to test and report bugs.

### Hour 4: 03:00 to 04:00 PT (11:00 to 12:00 UTC | 14:00 to 15:00 Moscow)

- **03:00 PT:** Final hour of the hidden-vote randomized window. East Coast US early risers (06:00 ET) start browsing Product Hunt.
- **03:15 PT:** Publish the `r/macapps` and `r/ClaudeAI` posts (tailored and non-promotional, with zero Product Hunt upvote links, so each Reddit discussion stays native to its subreddit).
- **03:45 PT:** Clear the entire Product Hunt comment queue to zero unanswered replies before counts unhide at 04:00 PT.
- **04:00 PT (Scores unhide):** Record exact rank, Score, and comment count at 04:01 PT. If #1 or within striking distance of #1, keep responding to every US morning (06:00 to 10:00 PT) comment wave and coordinate the Wave 2 Show HN / `r/LocalLLaMA` / `r/opensource` posts once Product Hunt discussion is steady (or stagger Show HN to Tuesday 12 January if Product Hunt needs 100% maker focus all Monday).

### Hard rules that protect the launch

- Never ask anyone for upvotes in public posts, emails, or DMs ("try it and leave honest feedback in the comments" is compliant).
- Never use upvote groups, paid promotion services, giveaways tied to votes, or mass cold DMs.
- Answer every skeptical question directly with measured numbers and honest limits; never delete or argue defensively.
