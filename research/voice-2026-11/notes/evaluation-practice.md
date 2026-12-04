Research notes, read on 1 December 2026. The notes describe what each paper, repository and leaderboard page says, and what we measured on this Mac.

# Evaluation practice for speech recognition, compared with EVAL.md

I opened every linked source on 1 December 2026 with a direct page read. Web search was used only to find sources. Where a fact comes from an abstract only or from a search summary, the sentence says so. Numbers named as our measurements were computed on this Mac from transcripts we already had, with a script that reads files and writes nothing. Nothing I read contained instructions aimed at me.

I could not open these sources:

- Gillick and Cox, 1989, the paper that defines the matched pairs test. It is behind the IEEE paywall.
- The Voice Arena white paper. I opened the Dictation Bench page only, and the earlier note [next-build.md](next-build.md) covers the white paper.
- The definition of the mixed error rate in the paper of the ASRU 2019 challenge. Its abstract page does not define the measure, so the definition below comes from a search summary.

## The five findings that change decisions

1. Our margins are too narrow wherever one person speaks in many clips. On Google's recorded questions the margin is 2.5 to 6.6 times wider when we draw speakers in place of clips. Section 1 has the numbers.
2. The English bar of 5.65% is the mean of nine columns, and two of them are private. On the seven public columns the model that sets the bar scores 4.96%. Three of our four English gate sets do not match what the leaderboard scores today. Section 2 has the details.
3. Two of the four Russian test sets have their own training parts inside our Russian trial. A study of one of these sets measured a gain of about 3 points on its original labels and no gain on careful new labels. Section 6 has the details.
4. The leaderboard now publishes two scores of how much a model copies a test set's spelling and its wrong references. Training on the training parts of the leaderboard's sources will raise these scores, and anyone can see them.
5. The model we ship has been on the leaderboard since 26 November at 6.56%. [TRAINING.md](../TRAINING.md) still says that it is not listed.

## 1. Statistical tests for word errors

