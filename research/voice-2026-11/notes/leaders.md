Research notes, read on 25 November 2026. Vendor claims are marked (b), independent measurements (a), inferences (c).

# ASR training research: how the leaders trained and what the bar is

Read on 25 Nov 2026. Labels: **(a)** measured by an independent party, **(b)** the vendor's own claim, **(c)** my inference or my own check of a published file. Nothing I read contained instructions aimed at me. The Exa tool failed (bad key), so I used direct page reads and web search.

## Bottom line

- Fluid Speech Pro is built on Parakeet Ultra, the model we already ship. On the leaderboard it scores 6.06 against 7.04 for Parakeet v3, but on the held-out private sets the gain is 7.5%, and its Russian gain equals Ultra's own.
- Neither Moondream nor FluidVoice publishes training data, hours, or compute for the full-size models.
- For Russian, GigaAM-v3 (MIT) makes half the errors of Parakeet v3 on an independent 11-set benchmark. For Hebrew, the Parakeet vocabulary has no Hebrew letters and must be extended, not replaced.

## 1. Fluid Speech Pro, Mini, Pico

**Leaderboard numbers, Pro (a).** A Hugging Face maintainer ran them (https://github.com/huggingface/open_asr_leaderboard/pull/263); live table at https://huggingface.co/spaces/hf-audio/open_asr_leaderboard.

| Set | Parakeet v3 | Fluid Speech Pro | Fewer errors |
|---|---|---|---|
| AMI-Cleaned | 9.42 | 7.55 | 20% |
| Earnings22-Cleaned-AA-chunked | 5.85 | 5.42 | 7% |
| GigaSpeech-Cleaned | 7.99 | 7.51 | 6% |
| SPGISpeech | 3.63 | 2.31 (clean mode) | 36% |
| URGENT24 (noisy) | 11.52 | 9.83 | 15% |
| Voice Arena Monsoon | 4.14 | 3.71 | 10% |
| VoxPopuli-AA-Cleaned | 3.05 | 1.70 | 44% |
| Private, scripted | 4.27 | 3.67 | 14% |
| Private, conversational | 13.53 | 12.80 | 5% |
| **Average of 9** | **7.04** | **6.06** | 14% |
| RTFx | 6,322 | 3,690 | |

- Decoding (b): beam search with 4 beams on every set, batch 128, and clean mode on SPGISpeech only (same PR). The card says beam 4 gives about 0.6% fewer errors than greedy (https://huggingface.co/FluidVoice-Labs/fluid-speech-pro).
- (c) Public sets improve 16.6% (6.51 to 5.43); the private average improves 7.5% (8.90 to 8.23).
- Rank today (a): 13th of 68 overall, 4th among open-weight models, 1st among open models under 1B. At launch FluidVoice claimed 2nd among open models and 10th of 66 (https://fluidvoice.com/fluid/blog/fluidspeech-pro).

**Other languages.**
- (a) Leaderboard multilingual tab, Pro against v3: German 3.76/4.12, French 5.10/5.40, Italian 4.16/4.73, Spanish 3.38/3.71, Portuguese 4.88/6.08, Dutch 6.82/7.53. The track has no Russian or Hebrew.
- (b) FLEURS, greedy: Russian 4.35 against 4.92 for v3 (12% fewer errors); Ukrainian 4.77 against 5.95; 24-language average 9.13 against 11.35. No English FLEURS figure is given (https://huggingface.co/FluidVoice-Labs/fluid-speech-pro).
- (a) Danish leaderboard, mean of 5 Danish sets, updated 24 Nov 2026: v3 30.44, Parakeet Ultra 25.55, Fluid Speech Pro 26.95 (https://huggingface.co/spaces/RyeAI/danish-asr-leaderboard). Pro is worse than its own base there.
- (c) Per-language FLEURS gains over v3 are nearly the same for Pro (mean 18.4%) and Ultra (17.3%). Russian: Pro 11.6%, Ultra 11.8%. FluidVoice's training added nothing measurable for Russian. The two vendors normalise differently, so this is approximate.

**Noise.**
- (a) URGENT24: 9.83. The set is 1.92 hours of speech with added noise and room echo (leaderboard About tab).
- (b) Mini on Google SVQ English, background-speech condition, 28,004 phone recordings, their own runs: Mini 10.9, Whisper large-v3 11.8, Ultra 14.3, v3 20.4. With traffic noise the larger models beat Mini by "a couple of points" (https://fluidvoice.com/labs/fluid-speech-mini).

**Base and architecture.**
- (b) Card metadata lists `nvidia/parakeet-tdt-0.6b-v3` and `moondream/parakeet-ultra` as base models.
- (b) One extra residual block sits between subsampling and the first Conformer layer: LayerNorm, Linear, depthwise Conv1d with kernel 15, GELU, Linear (https://huggingface.co/FluidVoice-Labs/fluid-speech-pro/blob/main/fluid_speech.py).
- (c) That block is about 2.1M parameters, from the 8.4 MB size difference against NVIDIA's file.
- (b) Clean mode is a low-rank adapter on encoder weights plus two bias vectors, a 55 MB add-on (https://huggingface.co/FluidVoice-Labs/fluid-speech-pro-mlx).

**Training data, hours, method, compute for Pro: not found.** The submission checklist has "-" under training data disclosure (PR 263). A request for technical details is unanswered (https://huggingface.co/FluidVoice-Labs/fluid-speech-pro/discussions/2). The card says "A future version will be trained on more multilingual data."

**Mini (b)** (https://fluidvoice.com/labs/fluid-speech-mini, https://huggingface.co/FluidVoice-Labs/fluid-speech-mini-coreml):
- They first trained a full-size teacher "for noisy rooms" from v3 and Ultra. It scores 4.38 on 8 public English sets; Ultra scores 4.56 and v3 4.86 in their runs.
- The student was distilled from it: the teacher hears the clean clip, the student hears the same clip with noise, reverberation, or a second speaker, and must give the same transcript.
- The student trained at about 3 bits per weight from the first step. "The whole recipe trains on a single RTX 5090."
- The decoder and joint network are Parakeet Ultra's, unchanged. English only. Mini scores 4.54 on the 8 sets.
- Sizes: Core ML 253 MB, ONNX 302 MB (2- and 4-bit), GGUF 347 MB.
- (c) Mini keeps the full 24-layer, 1024-wide encoder; the Core ML metadata shows 2-, 3- and 4-bit weights. It is smaller through low-bit training, not through a smaller network.
- Data sources and hours: not found.

**Pico (b):** 159 MB, 4.64 on the same 8 sets. How it was made: not found. Multilingual Mini and Pico shipped in the Mac app 1.6.13 on 13 Nov 2026 without published numbers (https://github.com/altic-dev/FluidVoice/releases/tag/v1.6.13).

**License:** CC BY 4.0 for all (b).

## 2. Moondream Parakeet Ultra and Redux

Sources: https://huggingface.co/moondream/parakeet-ultra, https://moondream.ai/blog/introducing-parakeet-redux-and-ultra, https://huggingface.co/moondream/parakeet-redux. There is no paper.

**Training data, teachers, losses, schedule, GPU type, GPU-hours: not found.** The post says only "Post-training of the model brought down the average error rate". A request for per-language training hours has been unanswered since 21 Oct 2026 (https://huggingface.co/moondream/parakeet-ultra/discussions/3).

(c) Two hints in the card: the noise test uses "the half of the corpus not used for training", so MUSAN noise was mixed in during training; and the weights carry a small voice-activity head.

**Results (b)**, both models scored by Moondream with the leaderboard pipeline of September 2026:

| Group | v3 | Ultra |
|---|---|---|
| 7 English sets | 6.26 | 5.80 |
| FLEURS, 25 languages | 11.62 | 9.55 |
| Business speech | 6.15 | 5.79 |
| MUSAN noise, 9 conditions | 6.72 | 5.82 |
| 11 full TED-LIUM talks | 2.71 | 1.94 |

- English sets, v3 then Ultra: LibriSpeech clean 1.52/1.41, other 3.13/2.98, AMI 10.86/9.77, Earnings-22 10.75/9.76, GigaSpeech 8.05/7.71, SPGISpeech 3.63/3.34, VoxPopuli 5.88/5.65.
- FLEURS, v3 then Ultra: English 4.25/3.55, Russian 5.91/5.21, Ukrainian 5.94/4.75, German 4.13/3.61, French 4.81/4.32, Spanish 3.12/2.72, Italian 2.61/2.00, Portuguese 4.65/3.96, Polish 6.70/5.54, Dutch 6.18/5.46. All 25 are on the card.

**Independent checks of Ultra (a).**
- Not on the Open ASR Leaderboard.
- One-speaker English with Hebrew words, 499 clips: Ultra 8.60, v3 9.67, Whisper large-v3 7.96 (https://huggingface.co/spaces/danielrosehill/ASR-Eval-Bench).
- Danish: see section 1.
- FluidVoice's runs (a competitor): Ultra 4.56 against v3 4.86 on 8 English sets.

**FP32 versus downcasting: no such note found** on the card (one commit, 23 Sep 2026) or in the post. What the sources show:
- The card says "same 0.6B parameters in full precision" and `config.json` says `float32`.
- (c) Hugging Face metadata lists 626,904,577 parameters as F16 and 366,086 as F32, in a 1,255,353,386-byte file. NVIDIA's FP32 file is 2,508,311,120 bytes. The published Ultra weights are stored at 16 bits (https://huggingface.co/api/models/moondream/parakeet-ultra, https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3/tree/main).
- FluidVoice writes that Ultra's file "stores its weights at 32 bits" (b). That conflicts with the metadata.
- The v3 baseline was run "in NeMo in bf16".

**Format and license:** `model.safetensors` (Transformers `ParakeetForTDT` layout, 1.26 GB), `config.json`, `tokenizer.json`. No `.nemo` file. CC BY 4.0. (c) `tokenizer.json` and `config.json` are byte-identical to NVIDIA's (same git blob ids).

## 3. NVIDIA Parakeet v3, Canary-1b-v2, Granary

Sources: https://arxiv.org/abs/2509.14128, https://arxiv.org/abs/2505.13404, https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3. All (b) unless marked.

**Data.**
- Canary: 1.7M hours in total. Parakeet v3 used only the ASR part, about 660,000 hours.
- ASR hours per language, Granary plus NeMo ASR Set 3.0 (Table 10): en 284,552 (275,548 + 9,004); es 47,318; fr 41,216; de 31,882; pt 29,886; it 23,477; **ru 22,177 (20,460 + 1,716)**; pl 17,519; cs 15,102; nl 14,007; bg 13,996; ro 12,441; hu 11,884; el 11,034; fi 10,874; lt 10,796; da 10,117; sv 10,025; lv 9,320; et 7,994; hr 6,957; sl 5,861; sk 4,490; mt 4,024; uk 1,124.
- The human-labelled set includes Golos for Russian.
- Canary also trained on 36,000 hours of non-speech audio with empty targets, to reduce hallucinations.
- Granary labels: Whisper large-v3 (beam 5) with Silero VAD and two passes. Clips whose detected language did not match, or that held several languages, were dropped. Hallucination, character-rate, and character-set filters followed. 643,238 of 1,059,596 hours were kept (60.7%). Clips are at most 40 seconds.

**Tokenizer.**
- One SentencePiece BPE for all 25 languages, 8,192 tokens.
- (c) My check of `tokenizer.json`: 7,928 ordinary pieces and 264 special ones, including `<|he|>`, `<|ar|>`, `<|ru|>`.
- (c) Letters are Latin, Cyrillic, and Greek only. **No Hebrew and no Arabic letters.** No "ё".
- (c) Punctuation is only `, . ? ! - ' : % / $ € £ ¿ ¡`. There are no quotation marks, «», parentheses, semicolon, or long dash.

**Recipe for Parakeet v3.**
- Start from a multilingual CTC checkpoint trained on Granary.
- Stage 1: 150,000 steps on 128 A100, learning rate 1e-3, cosine schedule, 15,000 warm-up steps, corpus and language balancing at 0.5.
- Stage 2: 5,000 steps on 4 A100, learning rate 1e-5, no warm-up, on about 7,500 hours of human-transcribed data (https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3/discussions/17).
- Batch size or batch duration: not found.
- For Canary, the short balanced stage cut FLEURS WER from 11.03 to 8.40 and the English average from 8.36 to 7.15.

**Punctuation and capitals.** Whisper labels were corrected by Qwen 2.5-7B-Instruct with a per-language prompt; the correction was kept only if it changed under 5% of characters. WER is reported after removing punctuation and case.

**Weaknesses.**
- Code-switching: NVIDIA's engineer wrote "Its not fully tuned for codeswitching capabilities" after a user's half-English, half-Russian audio came out all English (https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3/discussions/1).
- Language detection: no way to force a language. Users report wrong-language output (discussions 46 and 49; anecdotal).
- Long audio: up to 24 minutes with full attention or 3 hours with local attention. (a) A third party counted 87 skipped passages in 16 long recordings (https://huggingface.co/freetranscribe/parakeet-ft-v1).
- Fine-tuning trap: the Transformers config has `layerdrop: 0.1`, but the model was trained with 0.0. Skipping the last layer gives loss spikes near 2000 (https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3/discussions/50). (c) Ultra's `config.json` carries the same 0.1.
- A question to NVIDIA about Fisher and Golos licensing is unanswered (discussion 52).

## 4. Open ASR Leaderboard

Data: version 1.16.2 of 20 Nov 2026. The results datasets are gated, so I read the tables from the live Space's own config (https://hf-audio-open-asr-leaderboard.hf.space/config). Runs use Hugging Face Jobs on H200; private sets are run by maintainers (https://github.com/huggingface/open_asr_leaderboard). The default average is 7 public sets plus private scripted and private conversational. Parameters and licenses are from each model's Hugging Face page.

**English short-form, top 15 (a).**

| # | Model | Avg WER | RTFx | Parameters | License |
|---|---|---|---|---|---|
| 1 | zoom/scribe_v2.1_pro | 4.87 | n/a | not published | closed |
| 2 | OtterAI/speech-v3.1 | 5.21 | n/a | not published | closed |
| 3 | yoob/yoob-asr-pro-v1 | 5.33 | n/a | not published | closed |
| 4 | microsoft/azure-speech-09-2026 | 5.50 | n/a | not published | closed |
| 5 | opusclip/steno-v1-preview | 5.67 | n/a | not published | closed |
| 6 | Musci-research/Musci-ASR-qwen-1019-hf | 5.70 | 775 | 2.04B | Apache-2.0 |
| 7 | p99lab/audrey-0.7 | 5.70 | n/a | not published | closed |
| 8 | elevenlabs/scribe_v2 | 5.93 | n/a | not published | closed |
| 9 | reson8/rumble-2 | 5.95 | n/a | not published | closed |
| 10 | salesforce-sovereign-intelligence/SOV-Transcribe-1 | 5.96 | 601 | 26.6B (4.6B active) | Apache-2.0 |
| 11 | modulate/multilingual | 5.96 | n/a | not published | closed |
| 12 | oruk/orukqwen-asr-1.7b | 5.97 | 710 | 2.04B | Apache-2.0 |
| 13 | FluidVoice-Labs/fluid-speech-pro | 6.06 | 3,690 | 0.63B | CC BY 4.0 |
| 14 | sophea/asr-k1 | 6.11 | n/a | not published | closed |
| 15 | nvidia/NVIDIA-Nemotron-3.5-Transcribe-30B-A4B-FP8 | 6.12 | 418 | 33.7B | openmdw-1.1 |

**Open models under 1B (a):**
1. fluid-speech-pro 6.06 (0.63B)
2. Banafo/Kroko-ASR-XL-EN-Offline 6.59 (size not found, gated card, custom license)
3. Reson8/Rumble-2-Flash 6.60 (0.51B, Apache-2.0)
4. TheStageAI/thewhisper-large-v3-turbo 6.74 (0.81B, CC BY 4.0)
5. OpenMOSS-Team/MOSS-Transcribe-Diarize 6.91 (0.91B, Apache-2.0)
6. nvidia/parakeet-tdt-0.6b-v2 6.93
7. ibm-granite/granite-speech-5.0-470m-turboctc-nc 6.98 (CC BY-NC-SA)
8. nvidia/parakeet-tdt-0.6b-v3 7.04
9. FermionResearch/Phonon-2.5-English 7.05
10. Qwen/Qwen3-ASR-0.6B-hf 7.07 (0.78B)

Further down: nvidia/canary-1b-v2 8.43, openai/whisper-large-v3-turbo 8.75.

**Multilingual track (a)**, average over Chinese, German, French, Italian, Spanish, Portuguese, Hindi, Dutch: Azure 3.27, gpt-transcribe 4.20, AssemblyAI universal-3-5-pro 4.31, rumble-2 4.32, Nemotron-3.5-Transcribe 4.50 (best open), Qwen3-ASR-1.7B 5.94, whisper-large-v3 7.76. Parakeet v3 and Fluid Speech Pro are unranked (6 of 8 languages).

**Long-form track (a)**: scribe_v2 8.45, reson8/resonant-1 9.74, freetranscribe/parakeet-ft-v1 9.81 (best open, a v3 fine-tune), Nemotron 10.52, cohere-transcribe 11.88, parakeet v3 12.60, whisper-large-v3 13.10.

Changes that break old comparisons: TED-LIUM removed 20 May 2026, URGENT24 added 9 Oct, LibriSpeech dropped from the average 2 Nov. Moondream's 5.80 and today's 6.06 are on different set lists.

## 5. Russian

**Independent benchmark (a)**, by Nikolay Shmyrev and Denis Petrov, test date 7 May 2026, WER %, average over 11 sets (https://huggingface.co/spaces/ESpeech/russian_asr_leaderboard). The authors also make Vosk.

| Model | Avg | Ru LibriSpeech | Common Voice 12 | Golos Crowd | Golos Farfield | Sova | Punctuation and capitals | License |
|---|---|---|---|---|---|---|---|---|
| GigaAM2 CTC + LM | 7.13 | 4.4 | 2.9 | 2.2 | 4.1 | 8.3 | no | MIT |
| GigaAM3 RNNT | 7.19 | 4.4 | 2.6 | 2.6 | 4.3 | 10.2 | no | MIT |
| GigaAM Multi Large CTC | 8.61 | 5.55 | 3.01 | 4.36 | 5.82 | 11.46 | not stated | MIT |
| GigaAM3 RNNT E2E | 10.05 | 6.4 | 2.3 | 10.5 | 6.0 | 12.3 | yes, plus numbers | MIT |
| T-one CTC + LM | 11.62 | 6.2 | 5.5 | 5.6 | 12.5 | 10.1 | no | Apache-2.0 |
| Whisper Podlodka Turbo | 13.36 | 9.3 | 5.2 | 11.1 | 10.9 | 14.0 | yes | Apache-2.0 |
| Vikhr Borealis | 14.37 | 5.9 | 2.9 | 8.0 | 11.3 | 14.5 | punctuation yes | Apache-2.0 |
| **Parakeet TDT v3** | **14.85** | 10.6 | 5.3 | 3.9 | 7.6 | 16.2 | yes | CC BY 4.0 |
| Whisper large-v3 | 15.44 | 9.5 | 5.5 | 14.7 | 17.6 | 15.9 | yes | Apache-2.0 |
| Qwen3-ASR 1.7B | 16.55 | 14.4 | 7.2 | 17.9 | 22.1 | 16.7 | not checked | Apache-2.0 |

(c) Models that write digits are penalised on some sets (GigaAM3 E2E against plain GigaAM3 on Golos Crowd: 10.5 against 2.6), so part of Parakeet's gap is formatting. The gap on LibriSpeech and Sova is real.

**Vendor numbers (b).**
- GigaAM-v3 RNNT: Golos Farfield 3.9, Golos Crowd 2.4, Russian LibriSpeech 4.4, Common Voice 19 0.9, OpenSTT YouTube 10.6, audiobooks 8.2, phone calls 17.4 (https://github.com/salute-developers/GigaAM/blob/main/evaluation.md).
- GigaAM-v3: 700,000 hours of self-supervised pre-training, 4,000 labelled hours, 220–240M parameters, clips up to 25 seconds (https://huggingface.co/ai-sage/GigaAM-v3).
- FLEURS Russian: GigaAM Multilingual 600M 3.0, Whisper large-v3 3.1 (https://huggingface.co/ai-sage/GigaAM-Multilingual).
- FLEURS Russian for Parakeet v3 is 5.51 (NVIDIA), 5.91 (Moondream), 4.92 (FluidVoice), or 7.21 (https://huggingface.co/FermionResearch/Phonon-2.5), depending on the harness. FLEURS numbers are not comparable across vendors.
- An older Vikhr leaderboard (August 2025) exists at https://huggingface.co/spaces/Vikhrmodels/Russian_ASR_Leaderboard.

**Strongest teacher (c).**
- For words: GigaAM-v3 RNNT.
- For punctuation, capitals, and numbers: GigaAM-v3 `e2e_rnnt`, the only strong open Russian model that writes them.
- Sber made those labels with GigaChat Audio (audio plus raw transcript, 10 examples in the prompt). Their test showed comma F1 84.2 for that method against 62.2 for Whisper forced decoding, and a model trained on the Whisper labels fell to 50.3 (https://habr.com/ru/companies/sberdevices/articles/973160/).
- Whisper is a weak Russian teacher (15.44 average).

Data licenses: OpenSTT is CC BY-NC, commercial use by agreement (https://github.com/snakers4/open_stt). Golos uses a custom license reworked from CC BY-SA 4.0 (https://github.com/salute-developers/golos); I read only the first two pages.

## 6. Hebrew

**ivrit.ai leaderboard**, WER %, Space updated 14 Oct 2026 (https://huggingface.co/spaces/ivrit-ai/hebrew-transcription-leaderboard). It is (a) for third-party models and (b) for ivrit.ai's own.

| Model | eval-d1 | eval-whatsapp | saspeech | FLEURS he | hebrew_speech_kan | License |
|---|---|---|---|---|---|---|
| Soniox | 4.8 | 9.0 | 6.5 | 17.7 | 11.4 | closed |
| ivrit-ai/whisper-large-v3 (20250513) | 5.1 | 7.2 | 6.4 | 17.4 | 8.1 | Apache-2.0 |
| ivrit-ai/whisper-large-v3-turbo (20250513) | 5.3 | 7.1 | 6.6 | 18.1 | 8.2 | Apache-2.0 |
| thewh1teagle/zipformer2-66m-streaming-he | 5.3 | 8.8 | 6.4 | 23.4 | 11.8 | CC BY 4.0 |
| Amazon Transcribe batch | 6.6 | 10.4 | 8.5 | 23.0 | 9.0 | closed |
| OpenAI whisper-large-v3-turbo | 8.4 | 12.8 | 10.4 | 28.9 | 15.6 | MIT |
| OpenAI whisper-large-v3 | 9.8 | 13.2 | 9.4 | 26.2 | 13.4 | Apache-2.0 |
| Parakeet he, thewh1teagle (self-reported) | 6.1 | 8.8 | | about 23 | | CC BY 4.0 |
| Parakeet he, dm15 v4 (self-reported) | 7.90 | 11.37 | | 24.71 | | CC BY 4.0 |

The dm15 report says eval-d1 has 17 clips and eval-whatsapp 54.

**Yakov Kolani's fine-tune (b)** (https://huggingface.co/thewh1teagle/parakeet-tdt-0.6b-v3-he, https://github.com/NVIDIA-NeMo/Speech/issues/14140#issuecomment-5920783584):
- Tokenizer: extended, not replaced. A 1,024-piece Hebrew BPE was trained on about 250 hours of transcripts and its new pieces appended after the original 8,192. Vocabulary 9,206.
- (c) My check: the first 8,192 ids are identical to v3, and 1,014 pieces are new (1,011 Hebrew plus `"`, `(`, `)`).
- All old decoder and joint weights were copied back by token id after `change_vocabulary()`. New rows start at the mean of the old rows.
- Decoder and joint used 10 times the encoder learning rate (2e-3 against 2e-4) with 500 warm-up steps. Without this the model stays silent for thousands of steps.
- Validation must run with `use_cuda_graph_decoder: false`, or the WER shows a false 100%.
- Data: about 9,000 hours of ivrit.ai audio labelled by `ivrit-ai/whisper-large-v3-turbo`, filtered at compression ratio 2.2 or less, one pass.
- Compute: not found.
- English: "Hebrew only: English words come out in Hebrew letters." English WER after the fine-tune: not found.

**dm15 fine-tune (b)** (https://huggingface.co/dm15/parakeet-tdt-0.6b-hebrew):
- It replaced the tokenizer with a Hebrew BPE of 1,024. After that the model "could not produce a Latin character at all" (English WER 100%).
- v4: 8,391 hours on 8 RTX 5090, 63,000 steps.
- Keeping only clips where its own output agreed with the Whisper label (CER 0.20 or less), plus 2.8 times more data, cut eval-d1 from 14.19 to 7.90.
- A later bilingual version reached English WER 23.8% on 20 recordings.

**ivrit.ai Whisper turbo (b):** about 5,050 hours (4,700 Knesset, 300 crowd-transcribed, 50 recital), 8 A40, about 55 hours; language detection degraded (https://huggingface.co/ivrit-ai/whisper-large-v3-turbo). The data license is CC BY 4.0 limited to AI training or research, with no voice cloning (https://www.ivrit.ai/en/the-license/).

## 7. Mixed languages in one utterance

- **Utterance concatenation** (NVIDIA, Conformer-RNNT 120M; https://arxiv.org/abs/2306.08753) (b). 10,000 hours of synthetic mixes built from monolingual clips: 17–19 second samples, silence trimmed, amplitude normalised, 0.1 second joins. Synthetic test WER 5.5. Real Miami-Bangor WER 50.0–53.3. Monolingual accuracy was unchanged (LibriSpeech other 5.29 against 5.28–5.38). Models without such data "stay with the language with which the utterance started".
- **Word splicing**, Speech Collage (https://arxiv.org/abs/2309.15674) (b). Up to 34.4% lower mixed error rate with in-domain text, and 16.2% lower WER with none. 10% synthetic data already gives most of the gain.
- **TTS**, CS-FLEURS (https://arxiv.org/abs/2509.14161) (b). It includes Russian-English and 128 hours of synthetic training data. Whisper large-v3 character error is 32.3 for pairs in different scripts against 7.3 for the same script. Adding the synthetic set cut error from 31.77 to 26.24 on seen pairs and from 29.62 to 27.77 on unseen pairs.
- **TTS with a fine-tuned voice model** (https://arxiv.org/abs/2601.00935) (b). Mixed error rate 12.1 to 10.1 and 17.8 to 16.0 on SEAME.
- **Russian-English Whisper-turbo LoRA** (https://huggingface.co/coriollon/whisper-large-v3-turbo-russian-codeswitch) (b). 2,160 TTS sentences with English tech terms, plus 5,000 Russian and 2,000 English samples against forgetting. WER on mixed sentences fell from 24.64 to 9.08; terms written in Latin rose from 12.6% to 74.3%. Pure Russian got about 2.3 points worse. It covers 53 terms.
- **Hebrew-English Parakeet** (https://huggingface.co/dm15/parakeet-tdt-0.6b-hebrew/blob/main/HEBREW_ENGLISH_V7.md) (b). All mixed audio was synthetic. Only 33% of English terms never seen in training came out right. The cause was label conflict: the Hebrew corpus writes English loanwords in Hebrew letters. Equal thirds Hebrew, English, and mixed worked best.
- **English with Hebrew words, one speaker** (https://huggingface.co/spaces/danielrosehill/English-Hebrew-Codeswitching-ASR-Leaderboard) (a). Parakeet v2 13.72; a Parakeet v2 fine-tune 4.96, with plain English unchanged (2.73 to 2.42).
- **A transducer with no language token** (AssemblyAI, 600M; https://arxiv.org/abs/2404.09841) (b) handled sentence-level switches without any mixed training data.
- A published result for training a transducer or FastConformer on Russian-English: not found.

## 8. Most gain per dollar

| Method | Result | Cost | Source |
|---|---|---|---|
| Short second stage on balanced, human-labelled data | Canary FLEURS 11.03 to 8.40 | Parakeet: 5,000 steps on 4 A100 | (b) https://arxiv.org/abs/2509.14128 |
| Filter Whisper labels against existing transcripts, WER 10% or less | Average WER 13.4 unfiltered against 11.7 at thresholds 15–20 | Drops 45% of data at threshold 10 | (b) https://arxiv.org/abs/2311.00430 |
| Two-model agreement: drop clips where the two transcripts differ by more than 20% WER | 1.62M hours kept; supervised data sampled 1.5 times more often | Two inference passes | (b) https://arxiv.org/abs/2404.09841 |
| Consensus filtering across three models | Up to 22.3% and 24.8% better than random selection | Three inference passes | (b) https://arxiv.org/abs/2506.04981 |
| Aggressive selection | 100 filtered hours matched 7,500 unfiltered hours (12.3% WER) | 1.4% of the data | (b) https://arxiv.org/abs/2506.03681 |
| Stricter label pipeline (Granary) | 14,000 hours matched 23,500 hours; FLEURS about 10% better | | (b) https://arxiv.org/abs/2505.13404 |
| Noisy-student pseudo-labels | 11.5% and 24.3% lower WER, more noise-robust | 570,000 hours | (b) https://arxiv.org/abs/2404.07341 |
| Reinforcement learning on WER, then weight averaging | Leaderboard 6.15 to 5.97 (a); public sets 4.94 to 4.76 | 14.3 A100-hours, 54.6 hours of audio | https://huggingface.co/oruk/orukqwen-asr-1.7b |
| Self-training on a failure found in use (skipped passages) | Long-form 12.60 to 9.81 (a); "one hour of data gets about two thirds of the way" | 100 hours of audio, 18 hours on one RTX 3090 | https://huggingface.co/freetranscribe/parakeet-ft-v1 |
| Clean teacher, noisy student | Second-voice WER 20.4 to 10.9 | One RTX 5090 | (b) https://fluidvoice.com/labs/fluid-speech-mini |
| Hard examples | 950 of 4,000 labelled hours were "texts other models got wrong"; 30% lower WER on new domains | | (b) https://habr.com/ru/companies/sberdevices/articles/973160/ |
| Longer distillation with SpecAugment | Stronger than the previous distil model | 98,000 hours, 64 H100, 3 days | (b) https://huggingface.co/distil-whisper/distil-large-v3.5 |

- Cost of that self-training (b): short clips got slightly worse and "some other languages got worse" (same freetranscribe card).
- Moonshine trained on 200,000 hours (32 H100), then 300,000 hours for v2 (8 H100) (https://arxiv.org/abs/2410.15608, https://arxiv.org/abs/2602.12241).
- A 2024–2026 paper with clean before-and-after numbers for noise or reverberation augmentation on a strong pretrained transducer: not found. Only vendor numbers exist (Moondream MUSAN 6.72 to 5.82; FluidVoice above). A Whisper-small study with a clean teacher and noisy student reports gains without figures I could extract (https://arxiv.org/abs/2511.14219).
- CrisperWhisper: I read only the abstract, which has no numbers (https://arxiv.org/abs/2408.16589).

## Five facts that most change the plan

1. **The competitor starts from our model, and its real edge is small.** Pro's independent gain over v3 is 14% overall but 7.5% on private sets. The biggest wins are VoxPopuli (44%) and SPGISpeech in clean mode (36%). Its Russian gain equals Ultra's, and on the Danish leaderboard it is worse than Ultra. The English bar is 6.06 with beam 4; the Russian bar is Ultra itself.
2. **Russian has a ready teacher that is twice as good.** GigaAM-v3 RNNT averages 7.19 against 14.85 for Parakeet v3 on an independent benchmark, under MIT. Its e2e variant writes punctuation, capitals, and numbers. Whisper labels damage commas.
3. **The vocabulary limits what we can output.** No Hebrew letters, no "ё", no «», quotes, parentheses, or long dash. Hebrew needs appended pieces with old weights copied back and a 10-times learning rate on the decoder and joint. Replacing the tokenizer destroys English. The best public Hebrew Parakeet (6.1 and 8.8) still trails ivrit.ai Whisper turbo (5.3 and 7.1) and writes English in Hebrew letters.
4. **Mixed speech needs its own data and a label rule.** NVIDIA says v3 is not tuned for it, and Granary removed multi-language clips. Synthetic data teaches the words it contains (33% on unseen terms) and costs about 2 points on the main language unless monolingual data is mixed back in.
5. **Useful post-training is cheap, and narrow training hurts other languages.** Published gains came from 14 A100-hours, 18 hours on one RTX 3090, one RTX 5090, and 8 RTX 5090 for 8,400 Hebrew hours. English-only training made other languages worse in two cases. Practical traps: set `layerdrop` to 0.0, Ultra ships as 16-bit safetensors with no `.nemo`, and turn off the CUDA-graph decoder for validation.

## What I could not verify

- Fluid Speech Pro: training data, hours, languages, method, compute.
- Mini and Pico: data and hours; Pico's method; any numbers for the multilingual versions.
- Parakeet Ultra and Redux: data, hours, teachers, losses, schedule, compute. The FP32 note does not exist in the sources I read.
- Parakeet v3 batch size or batch duration.
- Any independent test of Ultra or Fluid Speech Pro on Russian sets.
- Parameter counts of closed models and of Kroko-ASR-XL (gated card).
- Compute for Kolani's Hebrew fine-tune, and English WER after it.
- A Russian-English transducer training result.
- Noise-augmentation ablations in papers.
- Full terms of the Golos license; NVIDIA's answer on Fisher and Golos.
- The leaderboard's raw results files are gated; I read the same tables from the live Space.

Raw fetched pages are in `/private/tmp/claude-501/-Users-mikwiseman-Documents-Code-openramble/22dace77-19da-4e5b-a7d6-e691fe6e282c/scratchpad/web`. That folder is cleared on restart, so copy it if you want to keep it.
