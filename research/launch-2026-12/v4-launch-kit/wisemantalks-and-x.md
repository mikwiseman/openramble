# Wiseman Talks (Telegram) and X launch drafts

DRAFT ONLY. Do not publish before replacing `[V4_NUMBER]` / `⟨нужно: ...⟩` placeholders with final measured Voice v4 numbers.

---

## Part 1: Wiseman Talks Telegram post (Russian, `@wisemantalks` voice)

Ready to paste into Telegram (note: Russian channel voice follows `wisemantalks` skill formatting, with no periods at line ends and `—` dashes):

**OpenRamble Voice v4 — диктовка, которая молчит, пока говорит соседний стол**

Я уже [писал](https://t.me/wisemantalks/882) про OpenRamble — бесплатную офлайн-диктовку, которую мы пилим в WaiWai

Собрали новый релиз вокруг пяти вещей, на которых ломается диктовка промптов в Claude Code и Codex

Первое — нет лимита по времени. Длинные записи стримятся на лету и остаются локально в History

Второе — паузы в кафе. Пока за соседним столом говорят четверо, Whisper Large-v3 Turbo и модели FluidVoice дописывают 23–47 чужих слов в минуту. Наша Voice v3 писала 0,97 на английском и 3,03 на русском, а Voice v4 — ⟨нужно: [V4_NUMBER]⟩

Третье — названия офлайн. Qwen 3, Claude, Gemini, TestFlight и имена из активного окна пишутся правильно без отправки скриншотов в облако

Четвёртое — Clean Verbatim без AI-переписывания. Убирает только «ээ», повторы и «отмена» (0 потерянных нужных слов на 160 примерах)

Пятое — свой движок `ore` на C11 и Metal без зависимостей. Задержка после отпускания клавиши — ⟨нужно: [V4_NUMBER] мс⟩, на 2 000 записях без речи (ESC-50) — 0 слов

Есть нюанс: комнаты в тесте пауз симулированные, а в тихой комнате и с одним громким человеком вплотную мы не первые. [Скрипт теста](https://github.com/mikwiseman/openramble/tree/main/benchmarks/pause-leak) открыт — можно прогнать одной командой

Код под MIT, веса под CC BY 4.0, в приложении нет аккаунта, подписки и аналитики

Mac → https://waiwai.is/ramble
iPhone → https://apps.apple.com/app/openramble/id6841435208
Android → https://play.google.com/store/apps/details?id=is.waiwai.dictation
Windows, Linux (ранние версии) и GitHub → https://github.com/mikwiseman/openramble

Скачивайте, пробуйте в самом шумном кафе и ставьте звёздочки на GitHub

Wai Wai Wai!

### Notes for Mik before posting to Telegram

- Gaps to fill from final v4 evaluation:
  - `⟨нужно: [V4_NUMBER]⟩` for Voice v4 four-voice pause leak (EN / RU wpm).
  - `⟨нужно: [V4_NUMBER] мс⟩` for Voice v4 median key-release latency on M4 Pro.
- Facts verified from repo and `references/world.md`: post link `https://t.me/wisemantalks/882`, Voice v3 `0,97` / `3,03` wpm, rivals `23–47` wpm, `2 000` ESC-50 clips with `0` words, `160` Clean Verbatim blind examples, App Store ID `id6841435208`, Play package `is.waiwai.dictation`.

---

## Part 2: X (Twitter) launch thread (English, plain writing, no dashes)

### Tweet 1 (attach 45-second uncut café demo video)

We built OpenRamble, free open-source offline dictation that stays quiet when you pause in a busy room.

Watch 45 seconds uncut in a real café:
Wi-Fi off.
Timer crosses 10:00 with no cutoff.
Next table talks while I pause, nothing typed.
"Qwen 3, Claude, Gemini, TestFlight" lands in [V4_NUMBER] ms.

Download + code: https://waiwai.is/ramble

### Tweet 2 (the pause-leak proof + 1-command reproduction)

When you stop to think while four distant voices talk (pinned Google FLEURS simulated room), five local speech models type 23 to 47 stray words per minute.

OpenRamble Voice v3 types 0.97 wpm in English and 3.03 in Russian ([V4_NUMBER] in v4), and 0 words on 2,000 recorded non-speech sounds (ESC-50).

Reproduce every number in one command:
https://github.com/mikwiseman/openramble/tree/main/benchmarks/pause-leak

### Tweet 3 (honest limits upfront)

What the test does not hide:

1. Apple's DictationTranscriber also types 0 in pauses, at the cost of 29.7% WER while you talk over those same voices (OpenRamble: 8.23%).
2. In a quiet room, Fluid Speech Pro beats Voice v3 (4.85% vs 5.28%; v4 is [V4_NUMBER]%).
3. One clear voice talking right beside you is harder than four voices for every model (v3: 28 wpm; v4: [V4_NUMBER] wpm).

We publish real-recording Google MSEB SVQ and 4-bit vs FP32 delta scripts alongside the model.

### Tweet 4 (why developers use it with Claude Code and Codex)

Built for rambling to coding agents:

- No take length cap (no 10-minute cutoffs) and searchable local History.
- Clean Verbatim only deletes "um", "uh", and "scratch that" (0 real words dropped on 160 blind tests). No LLM rewrites your prompt or drops "not".
- Offline technical spelling for Qwen 3, Claude, Gemini, TestFlight, and active-field identifiers.

### Tweet 5 (the `ore` C11/Metal engine)

Under the hood is `ore`, our own standalone C11 and Metal Parakeet TDT engine with zero external runtime dependencies.

On identical base Parakeet v3 weights (M4 Pro, 200 clips): 52.8 ms median (174x RT, 62 MB RSS) vs 59.6 ms CoreML and 100.2 ms transcribe.cpp.

CI checks every imported symbol in `libore.a` so recognition cannot touch the network.

### Tweet 6 (platforms + CTA)

Free, MIT code, CC BY 4.0 weights (486 MB 4-bit on Mac/iPhone; also runs inside Handy). No account, no subscription, and no analytics in the app.

Mac, early Windows and Linux: https://waiwai.is/ramble
iPhone app + offline keyboard: https://apps.apple.com/app/openramble/id6841435208
Android: https://play.google.com/store/apps/details?id=is.waiwai.dictation
GitHub: https://github.com/mikwiseman/openramble
