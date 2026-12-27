# Which models are worth testing?

[Research index](../README.md) · [Local tests](results.md) · [Other apps](competitors.md)

Last reviewed 27 December 2026. Model availability and redistribution rights are separate questions. Check the specific version, base model and training-data terms before any distribution. Keep screenshots and news blurbs as leads until the underlying artifact is clear.

## Hearing words and deciding when to act

| Source | What the evidence says | What Ramble should do with it |
| --- | --- | --- |
| [ThisThat VDM Nano 1226](https://huggingface.co/createpjf/ThisThat-VDM-Nano-1226/tree/9513991a2d637d4a7ca26eb04a0556a3dd83a36a) | The [author’s M4 Max test](https://huggingface.co/createpjf/ThisThat-VDM-Nano-1226/blob/9513991a2d637d4a7ca26eb04a0556a3dd83a36a/benchmark_m4max_mlx_w8a16.json) reports 94 correct actions in 100 and 100 parseable results. It omits the direction of the six errors. English and Mandarin leave Russian untested. | Test a second opinion that can block a command. Count false actions on literal phrases separately from missed commands. A prediction alone must never delete or send. |
| [LzByte Autillo](https://huggingface.co/LzByte/autillo-rlos/blob/c95c9c00a7b085706d8a1dae977818e54c351524/README.md) | The authors report 5.6 versus 24.7 word errors per 100 on 100 Catalan/Spanish examples. They tried multiple hypotheses against greedy Whisper. In their separate competing-voice test Autillo lost to Whisper. The weights are marked noncommercial. | Try the [doubtful-word cue](https://huggingface.co/LzByte/autillo-rlos/blob/c95c9c00a7b085706d8a1dae977818e54c351524/transcribe.py) in a review view. Link to a short replay. Keep question marks out of pasted text. Measure how many flagged words the user really changes. |
| [Telegram TinyASR](https://huggingface.co/TelegramMessenger/TinyASR) · [benchmark](https://dkaraush.github.io/tinyasr/benchmark.html) | 75 languages across packs. One English, Russian and Ukrainian package is a useful small download. The author’s speed and multilingual chart use different tasks from ours. | [Mac comparison](results.md#small-speech-models). Try a lightweight preview or disagreement signal. A shared language pack alone does not show that switches work mid-sentence. |
| [GigaAM multilingual Core ML conversion](https://huggingface.co/smkrv/gigaam-multilingual-v2-e2e-rnnt-int8-coreml) · [Cohere Nano](https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano) | Candidate local second opinions. A new export may change decoding, performance and licensing obligations. | Compare each to the primary alone, then route only uncertain spans. Track the worst language, extra download, memory and time after release of the key. |
| [GSLM2-Chat](https://github.com/gnostic-snakes/gslm2-chat/tree/1173203c4793846cdbfa3720bb203decf736a5c9) · [base](https://huggingface.co/facebook/gslm2-6.5b) | The adapter learns when the assistant should stop. The human ends a turn with a control. Edited demos include pauses. Noncommercial research lead. | Borrow the idea of an explicit end signal. Test long thinking pauses and interruptions. A demo does not establish live endpoint latency. |

## Voice, timing and text

| Source | Takeaway | Decision |
| --- | --- | --- |
| [GTCRN-Lock](https://huggingface.co/SayedShaun/GTCRN-Lock) · [hybrid speaker embedding](https://huggingface.co/DimQ1/speaker-embedding-hybrid-onnx) | Cleaner audio can still admit another speaker. Normal speech and whispers can yield different identity decisions. | Compare leakage in pauses, unwanted words per minute and lost target words. Keep the exact same voice profile in each comparison. |
| [DeepFilterNet3 for Core ML](https://huggingface.co/ronyfadel/deepfilternet3-coreml) | Quiet speech can disappear after suppression. | Keep the unfiltered signal for comparison. See [noise tests](results.md#quiet-voices-and-crowded-rooms). |
| [Luoke roundtable](https://github.com/luokelabs/roundtable-demo) | Decoder alternatives can indicate words worth reviewing without a large second pass. | Calibrate on new speakers. A decoder score needs to predict actual mistakes. |
| [EmpirioLabs](https://huggingface.co/empiriolabsai/punctuation-restoration) · [mmBERT](https://huggingface.co/ibrahima2222/mmbert-punctuation-truecase-small) | A simple final period closed most of the gap on one set. | Benchmark raw fragments, questions and mixed text separately before adding hundreds of megabytes. |
| [Voice2Text](https://github.com/lucharo/voice2text) · [specialist](https://huggingface.co/lucharo/v2t-cleanup-0.8B-4bit) · [base](https://huggingface.co/mlx-community/Qwen3.5-0.8B-4bit) | A fluent cleanup can reverse the speaker’s final intent. | Compare with verbatim and rule-based output. Keep edits optional and reversible. Score polarity, amounts, currency, names and conditions before style. |

## Small voices for prompts and test material

These projects speak text aloud. Use synthetic speech for repeatable tests, then evaluate the actual product on people who were never used for tuning.

| Source | Useful idea | Limit |
| --- | --- | --- |
| [Yuzu Mini](https://github.com/skins-777/Yuzu-TTS-Mini/releases/tag/v1.0.0) · [listening log](https://huggingface.co/Sxlo777/Yuzu-TTS-Mini/blob/f3e4eb1a7604ec3551ade77f0b037c9315f73c7a/research/Yuzu-listening.csv) | Short offline English instructions. Compare with the system voice in a blind listening test. | One training voice and one listener in the preference test. Check unfamiliar names. |
| [Serçe](https://huggingface.co/aliemresenel/serce) | Test the same Turkish street name inside several English directions. | Turkish and English give no evidence about Russian. |
| [Mame](https://github.com/shunmoridev/mame-tts) | Small English and Japanese read-back prompts. Compare intended stress and timing by ear. | A tiny bundle can still read homographs incorrectly. Browser startup needs its own measurement. |
| [Natasha](https://huggingface.co/MrCoquin/LFM3-Audio-2B-ru-natasha) | Make a Russian stress contrast with one marked vowel, such as замо́к and за́мок. | Check the audio by ear. Keep pronunciation markup out of expected transcripts. |
| [Perla](https://huggingface.co/ramanprasad/perla-qwen3-tts-0.6b-hinglish) · [Perla Ears](https://huggingface.co/ramanprasad/perla-whisper-large-v3-turbo-hinglish) | Compare Hindi and English in native script and transliteration. The two links cover generation and recognition respectively. | Report wrong script separately. A voice grading its own generation is a weak test of real dictation. |
