Research notes, read on 25 November 2026. Labels: **(a)** measured by an independent party, **(b)** the vendor's or authors' own claim, **(c)** my inference. "Checked" means I read the number at the source myself. Two helper readers read the model cards (section 6) and the dataset cards (section 5) in parallel, and I re-read the claims that change the plan. A claim marked "helper" was read only by a helper. Nothing I read contained instructions aimed at me. I downloaded no data and no weights. A few papers came back as PDF files, and I read them as text.

# Data, teachers and labels for training Parakeet Ultra further

The notes below go beyond [leaders.md](leaders.md) section 8 and [data-licenses.md](data-licenses.md), and they do not repeat the methods and datasets listed there.

## Short answer

- **Better data wins over more data at our scale.** In every controlled comparison I found from 2023 to 2026, a cleaned or selected subset of 2% to 50% of the hours matched or beat the full set. Plain added hours of the same quality stop paying after a few thousand hours per target.
- **Agreement between two different models is the best cheap label filter.** Voting and LLM correction help only when the teachers are about equally good. When one teacher is much better, as GigaAM is for Russian, the other teachers should only filter clips and never vote on words.
- **The final stage that works is cheap and needs no new training method.** Blending the fine-tuned weights back toward the starting weights, and beam search, gave the published leaderboard gains. Reinforcement learning and minimum word error training have no positive published result on a transducer of our size.
- **The bar moved today.** Leaderboard v1.16.3 of 25 November 2026 lists TheStageAI/thewhisper-large-v3-turbo (0.81B, CC BY 4.0) at 5.65, below Fluid Speech Pro's 6.06 (a, checked, https://hf-audio-open-asr-leaderboard.hf.space/config).

## 1. More data, or better data

### 1.1 Word errors against added hours

| Study | Setting | Hours and word errors | Where it flattens | Source |
|---|---|---|---|---|
| Distil-Whisper, Table 11 (b, checked) | Whisper large-v2 labels, a 2-decoder-layer student | 435 h 16.4, 871 h 14.0, 1,742 h 12.9, 3,483 h 12.0, 6,966 h 11.8, 13,933 h 11.6, 21,770 h 11.4 (average WER). Out-of-domain sets: 13.8, 10.5, 9.2, 7.8, 7.7, 7.4, 7.4 | The authors write "diminishing gains" above 13,933 h, and out-of-domain WER stops moving after 3,483 h | https://arxiv.org/abs/2311.00430 |
| WorldSpeech (b, checked) | whisper-large-v3-turbo fine-tuned on 11 low-resource languages | Values are only in a figure | "the steepest gains in the first 200 hours and diminishing returns past 500" | https://arxiv.org/abs/2605.09167 |
| oruk RL study (b, checked) | Qwen3-ASR-1.7B, final English stage | The best run used 55 h. The selected run on 476 h was 0.037 points worse on the nine-set mean | Already flat at 55 h for a last stage | https://oruk.ai/research/orukqwen-rl |
| freetranscribe (b) | Parakeet v3, one failure type | "one hour of data gets about two thirds of the way" | Very early for a narrow fix | leaders.md section 8 |

(c) The Distil-Whisper student is a new decoder trained from scratch, so it needs more data than a fine-tune of a model that already knows the language. For a fine-tune of Ultra, the flat part of the curve should start earlier. I found no curve of this kind for Parakeet or any 0.6B transducer, and none for Russian or Hebrew.

### 1.2 Word errors against label quality