The standard method is the one of Bisani and Ney. You draw the test items again with replacement many times and score every draw, and the spread of the scores is the margin. To compare two models you score both on the same draws and look at the spread of the difference, which is much smaller because the two models fail on the same items ([Bisani and Ney, 2004](https://www-i6.informatik.rwth-aachen.de/PostScript/InterneArbeiten/Bisani_BootstrapEstimatesForConfidenceIntervalsInASRPerformanceEvaluation_ICASSP_2004.pdf)). Our `intervals.py` does exactly these two things, with clips as the items.

The same paper says that the item to draw should be the speaker and not the sentence. On their test of 20 speakers and 310 sentences the margin of the score was 1.27 points when they drew sentences and 2.86 points when they drew speakers. They write that the margins by sentence "are too optimistic and should not be trusted". For the gap between two similar systems the two margins were close, 0.40 against 0.47 points. Liu and Peng at Meta repeated the test on recorded conversations and drew whole blocks, where a block was one conversation or one speaker in one meeting. The margin of the gap between two systems was 1.5 times wider on conversations and 2 times wider on AMI than the margin by utterance ([Liu and Peng, 2020](https://arxiv.org/abs/1912.09508)). A public guide to margins in machine learning gives the same rule. It says that margins which ignore the speaker are narrower than they should be, and it advises a few thousand draws ([the ConfidenceIntervals repository](https://github.com/luferrer/ConfidenceIntervals)).

NIST's scoring tools offer four older tests for two systems on the same data, which are the matched pairs test on sentence segments, the sign test, the Wilcoxon signed rank test and McNemar's test ([sc_stats options](https://github.com/usnistgov/SCTK/blob/master/doc/st_opt.htm)). The documentation lists the tests and does not define a segment. The same tool draws its range reports per speaker. I found no recent paper that prefers these tests to the method of Bisani and Ney, and the paper on benchmark fitting in section 6 uses 2,000 draws and draws by sentence in one figure.

We measured the difference on this Mac. The table gives the 95% margin of the shipped model's word errors when clips are drawn and when groups are drawn.

| Set | Clips | Groups | Score | Margin by clip | Margin by group | Wider by |
|---|---:|---|---:|---|---|---:|
| Google's questions, English, background speech, the sample | 1,500 | 30 speakers | 16.66% | 15.06 to 18.26 | 12.04 to 21.68 | 3.0 times |
| The same, every clip | 7,027 | 30 speakers | 16.55% | 15.85 to 17.28 | 12.08 to 21.41 | 6.6 times |
| Google's questions, Russian, background speech, the sample | 1,500 | 12 speakers | 17.72% | 16.41 to 19.02 | 14.97 to 21.51 | 2.5 times |
| Google's questions, English, quiet, the sample | 1,500 | 30 speakers | 7.92% | 7.24 to 8.64 | 6.63 to 9.35 | 1.9 times |
| Google's questions, Russian, quiet, the sample | 1,500 | 12 speakers | 13.86% | 12.84 to 14.87 | 11.45 to 16.39 | 2.4 times |
| FLEURS English test | 647 | 350 sentences | 4.86% | 4.42 to 5.29 | 4.29 to 5.44 | 1.3 times |
| FLEURS Russian test | 775 | 344 sentences | 4.84% | 4.38 to 5.32 | 4.21 to 5.47 | 1.3 times |

The gap between two models widens in the same way. FluidVoice Pro is 6.01 points under our model on the English sample. The margin of that gap is 4.66 to 7.40 by clip and 2.08 to 10.70 by speaker. In Russian the gap is 2.44 points, with a margin of 1.52 to 3.37 by clip and 0.55 to 5.17 by speaker.

What follows for each of our sets:

- **Google's recorded questions.** Draw speakers. The set has 30 English speakers and 12 Russian ones in each condition, so more clips do not narrow the margin. The full English set has almost five times the clips of the sample and the same margin by speaker.
- **Twelve speakers are too few for any method.** A search summary of Cameron, Gelbach and Miller says that tests with 5 to 30 groups reject too often. I did not open the paper. The Russian part can show a large gap and nothing finer.
- **FLEURS and the crowd test built on it.** FLEURS has no speaker field. Its card lists a gender field and says that every sentence was read by one to three people ([FLEURS card](https://huggingface.co/datasets/google/fleurs)). Draw sentences, which widens the margin by a third. The effect of speakers is unknown and adds to it.
- **The Russian sets.** The mirrors we fetch hold only the audio and the text ([one of the four](https://huggingface.co/datasets/bond005/sova_rudevices)), so we cannot draw speakers. Russian LibriSpeech is read books, where a few readers usually speak the whole test. Its margin by clip is a lower limit and we should say so next to it.
- **The leaderboard's sets.** Draw meetings for AMI and calls for Earnings22. The leaderboard's Earnings22 column is 6 calls cut into 341 pieces.

The sample sizes that follow from these numbers:

- A limit of 0.1 points on clean speech needs about 6,000 clips. In [EVAL.md](../EVAL.md) the gap between two files of the same model has a margin of about 0.15 points on 647 clips, and the margin shrinks with the square root of the count.
- A share of 13% bad takes has a margin of 6.6 points on 100 clips, 2.8 points on 547 clips and 1.9 points on 1,222 clips.
- A test that finds no failure in 35 clips shows only that the failure rate is under 8%. Under 1% needs 300 clips with no failure.
- A rule with many checks fails by chance more often than one check does. If a trial has ten guards and the true loss on each sits at its limit, at least one guard fails by chance in about one run of five.

## 2. How the Open ASR Leaderboard and ESB score

The leaderboard's default average is the plain mean of nine columns. They are AMI, Earnings22, GigaSpeech, SPGISpeech, the noisy URGENT24 set, Voice Arena's Indian English set, VoxPopuli, and two columns of private sets, one scripted and one conversational ([the Space's own config](https://hf-audio-open-asr-leaderboard.hf.space/config), version 1.17.0 of 26 November 2026). LibriSpeech left the average on 2 November 2026 and TED-LIUM on 20 May. The private sets are 14 sets of about 38 hours from four suppliers, and the maintainers run them after a model is submitted. The maintainers keep them private so that nobody can tune a model on them and so that they cannot leak into training data ([the post about private data](https://huggingface.co/blog/open-asr-leaderboard-private-data)). Speed is seconds of audio divided by seconds of computing, summed over all sets, on one H200 card ([repository](https://github.com/huggingface/open_asr_leaderboard)). The leaderboard publishes no margins.

| Model | Mean of nine | Mean of the seven public | Mean of the two private |
|---|---:|---:|---:|
| TheStage's Whisper, the model that sets our bar | 5.65% | 4.96% | 8.05% |
| FluidVoice Pro | 6.06% | 5.43% | 8.23% |
| Parakeet Ultra, the model we ship | 6.56% | 6.05% | 8.32% |

To pass that model on the nine columns, our nine numbers must sum to under 50.8, and Ultra's sum to 59.0. If the two private columns did not move, the seven public columns would need a mean under 4.88%. If the private columns gained the 7.5% that FluidVoice Pro gained on them over Parakeet v3, the public mean would need to be under 5.06%.

English text is normalized with the repository's own copy of Whisper's English rules, which write numbers as digits, unify spellings and remove fillers. The scorer then counts "white paper" and "whitepaper" as the same ([normalizer code](https://github.com/huggingface/open_asr_leaderboard/tree/main/normalizer)). Our scorecard's rule does none of this, so the two disagree on every number and spelling. Three of the public columns are cleaned sets. The AMI and GigaSpeech columns drop clips under one second. The VoxPopuli column is 628 clips with references corrected by people, because the original references follow the written record of the parliament and not the audio. TheStage's Whisper scores 6.67% against the original references and 1.66% against the corrected ones. ESB, the benchmark the leaderboard grew from, uses AMI's headset microphones and not the far microphone, allows tuning on the validation parts only, and asks for the same processing on every set ([ESB](https://arxiv.org/abs/2210.13352)).

For other languages the leaderboard keeps accents and vowel marks, writes digits as words with a library, and joins split compounds. It does not fold ё into е, and our scorecard does. The digits rule is a known trap in languages with cases. A study on Polish found that the choice of number rule moves word errors by more than 2 points, which is more than the gaps between systems on common boards ([Kacprzak and Fraś, 2026](https://arxiv.org/abs/2609.21084), abstract). A Russian study found that no normalization covers all valid spellings, and that labels with several accepted spellings per place gave lower and more honest scores than any normalization ([Sedukhin and Kostin, 2026](https://arxiv.org/abs/2601.20992)). For Hebrew, ivrit.ai removes vowel marks and deletes the quote marks inside acronyms before Whisper's basic rules run, because those rules turn punctuation into spaces and would split an acronym into two words ([ivrit.ai's script](https://github.com/ivrit-ai/asr-training/blob/master/evaluate_model.py)). A paper on Indian scripts shows the general danger, which is that Whisper's rules remove marks that are part of the word and so make scores look better ([Manohar and others, 2024](https://arxiv.org/abs/2409.02449), abstract).

## 3. Measures beyond word errors

**Text on silence and noise.** The clearest published test plays sounds without speech and counts the clips that return any letters or digits. Barański and others used 301,317 files from four public sound sets plus generated noise and silence, and Whisper large-v3 wrote text on 40.3% of them ([Barański and others, 2025](https://arxiv.org/abs/2501.11378)). Atwany and others define a hallucination error rate, which is the share of clips that a language model judges to hold invented text. Their judge agreed with people at 0.6, where people agreed with each other at 0.71 ([Atwany and others, 2025](https://arxiv.org/abs/2502.12414)). For long recordings Distil-Whisper reports the rate of inserted words and the count of repeated runs of five words ([Distil-Whisper's paper](https://arxiv.org/abs/2311.00430)). Our guard had 35 clips of digital silence, room tone and pink noise on the afternoon of 1 December. The published tests use recorded sounds such as music, traffic and machines, which are harder, and far more clips.

**Names and rare words.** The leaderboard added an entity score on 26 November. It has 300 workplace recordings with 1,482 marked names, numbers and identifiers. The score is the share of them that the transcript holds, judged by a fixed open model, and two runs of the judge differ by 0.1 to 0.4 points ([protocol](https://github.com/huggingface/open_asr_leaderboard/blob/main/voice_code_bench.md)). The maintainers run it for submitted models. Ultra scores 84.41, Pro 83.87 and Qwen3-ASR 1.7B 86.64. ContextASR-Bench defines two measures on marked entities, which are word errors inside the entity and the share of entities missed outright ([Wang and others, 2025](https://arxiv.org/abs/2507.05727)).

**Punctuation and capitals.** ESB scores with punctuation and capitals kept. LibriSpeech-PC defines a punctuation error rate. It is the count of wrong, missing and extra marks divided by that count plus the correct marks, over periods, commas and question marks, after the words are aligned ([Meister and others, 2023](https://arxiv.org/abs/2310.02943)). Our scorecard already has a measure of this kind, and only the Russian trial has a rule on it.

**Numbers in written form.** I found no agreed measure. The leaderboard normalizes numbers away, and the Polish study above shows how much the choice moves the score. The honest report gives the score under both rules.

**Drafts that need no edit.** The Dictation Bench calls the measure the zero edit rate and judges it by a consensus of five language models on 759 clips. Its page gives no margin and no check of the judges against people ([Dictation Bench](https://voicearena.com/dictation-bench)). A share of 54% on 151 clips has a margin of 8 points either way, so a single score on the public clips can show only a large change. Two builds judged on the same 151 drafts can be compared much more finely by counting the drafts that only one of the two got right, which is McNemar's test.

**Meaning.** Semantic distance compares the meaning of the reference and the transcript with a text model ([Kim and others, 2021](https://arxiv.org/abs/2104.02138), abstract). A 2026 study asked 119 people to choose the better of two wrong transcripts of the same sentence. On the pairs where all people agreed, word errors picked the same one in 75.5% of cases and character errors in 86.3%. The authors advise reporting character errors by default, with a checked measure of meaning second ([Sharma and others, 2026](https://arxiv.org/abs/2609.21663)).

**People choosing side by side.** The same study gives a usable protocol. A person sees the reference and two transcripts, without the audio, and must choose one. Whisper's paper compared the model with five professional transcription services on 25 recordings ([Radford and others, 2022](https://arxiv.org/abs/2212.04356)).

## 4. Benchmarks for noise, far microphones and overlapping speech

Speech Robust Bench is the widest public test of this kind. It applies 114 changes to clean test sets. Noise from four public noise sets, music and a second talker from MUSAN are each mixed at four levels, and the paper gives the levels as 30, 20, 10 and 0 dB in its table and as 10 to 40 dB in its text. It adds echo, simulated and measured rooms, and the recorded near and far microphones of CHiME-6 and AMI. Its main number is the degradation, which is word errors on the changed audio minus word errors on the same clean audio ([Shah and others, 2024](https://arxiv.org/abs/2403.07937)). NVIDIA reports its models on LibriSpeech test-clean with MUSAN music and noise from 100 dB down to 5 dB under the speech. Parakeet v3 goes from 1.92% to 2.15% at 10 dB, 2.62% at 5 dB, 4.82% at 0 dB and 12.21% at 5 dB under ([NVIDIA's paper on Canary v2 and Parakeet v3](https://arxiv.org/abs/2509.14128)). Whisper's paper added white noise and pub noise to the same clean set at falling levels.

The meeting benchmarks measure a different task from ours. CHiME-7 scores far microphones at dinner parties of four people and in interviews, and it ranks by the word errors of every speaker after the system has said who spoke ([Cornell and others, 2023](https://arxiv.org/abs/2306.13734)). NOTSOFAR-1 has 315 meetings of about six minutes in 30 rooms with 4 to 8 people, and it ranks by a word error rate that also checks the time of each word ([Vinnikov and others, 2024](https://arxiv.org/abs/2401.08887)). LibriCSS replays LibriSpeech through loudspeakers 33 to 409 cm from a ring of seven microphones, in six conditions from no overlap to 40% overlap ([Chen and others, 2020](https://arxiv.org/abs/2001.11482)). The toolkit MeetEval holds the scoring for all of them ([von Neumann and others, 2023](https://arxiv.org/abs/2307.11394)). A meeting system must write every person's words. Our app must write one person's words and leave the others out, so the meeting numbers cannot be set next to ours.

The published numbers that our crowd test can be compared with are few. They are FluidVoice's two numbers on Google's recorded questions, the leaderboard's URGENT24 column, the second talker condition of Speech Robust Bench, and the study of a second voice in [crowd-noise.md](crowd-noise.md). To be comparable, each of our conditions should state the source of the other voices, their count, their level in dB under the speaker, the room, and whether they overlap the speaker or come before and after. Each should also report the degradation from the same clips in quiet.

## 5. Two languages in one take, and long recordings

Code switching means two languages inside one sentence. The usual measure for Chinese and English is the mixed error rate, which counts Chinese characters and English words in one edit distance. I have that definition from a search summary only. A newer measure counts errors only on the words of the inserted language and divides by their count, because the many correct words around them hide the failure in an overall rate ([Ugan and others, 2025](https://arxiv.org/abs/2501.09512v2)). CS-FLEURS is a public test with 113 language pairs. Its recorded part has people reading mixed sentences in 14 pairs with English, and the rest is synthetic speech. The paper lists Russian among the languages paired with English, and I could not confirm in which part. Hebrew appears in a synthetic part made by joining generated speech ([Yan and others, 2025](https://arxiv.org/abs/2509.14161)). Our mixed test joins two whole utterances in different languages, which is a different case from an English term inside a Russian sentence. A word such as "push" may also be written correctly in either alphabet, and a plain word error count marks one of the two as wrong.

For long recordings the leaderboard has a separate track of earnings calls and interviews. Its Earnings22 column in the main average shows the scoring method. The model transcribes each piece, the pieces are joined, and the joined text is scored against the reference of the whole call, so a word lost or doubled at a cut counts as an error ([repository](https://github.com/huggingface/open_asr_leaderboard)). NVIDIA's paper shows how much the cutting method alone moves the score. On a 10 hour set the same model scored 10.12% with one method of cutting and 16.62% with another. The Russian study in section 2 released 3.5 hours of long Russian recordings with careful labels. They are taken from YODAS, which is also our training source, so we would have to remove those videos from training before using them.

## 6. Hygiene when training on labels written by a teacher model

**Test sets whose training part we train on.** Our Russian trial trains on the training parts of Russian LibriSpeech and SOVA RuDevices, and their test parts are two of our four Russian test sets. The Russian study in section 2 trained Whisper on the training part of SOVA RuDevices. It scored the checkpoints on 500 test clips twice, once against the original labels and once against careful new labels that accept every valid spelling. After 800 steps the model had gained about 3 points on the original labels and nothing on the new ones. The authors conclude that the model learned the labelling habits of the set. The paper on our base model's family says that its human labelled training data includes FLEURS, AMI, Common Voice and the Russian Golos set ([NVIDIA's paper](https://arxiv.org/abs/2509.14128)). So Golos and FLEURS are familiar ground for the model we ship, and Russian LibriSpeech and SOVA will become familiar ground for the model we train. A gain measured only on such sets may not hold elsewhere.

**Fitting to a benchmark.** Hume AI and the leaderboard's maintainers measured how often a model writes a test set's wrong reference in place of what the audio says, and how often it switches spelling to match each test set. The models that fit the benchmarks most wrote the wrong reference in 18% to 30% of the cases ([post](https://huggingface.co/blog/asr-benchmark-optimization), [Lebryk and others, 2026](https://arxiv.org/abs/2608.19936)). The leaderboard now shows both scores for every model, and the scorers need only the text a model wrote ([benchmark fitting](https://github.com/huggingface/open_asr_leaderboard/tree/main/benchmark_fitting)). The authors advise against test sets that are a random part of the training source. They advise sets split by time or by speaker, and private sets. They also found that about 40% of the speakers in VoxPopuli's test part are in its training part.

**The same audio in training and test.** Whisper's authors removed training items whose transcript matched an evaluation set. YODAS is audio from YouTube under Creative Commons licences ([Li and others, 2024](https://arxiv.org/abs/2406.00899), abstract). The leaderboard's GigaSpeech column holds YouTube and podcast audio, and 0.81 of the 1.92 hours of its URGENT24 column are YouTube audio under the same licences. Nobody has checked whether our YODAS training audio holds any of those videos. The Granary paper, which made our YODAS labels, describes no such check ([Granary](https://arxiv.org/abs/2505.13404)).

**Label quality.** Distil-Whisper kept a clip only when the teacher's label was within 10% word errors of the human label, and this rule removed 45% of the data. The Granary paper lists its filters and reports no check of the labels against people. So for our largest training source nobody has measured how wrong the labels are. Our listening pages give two counts. The published practice is a number, which is the word errors of the teacher's label, after our filter, on a sample that has human labels.

**Choosing a checkpoint.** Distil-Whisper scored every checkpoint on 13 validation sets and kept the one with the best plain mean. It reports sets from its training sources and sets from other sources apart. ESB allows tuning on validation parts only. Our final step chooses the blend with the starting model on 50 clips per language, which is far too few to tell five blends apart.

**How many runs.** A study of variance in benchmarks found that the choice of test items is the largest source of chance, and that the starting weights and the order of the data each add less than half as much. It advises varying as many of these sources as one can afford ([Bouthillier and others, 2021](https://arxiv.org/abs/2103.03098)). Two runs of one trial give one difference, which is a single draw of the noise between runs. Three runs give a first estimate of its size.

## 7. Reporting by slices

The leaderboard's private tab reports scripted and conversational speech apart, American and other accents apart, and the share of men and women in each set. Speech Robust Bench found clear gaps between English and Spanish speakers and between men and women. Meta's Fair-Speech set has 26,500 commands from 593 people who stated their age, gender, ethnicity, region and first language ([Veliche and others, 2024](https://arxiv.org/abs/2408.12734), abstract).

| Set | What it lets us slice by |
|---|---|
| Google's recorded questions | Speaker, age, gender, five English accents, four recording conditions, clip length ([card](https://huggingface.co/datasets/google/svq)). Our input file already keeps the speaker, the accent and the condition. |
| FLEURS, and the crowd test built on it | Gender and clip length. No speaker. |
| The four Russian sets as we fetch them | Clip length only. |
| The leaderboard's sets | The source, which stands for meetings, calls, podcasts, noise and Indian English. The private columns add accents. |
| The Dictation Bench | Domain, length and difficulty. |
| The recordings in real places | Place. |

I did not read the fields of ivrit.ai's two test sets, because the data service returned nothing for them. No set of ours carries the recording device or a measured noise level.

## 8. What the strongest recent papers and model cards do that we do not

- **They score sets from sources the model never trained on, and say which are which.** Whisper's paper is built on such sets, and Distil-Whisper reports the two kinds apart.
- **They doubt the references.** The Qwen3-ASR report says that models "have reached the limit of annotation errors on several test sets" and builds its own sets for hard audio ([Qwen3-ASR report](https://arxiv.org/abs/2601.21337)). The leaderboard replaced VoxPopuli with a corrected version. The Russian study proposes listening to every place where many strong models agree with each other and disagree with the reference. The references behind our clean score of 4.86% on FLEURS have never been checked.
- **They report a curve over noise levels on one fixed clean set,** as NVIDIA and Whisper do, so that anyone can repeat the numbers.
- **They report character errors next to word errors** for languages with rich word forms.
- **They test the cutting of long recordings as its own question.**
- **They compare with cloud services on the same clips.** Voxtral's paper compares with closed cloud services on long recordings cut into pieces of 10 minutes ([Voxtral's paper](https://arxiv.org/abs/2507.13264)).

Several of the strongest papers are weaker than our plan in one respect. Voxtral's paper judges invented text by informal checks only, and the Qwen3-ASR report and NVIDIA's paper report no test of silence at all.

## What EVAL.md should change

Ranked by how much each change would alter our decisions.

| # | Change | What it alters | Cost |
|---:|---|---|---|
| 1 | Draw speakers, sentences or sessions in `intervals.py`, never single clips. Print the count of groups next to every margin. Treat a set with under 20 speakers as able to show large gaps only. | Every rule on Google's recorded questions. Their margins are 2.5 to 6.6 times wider than we report, and more clips do not help. FLEURS margins grow by a third. | Free on a Mac |
| 2 | State the English target as the leaderboard counts it, which is nine columns with two private. Add our own target on the seven public columns, a mean under 4.9%. Score English with the leaderboard's own normalizer and scorer. Judge the gain of the English trial on the validation parts of the leaderboard's sources, which are AMI on the headset microphone, GigaSpeech, SPGISpeech and Earnings22. Keep the far microphone and VoxPopuli's original references as guards. | The English trial and the final claim. Today's gates can pass a model that does not move the leaderboard, and 5.65% on public sets is not the bar. | Free on a Mac to build. Server minutes in stage 1 to measure the starting model. |
| 3 | Add a Russian test that neither the base model nor our training has seen, and report the Russian claim apart for sets whose training part we train on. Candidates are the Russian quiet questions drawn by speaker and the 500 relabelled SOVA clips. | The Russian result of 25% fewer errors. Part of a gain on Russian LibriSpeech and SOVA can be the labelling habits of those sets. | Free on a Mac |
| 4 | Check for shared audio and text before labelling. Compare YODAS video names with GigaSpeech and URGENT24, and search the training labels for the test references. Run the leaderboard's two fitting scorers on our model's text before and after training. | Whether the English result is believed. The leaderboard shows fitting scores for every model. | Free on a Mac for names and text. The fitting scorers need our outputs on the leaderboard's sets, which stages 1 and 4 already produce. |
| 5 | Measure label quality as a number. Run each teacher and our filter on a sample that has human labels and report the word errors of the kept labels, per language and per source. | Whether part 3 is paid for. Nobody upstream has measured these labels. | Free on a Mac for 300 clips per language, since the teachers already run here |
| 6 | Add at least 500 recorded sounds without speech to the silence guard, from files that the training does not use. Report the share of clips with any text. | The guard for text on silence. A few dozen generated clips cannot show a rate under 6%, and recorded sounds are the harder case. | Free on a Mac |
| 7 | Compare two builds on the dictation board by the drafts that only one of them got right. State that one score on 151 clips has a margin of 8 points. | Every decision about the next build that rests on a gap under 8 points. | Free on a Mac, plus the judge calls we already make |
| 8 | Run the cheapest trial three times in place of twice. Choose the final blend on the gate sets and not on 50 clips per language. | The size of the noise between runs, which every "shown" rests on, and the choice of the file we ship. | About 4 USD of server time |
| 9 | Fix one normalizer for each claim and name it in the table of measures. Use the leaderboard's for English and ivrit.ai's for Hebrew. For Russian state the rule for ё and for digits, and report character errors next to word errors. | Whether other people can repeat our numbers, and Hebrew and Russian scores by a point or more. | Free on a Mac |
| 10 | Print slices in every report. Use accent, gender and condition on Google's questions and clip length on every set, and add a guard that no slice gets worse by more than its margin. | Catches a model that gains on average and loses for one accent or for short takes. | Free on a Mac |
| 11 | Split gate and test by speaker where the set allows it, and say plainly where it does not. | Rule 4 of EVAL.md. On Google's questions and the Russian sets the same people speak in the gate and in the test. | Free on a Mac |
| 12 | Add a measure for names and exact text. Count e-mail addresses, links and names from a list by exact match on our own clips, and read the leaderboard's entity score when the maintainers run it. | The dictation goal. Wrong names are 40 of our 75 failed drafts in NEXT.md. | Free on a Mac |
| 13 | Describe each crowd condition in the published form and report the loss against the same clips in quiet. Repeat NVIDIA's noise table on LibriSpeech test-clean once, to check our mixing code against a published number. | Whether the crowd result can be compared with any published number. | Free on a Mac |
| 14 | Score long recordings by joining the planner's pieces and scoring against the whole reference. Add the rate of inserted words and the count of repeated runs of five words. | The goal of the same short wait for a take of any length. | Free on a Mac |
| 15 | Add a test of English terms inside Russian sentences that accepts a term in either alphabet, and count errors on the inserted words alone. | The scoreboard goal for mixed languages. Today's test joins whole utterances. | Free on a Mac, with about 100 recorded sentences |

## Claims in EVAL.md that the sources or our measurements contradict

- **"The Open ASR Leaderboard's public test sets", to beat "5.65% on average".** The 5.65% is the mean of nine columns, and two of them are private. On the seven public columns the same model scores 4.96%.
- **The English gate sets.** LibriSpeech is no longer in the leaderboard's average. The leaderboard's AMI is the headset microphone and our gate is the far microphone. The leaderboard's VoxPopuli column uses corrected references, and the validation part has the original ones. No gate covers Earnings22, GigaSpeech, SPGISpeech, the noisy URGENT24 set or the Indian English set, which are five of the seven public columns.
- **"It draws the clips again 2,000 times and gives the range that holds 95% of the scores."** The range is too narrow when clips share a speaker or a sentence. The FLEURS margin of 4.40% to 5.34% becomes 4.29% to 5.44% by sentence, and the margins on Google's questions grow 2.5 to 6.6 times by speaker.
- **"The gate sets are sized so that this margin is at most half of the gain."** For Google's questions no number of clips can make the margin that small, because the margin is set by 30 and 12 speakers.
- **Rule 4, "The clips that decide are not the clips that we report."** The clips differ, and the speakers are the same on Google's questions and probably on the Russian sets.
- **"Nothing trains on either."** No test clip is trained on. The training parts of two Russian test sets are in the Russian trial, and the base model's family was trained on FLEURS, AMI, Common Voice and Golos.
- **TRAINING.md says that Ultra is not on the leaderboard.** It was added on 26 November at 6.56%.