**Random errors in labels cost little, and wrong labels cost a lot.** One controlled study corrupted TED-LIUM 3 transcripts and trained wav2vec 2.0 on them (b, checked, https://arxiv.org/abs/2505.17088, Table 1, greedy WER):

| Share of utterances corrupted | Random errors (5% deleted words, 20% sound-alike swaps, 5% repeats) | Whole utterance garbled |
|---|---:|---:|
| 0% | 7.40 | 7.40 |
| 25% | 7.50 | 12.72 |
| 50% | 7.89 | 46.73 |
| 100% | 9.73 | 80.36 |

(c) Teacher errors are not random. A teacher makes the same mistake every time it hears the same thing, so a student learns the mistake. That is why the filters below remove whole clips instead of hoping errors average out.

**Removing the worst labels gives most of the gain.** Distil-Whisper filtered labels by their WER against the source captions (b, checked, Table 10, same URL as above):

| WER threshold | Data removed | Average WER |
|---:|---:|---:|
| none | 0% | 13.4 |
| 80% | 6.2% | 12.1 |
| 20% | 24.2% | 11.7 |
| 10% | 45.4% | 11.4 |
| 5% | 60.3% | 11.4 |

(c) Removing the worst 6% of clips, mostly hallucinations, gave more than half of the total gain.

**Granary-v2 measured the same thing on a 600M transducer of our type (b, checked, report Table 11, https://research.nvidia.com/labs/nemotron/files/granary-v2.pdf).** NVIDIA trained two English TDT models with about 600M encoder parameters for 300,000 steps each. One used all 347,179 hours. The other used only the 162,846 hours (46.91%) that passed the high-quality gate. The target was the spoken-form text field `tn_raw`.

| Set | High-quality labels only | All labels |
|---|---:|---:|
| AMI | 7.84 | 8.72 |
| Earnings-22 | 5.77 | 6.15 |
| GigaSpeech | 7.33 | 7.41 |
| LibriSpeech clean | 1.13 | 1.10 |
| LibriSpeech other | 2.67 | 2.61 |
| SPGISpeech | 2.74 | 3.08 |
| Voice Arena Monsoon | 3.33 | 3.41 |
| VoxPopuli | 1.68 | 1.57 |
| URGENT24 | 9.56 | 10.11 |
| Mean | 4.67 | 4.91 |

(c) Half the hours gave 5% fewer errors, and the gain was largest on meetings, calls and noise, which are the sets where Ultra is weakest. On the seven public leaderboard sets, this filtered model averages 5.46 and Fluid Speech Pro averages 5.43, so labels of this quality alone bring a transducer of our size to Pro's level on the public sets. NVIDIA's training mix included YODAS2 and YouTube-Commons labels that are not in the public release, so we cannot copy the mix exactly.

**Cleaning by alignment score also beats volume.** OWSM v4 aligned YODAS captions to the audio with CTC segmentation, a method that scores how well the text fits the sound, and dropped recordings with a segment in the lowest 10% of scores (b, checked, https://arxiv.org/abs/2506.00338, Table 2 and Table 3). The pool fell from 283.6k to 166.4k hours. A small OWSM model fine-tuned on the cleaned data scored 4.3 long-form WER against 5.0 without the filter, and 18.7 against 85.7 on the first Common Voice set, where the unfiltered model often looped on repeated tokens.

**Strong pseudo-labels can equal human labels.** Uniphore trained the same Icefall model on human labels and on fused machine labels (b, checked, https://arxiv.org/abs/2506.11089, Table 3). On LibriSpeech 960 h, test-other was 8.32 with human labels and 8.34 with labels from an audio LLM. On 1,410 h of call-centre audio, the machine labels beat the human labels in all four domains, e.g., banking 8.7 against 9.0.

### 1.3 Cases where a few hundred well-chosen hours matched thousands

| Case | Selected | Full set | Result | Source |
|---|---|---|---|---|
| Call-centre speech, Whisper medium and Zipformer | 100 h where three models agree within 5% CER | 7,500 h | Whisper 12.2 against 12.3; Zipformer 13.3 against 14.3. Random 100 h gave 13.3 and 14.8 (b, checked) | https://arxiv.org/abs/2506.03681 |
| Fisher, same models | 100 h by the same rule | about 1,800 to 2,000 h | Whisper 14.1 against 14.8 (b, checked) | same |
| English Granary, CTC models of about 100M trained from scratch | 5%, about 5,100 h of 102,458 h, chosen for speaker, sound and text similarity to the test sets | 102,458 h | Large model: LibriSpeech clean 4.4 against 6.7, other 10.7 against 14.3, Common Voice 23.6 against 25.4, TED-LIUM 5.9 against 6.5 (b, checked) | https://arxiv.org/abs/2603.05819 |
| Granary-v2 English TDT | 162,846 h | 347,179 h | 4.67 against 4.91 (b, checked) | Granary-v2 report |
| oruk RL stage | 55 h | 476 h | 0.037 points better with less (b, checked) | oruk article |

(c) The Apple study selected clips that resemble the test sets, so part of its gain comes from matching the domain of the test sets, and its models are small and trained from scratch. The pattern across all five cases is the same, which is that selection by label agreement or by domain beats adding hours.

### 1.4 Answer to question 1

(c) We need better data, not more. For each target, e.g., Russian words or English meetings, a few thousand hours of agreement-filtered labels should reach the flat part of the curve, and a few hundred hours of trusted human labels are worth upsampling. The money in TRAINING.md part 3 should go into labelling more audio with more independent teachers and then keeping only the clips where they agree, rather than into two passes over 15,000 hours.

## 2. Combining several teachers

### 2.1 Measured gains by method

| Method | Measured result | Works across tokenizers and text formats? | Source |
|---|---|---|---|
| Word-level majority vote across three systems | Label WER 14.36 against 14.54 for the best single system on call-centre audio, 12.99 against 13.32 on GigaSpeech. On LibriSpeech train the vote was worse than the best single system, 1.94 against 1.12 (b, checked) | Yes, after text normalization | https://arxiv.org/abs/2506.11089 |
| ROVER of Whisper large-v3, Canary and Parakeet v3 | 3.92 against 6.26 for Whisper alone on LibriSpeech and TED-LIUM 3, about 3 times slower. The paper does not compare with Parakeet alone (b, checked) | Yes, after normalization | https://arxiv.org/abs/2603.25750 |
| LLM reading a word confusion network, Llama 3.2 1B fine-tuned on 289 h of labelled in-domain data | Label WER 11.60 against 14.54 best single on call-centre audio (b, checked) | Yes | https://arxiv.org/abs/2506.11089 |
| Audio LLM (Qwen2-Audio) reading the audio and the confusion network, same fine-tuning data | Label WER 9.30 against 14.54, and 11.75 against 13.32 on GigaSpeech (b, checked) | Yes | same |
| LLM correction of one system's N-best list (HyPoradise), LLaMA-13B with a low-rank adapter fine-tuned on in-domain pairs | WSJ 4.5 to 2.2, CHiME-4 11.1 to 6.6, TED-LIUM 3 8.5 to 4.6, Common Voice accented 14.8 to 11.0, SwitchBoard 15.7 to 14.1, CORAAL 21.4 to 19.2. Without fine-tuning, 10 examples in the prompt gave smaller gains, e.g., CHiME-4 bus 18.8 to 15.9. The authors write that LibriSpeech at 1.8% left little room (b, checked, Tables 2 and 3) | Single system only | https://arxiv.org/abs/2309.15701 |
| Agreement filtering across different models | 100 h kept by three-model agreement matched 7,500 h (section 1.3). In an iterative setup, agreement selection beat random selection by 4.4% (10.8 against 11.3) (b, checked) | Yes, after normalization | https://arxiv.org/abs/2506.03681, https://arxiv.org/abs/2506.04981 |
| Soft against hard targets for transducer distillation, Google, 0.6B, 60k h public and 600k h in-house | Hard targets work better when teacher and student differ in architecture. Soft targets work better in self-training. Soft-target noisy student gave 8% fewer errors on LibriSpeech dev-other (b, checked from the abstract) | Soft targets need the same vocabulary | https://arxiv.org/abs/2210.05793 |
| On-policy distillation across tokenizers (GOLD), Rumble-2-Flash | The student writes a transcript and the teacher scores each token. Tokens are merged where the tokenizers split text differently. Leaderboard 7.07 for the base Qwen3-ASR-0.6B to 6.60 (a). Method from the vendor blog (b) | Yes, for decoder models | https://huggingface.co/blog/rumble-2-flash |
| On-policy distillation over the union of teacher and student top tokens, ARK-ASR 0.6B | LibriSpeech other 7.17 to 5.50, and to 4.56 with a first stage on 2,000 h of teacher labels (b, checked) | Yes, for decoder models | https://arxiv.org/abs/2605.28139 |
| Iterative self-training, the student becomes the next teacher | Incremental rounds with agreement selection gave 13.9 to 10.8 (22.3%) against one round on random data for Zipformer on call-centre audio. Whisper medium got worse after round 2 (b, checked) | Not needed | https://arxiv.org/abs/2506.04981 |

### 2.2 What follows for us

- **Voting needs teachers of similar quality.** (c) In the Uniphore table, the vote and the LLM fusion lost to the best single system on the one set where that system was far ahead (1.12 on LibriSpeech). GigaAM-v3 makes 1.5 to 2.5 times fewer Russian errors than Ultra in our own measurement, so a vote with Ultra or Whisper would add Ultra's and Whisper's errors to GigaAM's words. For Russian, GigaAM should write the words and a second model should only decide whether a clip is kept.
- **The second model must be independent.** (c) The plan in TRAINING.md keeps a Russian clip when the plain and the punctuating GigaAM-v3 variants agree. Both variants share Sber's pre-trained encoder and training data, so they tend to make the same mistakes, and their agreement removes few wrong labels. Every agreement filter with a published gain used models of different families: Whisper, Zipformer and Parakeet in the Idiap papers, and Qwen3-Omni with Qwen3-ASR, or Parakeet with Whisper, in Granary-v2.
- **Different tokenizers and text formats only need hard labels and a shared normalizer.** Granary-v2 compares primary and recovery transcripts after the Open ASR Leaderboard normalizer. It accepts a clip when WER is at most 0.01, or, when the written form changed the text, when WER minus the group's average WER is at most 0.01 (b, checked, report Table 5). (c) For us, the teachers' words are compared after one normalizer per language, and the text we train on comes from one designated teacher, so formats never mix.
- **Soft targets are possible from Ultra-family teachers.** Fluid Speech Pro is CC BY 4.0 and its `tokenizer.json` has the same size as Ultra's, 1,159,960 bytes, with a different file hash (checked, https://huggingface.co/api/models/FluidVoice-Labs/fluid-speech-pro?blobs=true and https://huggingface.co/api/models/moondream/parakeet-ultra?blobs=true). (c) If a diff shows the same 8,192 pieces, Pro can give soft targets in English, the way the clean Ultra gives them in the noise plan. Pro also ships a `.nemo` file of 2.63 GB.
- **LLM correction of labels is not cheap for us.** (c) Every large LLM gain above came after fine-tuning the LLM on hundreds of hours of human labels from the same domain. We have 754 h of Russian human labels, which could train such a corrector, but no published result shows it beating GigaAM alone on Russian.

## 3. Punctuation, capitals and numbers in pseudo-labels

### 3.1 What the newest pipeline does (Granary-v2, b, checked)

- NVIDIA tested three text models on English AMI, Dutch and Russian samples (report Appendix H, qualitative only). Qwen3.5-35B-A3B "actively corrects" spelling and recognition errors, joins fragments and adds quotation marks, which changes the spoken words. Qwen3.6-27B usually kept the words but converted numbers aggressively, e.g., it turned an expression meaning "half a day" into 1/2. Qwen3.5-122B converted Russian brand names and abbreviations into Latin letters more often. NVIDIA chose Qwen3.6-27B-FP8 for word preservation and cost.
- The punctuation prompt allows changes to punctuation and case only, with the words in their original order. A check restores the input text when the output is empty, adds Latin words outside an allowed set, or changes the word count (Appendix B.2). Disfluency removal fails when the output has fewer than half the input words for inputs of 8 or more words.
- Every clip gets four text forms. `tn_raw` is the spoken form with fillers and numbers in words. `itn_raw` is the written form with fillers. `itn_clean` is the written form without fillers. `code_switched_text` writes English words in Latin letters inside other scripts, which is our rule for Russian and Hebrew.
- For audio with a human transcript, Qwen3-Omni listens to the audio and improves the transcript in 15 languages, including English and Russian. NVIDIA published no measurement of this step.
- These text stages read only text. No step checks the written form against the audio.

### 3.2 Other measurements

- **Consistent machine punctuation generalizes better than book punctuation.** A transducer trained on LibriSpeech with punctuation from a BERT restorer (Rpunct), instead of the original book punctuation, had worse punctuation on LibriSpeech itself (punctuation error rate 44.43 against 30.39) and much better punctuation on other sets, Common Voice 27.28 against 64.87 and AMI 71.82 against 97.02 (b, checked, https://arxiv.org/abs/2311.17741, Tables I and II). WER was the same or slightly better, e.g., LibriSpeech clean 2.35 against 2.45 and Common Voice 27.81 against 29.23.
- **An audio-aware LLM writes better commas than forced decoding.** Sber's comma F1 of 84.2 against 62.2 is in leaders.md section 5.
- **Alignment checks.** The OWSM v4 alignment-score filter in section 1.2, and Granary-v2's rule of 4 to 30 characters per second, are the checks with published numbers.

### 3.3 Answer to question 3

Methods that keep the words and improve punctuation and numbers:

- An LLM that may only change punctuation, case and number forms, with a hard check on the words. Granary v1 used a 5% character change limit. Granary-v2 checks word counts and new Latin words and falls back to the input text. (b)
- An audio LLM that reads the audio with the transcript, as Sber did. It gave the best commas, and it costs more. (b)
- (c) A round-trip check of my own design, which no paper measures. Convert the LLM's written form back to the spoken form with a text normalizer, compare it word by word with the teacher's plain transcript, and keep the written form only when the two match exactly. The check catches the "half a day" to 1/2 error, because the spoken form of 1/2 does not match "half a day". Clips that fail keep the plain words with punctuation only.

I found no paper that measures word accuracy before and after LLM punctuation of pseudo-labels with numbers. All the numbers above are about the punctuation or about the final model.

## 4. Choosing which clips to train on

| Method | Measured gain | Source |
|---|---|---|
| Agreement of different teachers | The largest and most consistent gain. 100 h at under 5% CER agreement beat random 100 h by 1.1 to 1.9 points and matched 7,500 h. Granary-v2 kept 47% and gained 5% (b, checked) | https://arxiv.org/abs/2506.03681, Granary-v2 report |
| One teacher's own confidence (average log probability) | 13.8 against 13.9 for random selection, no gain (b, checked) | https://arxiv.org/abs/2506.04981 |
| WER against existing captions, e.g., YODAS uploader captions | Dropping clips above 10% WER, 45% of the data, gave 11.4 against 13.4 (b, checked) | https://arxiv.org/abs/2311.00430 |
| Alignment score, CTC segmentation | Dropping the lowest 10% of recordings gave long-form 4.3 against 5.0 (b, checked) | https://arxiv.org/abs/2506.00338 |
| Domain match by embedding similarity to the test sets | 5% beat 100% on every set (section 1.3). Pure diversity without similarity was the worst setting, e.g., speaker embeddings gave LibriSpeech clean 14.0 with diversity only and 10.8 with similarity weight 0.7 (b, checked) | https://arxiv.org/abs/2603.05819 |
| Diversity of speakers, sound or text, for self-supervised pre-training | "no clear improvements over random sampling". Keeping the longest utterances matched the full set with half the data (b, from the abstract) | https://arxiv.org/abs/2601.20896 |
| Hard clips only, with machine labels | "Training only on difficult clips made all seven candidates in that comparison worse" (b, checked) | https://oruk.ai/research/orukqwen-rl |
| Hard clips with human labels | Sber's 950 hard hours of 4,000 gave 30% fewer errors on new domains (b) | leaders.md section 8 |
| Audio quality, e.g., DNSMOS | No ASR training result found. For a model that must handle noise, I would not filter by audio quality (c) | not found |
| Curriculum, easy clips first | No result found for a strong pretrained transducer | not found |

(c) Hard clips help only when their labels are trusted, because the teacher's errors sit exactly on the hard clips. Our trusted hard clips are the 754 h of Russian and 350 h of Hebrew human transcripts, and the clips in them where Ultra fails can be upsampled. Noise robustness should come from adding noise to clean, agreeing clips, as in the FluidVoice method already in the plan, and not from keeping noisy clips whose labels nobody can check.

## 5. Ready-made labelled data

### 5.1 Granary-v2 (b, checked in the report unless marked)

- Released 28 October 2026 as label files only, https://huggingface.co/datasets/nvidia/Granary-v2. The labels are OpenMDW-1.1, except the People's Speech labels, which are CC BY-SA 4.0.
- NVIDIA processed 843,579 hours from 19 sources in 48 languages. The public release has 16 sources and 463,062 hours. The release leaves out every label made from YODAS2, YouTube-Commons and ReazonSpeech-v2. The card gives 419,974 hours after a November cleanup (helper).
- Teachers by language group (Table 15 and 16). Group A is Qwen3-Omni-30B-A3B-Instruct with Qwen3-ASR-0.6B as recovery, for 15 languages including English, Russian, German, French, Spanish, Italian, Portuguese and Dutch. Group C is parakeet-tdt-0.6b-v3 with Whisper large-v3 as recovery, for Czech, Danish, Finnish, Greek, Hungarian, Polish, Romanian and Swedish. Group D is Whisper large-v3 with Parakeet v3 as recovery, for Bulgarian, Croatian, Estonian, Latvian, Lithuanian, Maltese, Slovak, Slovenian and Ukrainian. Hebrew uses ivrit-ai/whisper-large-v3 with Whisper large-v3 as recovery.
- No label WER against human references is published. The only quality number is the English TDT comparison in section 1.2.

Public sources whose audio we have already cleared (hours from the card, helper):

| Source | Languages | Hours | High-quality hours | Use for us (c) |
|---|---:|---:|---:|---|
| VoxPopuli unlabelled audio, CC0 | 23 | 338,011 | 112,877 | Replay for the 22 other languages and English parliament speech, with no labelling cost |
| LibriLight | English | 49,283 | 25,898 | Read English with four text forms |
| MLS | 8 | 7,773 | 3,070 | Read speech |
| Common Voice 26 | 39 | 3,834 | 2,832 | Human text already exists. The new part is the text forms |
| VoxPopuli, relabelled ASR subset | 16 | 1,270 | 526 | |
| Europarl-ASR | English | 1,020 | 605 | |
| LibriSpeech-PC | English | 953 | 953 | |
| FalAR | Portuguese | 4,703 | 1,605 | New to us, CC BY 4.0 |
| AMI headset | English | 69 | 24 | |

What Granary-v2 cannot replace:

- **Russian.** The public Russian labels cover only Golos (1,111 h), Dusha (147 h), FLEURS and Common Voice (helper, from the file listing). Golos and Dusha audio is not cleared for us. Our Russian labelling stays as planned.
- **Hebrew.** Only FLEURS and Common Voice, about 12 hours.
- **English YODAS and People's Speech.** The YODAS labels are not released, and the People's Speech labels are CC BY-SA 4.0.
- **Group C languages.** (c) Their labels come from parakeet-tdt-0.6b-v3, the model Ultra started from. They help the model keep those languages and cannot make it better in them.

### 5.2 Other sets released in 2025 and 2026 (helper unless marked)

| Set | What it gives us | License | Verdict (c) |
|---|---|---|---|
| OWSM v4 cleaned YODAS, https://huggingface.co/datasets/espnet/yodas_owsmv4 | A ready list of YODAS clips that passed realignment, two language checks and the alignment score filter, 166,400 h in all (checked in the paper). English 74,566 h, Russian 15,692 h, no Hebrew (helper, from the stats file) | cc-by-3.0 | Use it as the first filter of YODAS audio before labelling, at no cost |
| YODAS v3, https://huggingface.co/datasets/espnet/yodas3 | "over 1.1 million hours", 147 languages, submitted 24 September 2026 (checked in the abstract, https://arxiv.org/abs/2609.29448). Helper estimates from file sizes: about 29,000 to 33,000 h Russian and 1,700 to 1,900 h Hebrew. Captions are mostly YouTube's automatic captions (helper) | Abstract says CC BY 3.0, the card tag says cc-by-4.0 (checked) | A new pool of Hebrew audio. Not needed for Russian, where YODAS-Granary already gives 20,000 h |
| Mumospee V3 | Russian 2,027 h, English 8,537 h, Whisper turbo labels | CC BY 4.0, audio must be fetched from YouTube | No, the audio rights are doubtful |
| HiFiTTS-2 | 36,700 h English | CC BY 4.0 | Same LibriVox audio as LibriLight |
| EuroSpeech | 61,006 h of parliament speech, English 2,609 h | Differs by parliament | Only the Italian (CC BY 4.0) and French parts look usable |
| LEMAS, OLMoASR-Pool, VoxBox | Large | Mixed, research-only or non-commercial upstream | No |

### 5.3 Spontaneous conversational speech

- **ICSI Meeting Corpus**, about 70 hours of meetings with human transcripts. The page says "All of the signals and transcription, and some of the annotations, have been released publicly under the Creative Commons Attribution 4.0 International Licence (CC BY 4.0)" (checked, https://groups.inf.ed.ac.uk/ami/icsi/). It is the only new open conversational English set.
- **DiPCo**, dinner party recordings, about 5 hours, CDLA-Permissive-1.0 (helper).
- **Common Voice Spontaneous Speech 5.0**: English 8.39 validated hours, Russian 2.49, no Hebrew (helper).
- **CANDOR**, about 860 hours of video calls with machine transcripts, under its own license that allows commercial use and forbids redistribution (helper). A person must read the license.
- **Out**: CHiME-5 and 6 (CC BY-SA 4.0), Spoken Wikipedia (CC BY-SA 4.0), Switchboard and Fisher (LDC), Seamless Interaction (CC BY-NC 4.0).
- I found no open Russian or Hebrew dialogue set with a usable license.

## 6. What the best recent models of this size did

Leaderboard v1.16.3, 25 November 2026, per set (a, checked for the four rows marked, helper for the others):

| Model | AMI | Earn22 | Giga | SPGI | URGENT | Monsoon | Vox | Private scripted | Private conversational | Average |
|---|---|---|---|---|---|---|---|---|---|---|
| parakeet-tdt-0.6b-v3 (checked) | 9.42 | 5.85 | 7.99 | 3.63 | 11.52 | 4.14 | 3.05 | 4.27 | 13.53 | 7.04 |
| parakeet-tdt-0.6b-v2 | 9.09 | 6.76 | 8.15 | 1.94 | 11.42 | 3.89 | 3.78 | 3.63 | 13.70 | 6.93 |
| fluid-speech-pro (checked) | 7.55 | 5.42 | 7.51 | 2.31 | 9.83 | 3.71 | 1.70 | 3.67 | 12.80 | 6.06 |
| thewhisper-large-v3-turbo (checked) | 7.01 | 5.09 | 7.37 | 1.66 | 8.62 | 3.31 | 1.66 | 3.79 | 12.31 | 5.65 |
| Edge0/ARK-ASR-0.6B (checked) | 8.61 | 6.75 | 7.37 | 2.63 | 12.49 | 3.43 | 2.76 | 3.68 | 13.06 | 6.75 |
| Kroko-ASR-XL-EN | 7.68 | 6.51 | 7.61 | 2.99 | 10.58 | 4.08 | 2.41 | 3.91 | 13.52 | 6.59 |
| Rumble-2-Flash | 9.24 | 6.45 | 7.56 | 3.08 | 10.25 | 3.56 | 2.43 | 3.71 | 13.14 | 6.60 |
| Qwen3-ASR-0.6B | 9.33 | 7.83 | 7.62 | 2.74 | 11.56 | 4.23 | 2.90 | 3.92 | 13.47 | 7.07 |

**Fine-tunes on the public sets' training data do not move the private sets (a, helper).** Musci's reinforcement learning on Qwen3-ASR-1.7B lowered the public mean from 5.75 to about 5.15, while the private sets went from 2.87 to 2.96 and from 12.29 to 12.32. Fluid Speech Pro is the exception, because it gained 0.60 and 0.73 points on the two private sets against v3. (c) Two of the nine sets in the average are private, and the private conversational set has the most errors of all nine, so conversational speech is where a durable gain must come from.

Per model (details in the sources, (b) unless marked):

- **oruk/orukqwen-asr-1.7b** (checked, https://oruk.ai/research/orukqwen-rl). GSPO reinforcement learning on Qwen3-ASR-1.7B with 64 samples per clip and the reward 1 minus WER, on 54.6 h of English, with three continuations averaged into one model. The averaged model alone scored 4.95 against 4.94 for the base, so it gave no gain. The released model is the base plus half the difference to the averaged model, which scored 4.757. Larger data (476 h) was worse, hard clips only were worse, and consensus labels from several recognizers "looked better on one development set and significantly worse on another, largely through deletions". Beam search gave about half of a later candidate's gain. Rounding the averaged weights to 16 bits changed 29 of 200 transcripts. The same group's reinforcement learning on a TDT model did not beat a plain supervised control, 10.127 against 9.962 on AMI (helper).
- **freetranscribe/parakeet-ft-v1.** The model labelled its own data. A harness found the passages the model skipped and made it transcribe them, on about 100 h from 809 YouTube recordings. Learning rate and steps are not published. Most of v3's gain on Earnings-22 came from decoding alone, 13.75 to 11.14, with longer local attention, cuts at pauses and 5 s overlaps (helper, https://huggingface.co/freetranscribe/parakeet-ft-v1).
- **Reson8 Rumble-2-Flash.** On-policy distillation from the larger Rumble-2 into a Qwen3-ASR-0.6B student, with GOLD for the different tokenizers (checked, https://huggingface.co/blog/rumble-2-flash). Data, hours and steps are not published.
- **Qwen3-ASR-0.6B.** About 40M hours of pseudo-labelled speech for the encoder, then a smaller supervised set, then GSPO reinforcement learning on about 50,000 utterances: 35% Chinese and English, 35% other languages, 30% hard conditions. The reward is not described (helper, https://arxiv.org/abs/2601.21337).
- **IBM granite-speech-5.0-470m-turboctc** (checked, https://arxiv.org/abs/2609.20104 and https://huggingface.co/blog/ibm-granite/granite-speech-5-0-470m-turboctc). A CTC model trained on about 60,000 h, including 2,740 h of synthetic speech: 2,000 h of joined multi-speaker clips, 500 h of joined Earnings-22 clips, and 240 h of numbers written by gpt-oss and spoken by StyleTTS 2. Stages on the public sets: AdamW 5.99, Muon 5.93, MuonP 5.83, LLM distillation 5.75, robust fine-tuning with weight interpolation at 0.4 gave 5.72. The non-commercial variant adds GigaSpeech (10,000 h) and SPGISpeech (4,900 h) and scores 4.85 against 5.00.
- **Edge0/ARK-ASR-0.6B** (checked, https://arxiv.org/abs/2605.28139). An audio encoder with a Qwen2 decoder, 100,000 h of supervised data, 2,000 h of teacher labels, then on-policy distillation from a frozen Qwen-ASR teacher.
- **NVIDIA parakeet-tdt-0.6b-v2.** About 120,000 h, of which 10,000 h are human transcripts and 110,000 h are pseudo-labels from YouTube-Commons, YODAS and LibriLight, then 2,500 steps on 4 A100 over about 500 h of human data (helper, https://huggingface.co/nvidia/parakeet-tdt-0.6b-v2).
- **FermionResearch Phonon-2.5-English.** A v3 retrain whose NOTICE file names CHiME-6 and SPGISpeech. The average is 7.05 against 7.04 for v3, with AMI, SPGI and VoxPopuli better and Earnings and URGENT worse (a, helper).
- **TheStageAI thewhisper-large-v3-turbo.** A fine-tune of whisper-large-v3-turbo under CC BY 4.0 (checked, https://huggingface.co/TheStageAI/thewhisper-large-v3-turbo). The training data and method are not published.
- **Banafo Kroko-ASR-XL-EN.** A Zipformer transducer of 148M parameters evaluated with beam 6. Its license forbids training on its outputs (helper). It cannot be a teacher.
- **Moondream Ultra and Redux, FluidVoice Pro and Mini.** Nothing new since leaders.md. Moondream was acquired by Prime Intellect on 14 October 2026 (helper, https://moondream.ai/blog).
- **orukeet**, a v3 fine-tune by oruk. FLEURS over 25 languages improved from 11.01 to 9.85, while Greek went from 21.07 to 30.81 and Golos far-field Russian from 7.98 to 9.10 (helper). The regressions show again why every batch must replay all languages.

(c) Teachers we may use for English, ranked by leaderboard average: thewhisper-large-v3-turbo 5.65 (CC BY 4.0), Fluid Speech Pro 6.06 (CC BY 4.0, Ultra's family), Nemotron 3.5 Transcribe 6.12 (OpenMDW, 30B), Qwen3-ASR-1.7B 6.15 (Apache-2.0). Musci and oruk-fourier trained on leaderboard training prompts that may include research-only sets, so I would not use their outputs.

## 7. Final-stage methods

| Method | Measured gain | Model | Source |
|---|---|---|---|
| Blend of the fine-tuned weights with the starting weights, half and half | 4.95 to 4.757 on nine public sets, the whole gain of the release (b, checked) | Qwen3-ASR-1.7B after reinforcement learning | https://oruk.ai/research/orukqwen-rl |
| Weight interpolation at 0.4 inside robust fine-tuning | 5.75 to 5.72 for the whole stage (b, checked) | IBM CTC 470M | https://arxiv.org/abs/2609.20104 |
| Averaging of several checkpoints alone | No gain, 4.95 against 4.94 (b, checked) | Qwen3-ASR-1.7B | oruk article |
| Beam search with the joint network, ALSD++ beam 6, no language model | TDT trained on 24,000 h: SPGI 6.37 to 5.87, Europarl 10.23 to 10.21, SLURP 23.42 to 22.95, about 4% slower on SPGI (b, checked) | TDT | https://arxiv.org/abs/2506.00185 |
| The same beam search with an n-gram language model | SPGI 6.37 to 4.43, Europarl 10.23 to 9.79, SLURP 23.42 to 19.50 (b, checked). The paper's n-gram models are matched to each test domain | TDT | same |
| Beam 4 on Fluid Speech Pro | "about 0.6% fewer errors" than greedy, relative or absolute not stated (b) | TDT | leaders.md |
| Beam 3 in oruk's later candidate | 4.757 to 4.708, about half the candidate's gain (b, checked) | Qwen3-ASR | oruk article |
| Minimum word error rate training | 600M Conformer RNN-T on LibriSpeech: test-other 2.7 to 2.9, worse than the start. The oracle among the beam hypotheses is 1.4 (b, checked, Tables 1 and 3) | RNN-T | https://arxiv.org/abs/2306.01789 |
| Reinforcement learning on edit distance | Same model: test-other 2.7 to 2.6 (b, checked) | RNN-T | same |
| Reinforcement learning on a TDT model | Did not beat a supervised control, 10.127 against 9.962 on AMI (b, helper) | TDT | https://oruk.ai/research/orukeet |
| Minimum word error rate training, 2020 | 18.6% fewer errors on LibriSpeech over a weaker baseline (b, from the abstract) | RNN-T | https://arxiv.org/abs/2007.13802 |

(c) The 2020 gain is from a much weaker starting model. On strong transducers the measured gains of sequence training are 0 to 4%, and they cost new code and many GPU hours. Interpolation toward the starting model and beam search cost almost nothing and have measured gains, and interpolation also protects the 22 languages we do not target. Keep 32-bit master weights through averaging, because oruk saw 29 of 200 transcripts change after rounding to 16 bits.

## Recommended recipe for about 1,000 USD

Prices assume an H100 at 2.50 USD an hour. GPU hours come from compute.md, so every cost here is my estimate (c). Gains are the published effects of the same method, and how much of each gain transfers to Ultra is my inference.

| Step | What to do | Cost | Expected gain and its evidence |
|---|---|---|---|
| 0 | On the Mac, fix one text convention per language and one normalizer for comparing teachers. Write the round-trip check from section 3.3. Build a conversational English test from AMI and ICSI test meetings as a stand-in for the private conversational set | 0 | Prevents format conflicts between teachers. No published number |
| 1 | English, free labels. Take the Granary-v2 `high_quality` labels for LibriLight, VoxPopuli English, MLS English and Europarl-ASR, in the written form that matches Ultra's output | 0 GPU. Download only the audio of the clips we train on, because LibriLight alone is 3.05 TB | Granary-v2's filter alone gave 5% fewer errors at equal steps, with AMI 10% and URGENT 5% better (section 1.2) |
| 2 | English, our own labels for conversational and noisy speech. Label People's Speech clean, YODAS English from the OWSM v4 list, AMI and ICSI with thewhisper-large-v3-turbo, and check with Fluid Speech Pro, which is a different family. Keep clips whose normalized WER between the two is at most about 5%. Use the human transcripts where they exist | About 12 to 20 GPU hours, 30 to 50 USD, for about 5,000 h | Three-model agreement under 5% matched 75 times the data (section 1.3). Pro's real edge over v3 is on AMI, URGENT and the private sets, which are the domains of this step |
| 3 | Russian. Start from the OWSM v4 list of cleaned Russian YODAS, 15,692 h. GigaAM-v3 writes the words. Ultra, or Canary-1b-v2, decides whether a clip is kept. Keep the best 3,000 to 4,000 h of about 8,000 labelled. Add the 754 h of human transcripts, upsampled twice, with the clips where Ultra fails upsampled again. Punctuation and numbers come from an LLM pass with the word check, or from GigaAM's punctuating variant where its words equal the plain variant's | About 10 to 25 USD for GigaAM labels, 5 USD for the check model, 10 to 30 GPU hours for the LLM pass | GigaAM makes 43% fewer errors than Ultra on our four sets. No published result tells how much of that a student recovers. The 15% pass rule in TRAINING.md is plausible |
| 4 | Hebrew. ivrit-ai/whisper-large-v3-turbo writes the words, and our shipped Hebrew Parakeet decides whether a clip is kept. Keep 3,000 to 5,000 h. Add the 350 h of human transcripts, upsampled | About 12 to 30 GPU hours, 30 to 75 USD | dm15's agreement filter with 2.8 times more data cut eval-d1 from 14.19 to 7.90 (leaders.md) |
| 5 | Replay for the 22 other languages. Granary-v2 `high_quality` VoxPopuli, MLS and Common Voice labels. For Czech, Danish, Finnish, Greek, Hungarian, Polish, Romanian and Swedish, prefer Common Voice human text, because the Granary labels there are v3's own output | 0 GPU | Keeps the other languages level. orukeet, a v3 fine-tune, went from 21.07 to 30.81 in Greek |
| 6 | Noise, joined languages and cut pieces, as TRAINING.md describes, applied to the clips kept above | Inside step 7 | As in TRAINING.md |
| 7 | One combined run on about 10,000 to 12,000 kept hours for 1.5 passes, after the five trials | 20 to 36 GPU hours, 50 to 90 USD, plus the trials' 150 USD | Section 1. Selection beats volume |
| 8 | Final stage. Average the last checkpoints in 32-bit, then sweep a blend with Ultra from 0.3 to 0.7 and keep the best on held-out sets. Decode with beam 4 using the joint network. Try a general n-gram model per language only if beam alone stalls | 5 to 10 GPU hours, 15 to 25 USD | oruk: the blend gave 0.18 points against the base on nine sets. NVIDIA: beam 6 gave SPGI 6.37 to 5.87 on a TDT. Fluid: about 0.6% |

The total is roughly 350 to 500 USD, which leaves room for the phone model and for a second round of steps 2 to 4 if a trial shows the labels limit the gain. I would not spend money on reinforcement learning, minimum word error training, LLM correction of labels at scale, or training on hard clips with machine labels, because section 7 and section 4 show no gain from them at this size.

## Five findings that change TRAINING.md

1. **The target moved.** TheStageAI/thewhisper-large-v3-turbo scores 5.65 under 1B parameters on leaderboard v1.16.3 of 25 November 2026, and it is CC BY 4.0. Beating Fluid Speech Pro's 6.06 no longer makes us the best open model under 1B. The same model is now the best English teacher we may use.
2. **Label 15,000 hours, but train on the agreeing half.** Granary-v2 trained a 600M TDT on 47% of its hours and got 5% fewer errors than with all of them. Three-model agreement on 100 h matched 7,500 h, and oruk's 476 h lost to its 55 h. Part 3 of the budget should buy more teachers and more selection, not two passes over everything.
3. **The Russian agreement check must use a second model family.** Two variants of GigaAM share an encoder and agree on the same mistakes. Every published agreement gain used models of different families. Ultra or Canary-1b-v2 should decide which clips to keep, and GigaAM alone should write the words, because voting with weaker models made labels worse when one teacher was far ahead (1.94 against 1.12 on LibriSpeech).
4. **Granary-v2 removes the labelling cost for English read speech and for the 22 other languages, and gives nothing for Russian or Hebrew.** About 26,000 high-quality hours of LibriLight, 113,000 of VoxPopuli in 23 languages, plus MLS, Europarl and Common Voice, are labelled by Qwen3-Omni or Whisper under OpenMDW. The money goes to conversational English, Russian and Hebrew instead.
5. **Drop "train for fewer word errors directly" from the leaderboard stage.** Minimum word error training made a 600M RNN-T worse (2.7 to 2.9), and reinforcement learning on a TDT lost to plain training. The published leaderboard gains came from blending with the starting weights and from beam search. The private sets, which RL on public training data did not move, need conversational data such as ICSI and AMI.

## What I could not verify

- A curve of word errors against added hours for fine-tuning any 0.6B transducer, or any model on Russian or Hebrew.
- How much of a teacher's advantage a student of Ultra's size recovers, e.g., how much of GigaAM's 43% Ultra could gain.
- A 2024 to 2026 measurement of confidence-weighted ROVER with modern teachers, and of curriculum training on a strong pretrained transducer.
- Any published WER of Granary-v2 labels against human transcripts, and any measurement of its Qwen3-Omni improvement of human transcripts.
- A measurement of word accuracy before and after LLM punctuation of pseudo-labels with numbers.
- Soft-target distillation across different tokenizers for a transducer. The only published methods are for decoder models.
- Whether Fluid Speech Pro's vocabulary is identical to Ultra's. The files have the same size and different hashes.
- Hours per language in the Granary-v2 public release, and YODAS v3 hours per language. The YODAS v3 Russian and Hebrew hours are a helper's estimates from file sizes, and the license tag on the card (CC BY 4.0) differs from the abstract (CC BY 3.0).
- The license texts of CANDOR, and the source of the 4.85 against 5.00 IBM figures beyond IBM's blog.
- Training data and methods of thewhisper-large-v3-turbo, Fluid Speech Pro, Parakeet Ultra and Redux, Kroko and Rumble-2-Flash.
- Whether the n-gram gains in the NVIDIA beam search paper hold with a general language model rather than one matched to each test set.
