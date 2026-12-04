Research notes, read on 30 November 2026. The notes describe what each paper, dataset card, license and vendor page says. They are not legal advice.

# Dictation next to other voices and in noisy places

I read every source named here on 30 November 2026 with direct page reads, the arXiv abstract and full-text pages, and the Hugging Face, Zenodo and GitHub metadata endpoints. Web search was used only to find sources. I did not download any dataset. I downloaded two PDF files to read them, which were the Voice Arena white paper and one conference paper. Nothing I read contained instructions aimed at me.

Every fact carries a mark. "checked" means I opened the source and read the fact there. "unchecked" means the fact comes from a search summary, from my memory, or from the earlier notes in this folder. Numbers from our own boards are named as our measurements. The earlier notes [data-licenses.md](data-licenses.md) and [leaders.md](leaders.md) are not repeated here.

## What changes our plan

1. **A public test with recorded background speech exists for English and Russian.** Google's Simple Voice Questions set (SVQ) holds 171,434 clips that about 700 people recorded on their own phones and tablets in four conditions. In one condition a podcast, talk radio or video plays on a second device at normal volume while the person speaks. English has 28,004 clips, of which 7,027 have background speech. Russian has 11,912 clips, of which 2,984 have background speech. The license is CC BY 4.0 and the set has no Hebrew (https://huggingface.co/datasets/google/svq, checked). FluidVoice's page gives 28,004 as the size of its background-speech test, and 28,004 is the count of all English clips in all four conditions (checked by adding the five English counts in https://huggingface.co/datasets/google/svq/blob/main/2.0.0/task_stats.txt). We should make the 7,027 English and 2,984 Russian background-speech clips our public board for the noise trial, next to our own synthetic mix. We should score all 28,004 English clips as well, so that our number can be compared with FluidVoice's 10.9% whichever clips it scored.

2. **A transducer that was trained with a second voice at one fixed level fails at lower levels, and most of its errors are inserted words.** Meta and Johns Hopkins trained a 77M transducer with a second voice mixed into half of the training clips at 10 dB under the speaker. With the two voices fully overlapped the model scored 10.1% at 10 dB, 18.4% at 5 dB and 50.3% at 1 dB. When the second voice came after the speaker had finished, the model scored 38.7% at 5 dB and 65.7% at 1 dB, and inserted words were 77.5% of the errors at 1 dB (https://arxiv.org/abs/2210.11588, checked). We should mix the second voice at levels from 0 to 20 dB under the speaker, with most clips between 0 and 10 dB. We should start and end the second voice at random times, so that it also runs before the first word and after the last word. We should report inserted words apart from the total.

3. **Clips with no target speech and an empty label are a standard and cheap addition, and I found no published test of the same method on clips that hold only other people's speech.** NVIDIA added 36,581 hours of non-speech audio with empty labels to the 1.7M hours of Canary-1b-v2 (https://arxiv.org/abs/2509.14128, checked). CrisperWhisper and a 2025 Whisper study put noise-only clips with empty labels into 1% of the training samples (https://arxiv.org/abs/2408.16589 and https://arxiv.org/abs/2511.14219, checked). Calm-Whisper cut invented text on non-speech audio by more than 80%, with less than 0.1 points of change on LibriSpeech (https://arxiv.org/abs/2505.12969, checked). Our model already writes 0 words on our 11 noise clips, and we have no test clip that holds only distant voices. We should add about 1% of clips that hold only distant reverberant speech or crowd sound, with an empty label. We should add a board of such clips that counts the words written per minute. We should watch quiet and whispered speech in the same run, because Google found that suppressing other voices too hard shows up as deleted words of the user (https://arxiv.org/abs/2009.04323, checked).

4. **A general noise suppression model in front of a strong recognizer made word errors worse in every published test that I found.** MetricGAN+ made Whisper, Parakeet, Gemini Flash 2.0 and Parrotlet-a worse in all 40 tested combinations (https://arxiv.org/abs/2512.17562, checked). Demucs raised Whisper's average from 9.58% to 10.21% and a NeMo model's average from 12.22% to 13.54% (https://arxiv.org/abs/2410.16712, checked). SAM-Audio raised Whisper's errors in every combination (https://arxiv.org/abs/2603.04710, checked). The one gain came from an enhancer that NVIDIA trained on distant reverberant speech, which took Parakeet RNNT 1.1B from 20.14% to 13.01% on a simulated distant microphone (https://arxiv.org/abs/2505.04237, checked). I found no word error measurement for DeepFilterNet in front of a strong recognizer. We should not add a denoiser, and the noise work belongs in the model.

5. **On Apple devices an app can turn on Apple's voice processing, and only the user can choose Voice Isolation.** An app turns voice processing on with `setVoiceProcessingEnabled(_:)` or the AUVoiceIO unit, and Apple says that choosing these APIs "grants users full control over the mic mode settings for your app" (https://developer.apple.com/videos/play/wwdc2023/10235/, checked). The property `preferredMicrophoneMode` is read-only, and Apple documents it as "The microphone mode that the user selects in Control Center" (https://developer.apple.com/documentation/avfoundation/avcapturedevice/preferredmicrophonemode, checked). The built-in microphone of this MacBook Pro gives apps one channel, so an app cannot run its own beamformer (checked on this Mac with `system_profiler`). Apple publishes no measurement of how much Voice Isolation lowers other voices, and I could not verify whether plain capture already receives a beamformed signal. We should run one small test before any decision. The test records the same takes in a café through plain capture and through voice processing with Voice Isolation on, and scores both with our model. Plain capture stays the default until the test is done, because voice processing lowers the volume of other audio on the Mac and is a form of the suppression that finding 4 warns about.

6. **Whispered speech is often lost before the recognizer, in the step that decides where speech is.** A study of November 2026 streamed the same dictations to eleven systems. Zoom's model and both AssemblyAI models left out 26% to 28% of whispered words, and seven other systems left out at most 3%. A Silero voice detector that drops audio, placed in front of Whisper, raised whispered errors from 10.1% to 51.4% (https://arxiv.org/abs/2611.16919, checked, and the authors give the company heylemon.ai as their affiliation). We should play the whispered recordings of the EARS set through our full app path and count the deleted words. EARS has 100 hours from 107 speakers in several styles under CC BY-NC 4.0, so it is for testing only (https://github.com/facebookresearch/ears_dataset, checked). We should make sure that no step of ours drops audio because it is quiet.

7. **More recorded noise and more recorded multi-speaker speech is cleared for training than our plan lists.** RealMAN adds 144.5 hours of noise recorded in 31 indoor, outdoor and transport scenes under CC BY 4.0. EigenScape adds about 10.7 hours from streets, a shopping centre and a train station under CC BY 4.0. FSD50K has Crowd, Chatter and Conversation classes, and 43,379 of its 51,197 clips are CC0 or CC BY. The 60 hours of speech in MUSAN are public domain and are the usual source of babble, which is made by adding 3 to 7 voices. AMI, ICSI and NOTSOFAR-1 under CC BY 4.0, and DiPCo under CDLA-Permissive-1.0, hold recorded conversations with overlap. Section 1 has the sources and marks. We should add these sets to the noise pool, and we should use distant-microphone speech from the meeting sets as the interfering voices. WHAM!, QUT-NOISE, CochlScene, the TAU scenes, CHiME-6, EasyCom and the Sonniss bundles stay out of training.

8. **No public benchmark scores dictation apps in babble or café noise, and the tools to build one are open.** Voice Arena's Dictation Bench of November 2026 scored ten Mac apps on 761 clips recorded in a quiet room. Voice Arena keeps the audio private and publishes its playback harness under MIT (https://voicearena.com/dictation-bench and its white paper, checked). Superwhisper's public benchmark has no noisy set (https://superwhisper.com/benchmarks, checked). The noisy set of the Open ASR Leaderboard is 1.92 hours of speech with noise mixed in, under non-commercial terms (checked). Wispr Flow's 9.1% for difficult audio was measured on its own private 3-hour set (https://wisprflow.ai/dictation-blogs/speech-to-text-how-it-works for the figure and https://wisprflow.ai/canto for the set, checked). We should publish a small board of our own with the SVQ clips and a few hundred takes that we record in cafés and streets. We should play the same clips into the rival apps with Voice Arena's harness. The board should report word errors, inserted words, words written on clips with no target speech, and the share of takes with more than half of the words wrong.

## 1. Data for crowds

### Sets with a license that allows training

| Set | Content | Hours or size | License as stated | Where | Mark |
|---|---|---|---|---|---|
| RealMAN, noise part | background noise recorded with a 32-channel array in 31 scenes, which are indoor, outdoor, semi-outdoor and transport | 144.5 hours, of which 106.3 are in the training archive | "Creative Commons Attribution 4.0 International (CC-BY-4.0)" | `AISHELL/RealMAN` on Hugging Face, https://github.com/Audio-WestlakeU/RealMAN | checked |
| EigenScape | 64 recordings of 10 minutes at a beach, busy street, park, pedestrian zone, quiet street, shopping centre, train station and woodland, in 4th-order Ambisonics | about 10.7 hours by my sum, 126.2 GB | "cc-by-4.0" in the Zenodo license field | https://zenodo.org/records/2628463 | checked |
| SONYC-UST | street sound from a sensor network in New York | 13.3 GB, hours not read | "cc-by-4.0" in the Zenodo license field | https://zenodo.org/records/3966543 | checked for the license, hours unchecked |
| FSD50K, the CC0 and CC BY clips | Freesound clips in 200 classes, which include Crowd, Chatter, Conversation, Cheering, Applause and Speech | 108.3 hours in 51,197 clips. 19,873 clips are CC0 and 23,506 are CC BY. 6,041 CC BY-NC clips and 1,777 Sampling+ clips must be left out | each clip has its own license | https://zenodo.org/records/4060432 | checked. The class names come from a copy of `vocabulary.csv` in `Fhrozen/FSD50k`. Hours per class and per license were not counted |
| MUSAN, speech part | 20 hours 21 minutes of LibriVox readings in 12 languages, and 40 hours 1 minute of US government hearings | about 60 hours | corpus "CC BY 4.0". The paper says the readings are public domain, the hearings "are believed to be in the US Public Domain", and "we only include content that allows for commercial use" | https://www.openslr.org/17/, https://arxiv.org/abs/1510.08484 | checked |
| MUSAN, noise part | 929 files of technical and ambient noise | about 6 hours | same | same | checked |
| DNS Challenge noise, the Freesound part only | the README lists three noise sources. AudioSet is given as CC BY 4.0, Freesound as "Only files with CC0 licenses were selected", and DEMAND as CC BY-SA 3.0 | 58 GB for all three sources together | "The datasets are provided under the original terms that Microsoft received such datasets" | https://github.com/microsoft/DNS-Challenge | checked. Whether the file names let us keep only the Freesound files is unchecked |
| AMI | meetings with headset and distant microphones | 100 hours | "Creative Commons Attribution 4.0" | https://groups.inf.ed.ac.uk/ami/corpus/license.shtml | checked for the license, hours from the earlier note |
| ICSI Meeting Corpus | meetings, with separate close microphones and a mixed file | about 70 hours | "Creative Commons Attribution 4.0" | https://groups.inf.ed.ac.uk/ami/icsi/ | checked |
| NOTSOFAR-1 | 315 meetings of about 6 minutes in 30 rooms with 4 to 8 people, and a simulated set of about 1,000 hours built with 15,000 measured room responses | see the content column | "Creative Commons Attribution 4.0 International License (CC BY 4.0)" | https://github.com/microsoft/NOTSOFAR1-Challenge, https://arxiv.org/abs/2401.08887 | checked |
| DiPCo | 10 dinner sessions of 15 to 45 minutes with four speakers, recorded with close microphones and five distant 7-microphone devices | 13.4 GB | "cdla-permissive-1.0" | https://zenodo.org/records/8122551, https://arxiv.org/abs/1909.13447 | checked |
| LibriCSS | LibriSpeech sentences played from loudspeakers in an office and recorded at a distance, with set overlap ratios | about 10 hours | the repository is MIT, and the source speech is LibriSpeech | https://github.com/chenzhuo1011/libri_css | checked for the license, hours unchecked |
| LibriMix without noise | simulated mixes of two or three LibriSpeech voices | made by script | the scripts are MIT. The noisy versions add WHAM! noise and are not usable | https://github.com/JorisCos/LibriMix | checked |

Sets that are not cleared or not clear:

- LibriheavyMix has 20,000 hours of simulated distant overlapped speech (https://arxiv.org/abs/2409.00819, checked). Its Hugging Face repositories `zrjin/LibriheavyMix-small` and `zrjin/LibriheavyMix-medium` have no license tag and no card, so the license is unclear (checked).
- VoxConverse is offered "for research purposes" under CC BY 4.0, and its page says "The copyright remains with the original owners of the video", so it is unclear for us (https://github.com/joonson/voxconverse, checked).
- The Sonniss game audio bundles have a license of 27 August 2026 with a section named "NO AI TRAINING OR USAGE" (https://sonniss.com/gdc-bundle-license/, checked).
- The CHiME-9 set `MCoRecChallenge/MCoRec` needs a manual access request and has no license tag (checked from the metadata only).

### The questions about single sets

- **MUSAN speech and babble.** The speech part is usable. MUSAN has no babble part. The Kaldi recipe makes babble by adding 3 to 7 MUSAN speech files at 13 to 20 dB under the speaker (https://github.com/kaldi-asr/kaldi/blob/master/egs/voxceleb/v2/run.sh, checked). The speech is read books and formal hearings, so it does not sound like a café.
- **DNS Challenge noise.** Only the Freesound part is CC0. The AudioSet part is YouTube audio, and the DEMAND part is share-alike (checked in the README).
- **WHAM!.** The license is CC BY-NC 4.0, so it is test only. The Open ASR Leaderboard's own note says "WHAM! (CC BY-NC-4.0)" (checked there, and the WHAM! page itself was read on 25 November for the earlier note).
- **DEMAND.** The Zenodo license field says "cc-by-4.0" and the DNS README and the leaderboard note say CC BY-SA 3.0 (both checked). The conflict from the earlier note stands, so DEMAND is test only.
- **FSD50K crowd classes.** The classes exist and most clips are CC0 or CC BY. The counts per class and license need the metadata files, which I did not download.
- **Freesound CC0 crowd recordings.** Freesound's own guidance says that CC0 sounds "can have no copyright-related usage restrictions for training and distributing both predictive and generative AI models". For CC BY sounds Freesound recommends training only if the model's publisher gives attribution through "a public URL containing the list of sounds" (https://blog.freesound.org/?p=2082, checked). The number of CC0 crowd recordings was not counted, because the search API needs an account.

### Sets for testing only

| Set | Content | Size | License as stated | Mark |
|---|---|---|---|---|
| Google SVQ | short spoken questions recorded on the speakers' own phones and tablets in 26 locales of 17 languages. The conditions are clean, background speech, media noise and traffic noise | 171,434 clips, 25.1 GB. English 28,004 clips and Russian 11,912 clips | "cc-by-4.0". The card calls it "an undivided evaluation set" and says that people who train on it must make their own splits | checked, https://huggingface.co/datasets/google/svq |
| URGENT 2024 | speech with added noise and room echo for the enhancement challenge. The blind test has 500 simulated and 500 recorded samples | about 1.5, 2 and 2.5 hours in the three splits. The leaderboard uses 1.92 hours | "cc-by-nc-sa-4.0". The leaderboard note says the noise comes from WHAM!, DEMAND and TUT Urban Acoustic Scenes 2018, "making that variant research/non-commercial use only" | checked, https://huggingface.co/datasets/urgent-challenge/urgent2024_official |
| CHiME-6 | conversations recorded with distant microphone arrays, which are dinner parties at home by my memory of the paper | 97 GB training, 11 GB development, 12 GB evaluation | "Attribution-ShareAlike 4.0 (CC BY-SA 4.0 International)" | checked, https://www.openslr.org/150/ |
| EasyCom | conversations at a table while ten loudspeakers play restaurant noise at about 71 dB | 5 hours 18 minutes of clean data | "CC-BY-NC-4.0" | checked, https://github.com/facebookresearch/EasyComDataset |
| EARS | 107 speakers reading in seven styles, which include whisper and loud | 100 hours | "CC-NC 4.0 International" | checked, https://github.com/facebookresearch/ears_dataset |
| QUT-NOISE | long noise recordings in a café, car, home and street | not read | "The QUT-NOISE data itself is licensed CC-BY-SA" | checked for the license, content from memory, https://research.qut.edu.au/saivt/databases/qut-noise-databases-and-protocols/ |
| CochlScene | acoustic scenes recorded by crowd workers | 53.9 GB | "cc-by-sa-3.0" | checked, https://zenodo.org/records/7080122 |
| TAU Urban Acoustic Scenes 2020 Mobile | 10-second clips from an airport, a shopping mall, metro stations, streets, a tram, a bus, a metro and a park | 64 hours | "other-nc" | checked, https://zenodo.org/records/3819968 |
| AMI, distant microphone | usable for training and for testing | 9 hours in the test split by the leaderboard's card | CC BY 4.0 | checked. Artificial Analysis removed AMI-SDM from its benchmark because "Transcript errors were too extensive to correct" (https://artificialanalysis.ai/articles/aa-wer-v2, checked) |
| DiPCo and NOTSOFAR-1 | usable for training and for testing | see the first table | see the first table | checked |

The Open ASR Leaderboard has one noisy set, which is URGENT24, and it scores the same 1.92 hours of speech with and without the added noise (checked in the leaderboard's own text at https://huggingface.co/spaces/hf-audio/open_asr_leaderboard). The added noise comes from WHAM!, DEMAND and the TUT scene recordings, with room echo. Some of that noise was recorded in cafés and bars, and the set has no separate condition for a competing voice.

### Russian and Hebrew

- **Russian.** SVQ is the only open Russian set with recorded background speech that I found. It has 2,984 clips with background speech, 2,980 clean, 2,980 with media noise and 2,968 with traffic noise (checked). The far-field part of Golos and SOVA RuDevices are in the earlier note. RUSAVIC is Russian speech recorded in cars, and I did not find its license (unchecked).
- **Hebrew.** I found no open Hebrew set made for noise or distance. SVQ has no Hebrew (checked). The closest set is ivrit.ai's `eval-whatsapp` with 70.8 minutes of voice notes, which is in the earlier note. For Hebrew we have to mix noise into clean test clips ourselves.

## 2. Training techniques with measured gains

Few papers from 2023 to 2026 measure a gain against competing talkers on a strong pretrained transducer. The clearest numbers come from one Meta paper of 2022, from vendors, and from Whisper studies. The table gives what each source measured and what the training cost.

### Mixing recipes

| Recipe | Levels and talkers | Measured result | Cost | Source and mark |
|---|---|---|---|---|
| Kaldi speaker recognition recipe | noise at 0, 5, 10 or 15 dB under the speech. Music at 5 to 15 dB. Babble from 3 to 7 MUSAN voices at 13 to 20 dB. A copy with room echo | none for recognition | none stated | https://github.com/kaldi-asr/kaldi/blob/master/egs/voxceleb/v2/run.sh, checked |
| WavLM mixing | a second voice at an energy ratio from minus 5 to plus 5 dB, or noise from minus 5 to 20 dB. The mixed stretch is always under 50% of the clip, "avoiding the problem of the indistinguishable main speaker" | none for our case | pretraining on 94,000 hours | https://arxiv.org/abs/2110.13900, checked |
| Second voice at one level, Meta and Johns Hopkins | a second LibriSpeech voice in 50% of clips at a fixed 10 dB, with a random start | the 77M model scores 7.3% to 10.1% from 50 dB down to 10 dB, 18.4% at 5 dB and 50.3% at 1 dB with full overlap. A voice that follows the speaker gives 14.9% at 10 dB, 38.7% at 5 dB and 65.7% at 1 dB | 960 hours, 32 GPUs, 120 epochs | https://arxiv.org/abs/2210.11588, checked |
| Noise only, NVIDIA Parakeet v3 card | MUSAN music and noise added at test time | average word errors are 6.34% clean, 7.12% at 10 dB, 8.23% at 5 dB, 11.66% at 0 dB and 19.88% at minus 5 dB | not stated | https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3, checked |
| Distant simulation for an enhancer, NVIDIA | 10,000 simulated rooms with echo times of 0.1 to 0.5 seconds, and noise from minus 5 to 20 dB | see section 3 | 200 hours of simulated audio | https://arxiv.org/abs/2505.04237, checked |
| Noisy fine-tune of Whisper small | DEMAND noise from minus 8 to plus 4 dB, and noise-only clips with empty labels in 1% of samples | see the next table | 4 H100 for the distillation stage | https://arxiv.org/abs/2511.14219, checked |

The Parakeet v3 card and our own board agree on the size of the problem. Non-speech noise at 5 dB costs Parakeet v3 about 2 points on NVIDIA's sets, and a second voice at 5 dB takes our model from 4.8% to 19.7% (our measurement in [TRAINING.md](../TRAINING.md)). So the second voice is the case to train for, and plain noise is the smaller case.

I found no paper that measures the recognition gain from making the interfering voices distant and reverberant while the target stays close and dry. The nearest result is from Google. A network with one microphone separated near sounds from far sounds, and it improved the signal by 4.4 dB for the near sounds with one near speaker and four far speakers (https://arxiv.org/abs/2207.00562, checked). The result shows that distance can be heard from one channel, and it does not measure word errors.

### Methods

| Method | Measured gain | Cost in data and compute | Source and mark |
|---|---|---|---|
| Clean teacher and noisy student, FluidVoice Mini | on SVQ English, Parakeet v3 scores 20.4%, Parakeet Ultra 14.3% and Mini 10.9%. With traffic noise the larger Parakeet and Whisper models were better than Mini | "The whole recipe trains on a single RTX 5090". Data, hours, mixing levels and the number of talkers are not published | https://fluidvoice.com/labs/fluid-speech-mini, checked. The numbers are the vendor's own |
| The same method on a full-size model, Fluid Speech Pro | with a second voice 5 dB under the speaker, Pro scores 12.49% and Ultra 19.74% in English, and 15.57% against 19.13% in Russian | not published | our measurement in [TRAINING.md](../TRAINING.md) |
| Clean teacher and noisy student on Whisper small | English average over minus 10 to plus 10 dB and clean falls from 12.46% to 8.56% against a plain noisy fine-tune. At minus 5 dB it falls from 16.02% to 9.41%, and clean moves from 3.44% to 3.18%. The noise is DEMAND, which has no competing talker | 4 H100, hours not extracted | https://arxiv.org/abs/2511.14219, checked. The paper's table prints the same baseline row for Arabic and English, so one of the two rows is a copy error |
| Training for the primary speaker, CrisperWhisper | the authors fine-tuned Whisper large-v2 with the WavLM mixing, with noise from FSDnoisy18k and AudioSet and with random speech, "to prioritize the primary speaker's voice". The paper gives no number for competing speech | one fine-tune of Whisper large-v2 | https://arxiv.org/abs/2408.16589, checked |
| Empty labels on audio without speech | Canary-1b-v2 used 36,581 hours of non-speech audio with empty labels and gives no before and after. Its card reports 134.7 characters per minute on 48 hours of MUSAN. Calm-Whisper reports more than 80% fewer invented words on non-speech audio | 2% of the hours for Canary, 1% of samples in the two Whisper studies. Calm-Whisper trains 3 of 20 decoder heads | https://arxiv.org/abs/2509.14128, https://huggingface.co/nvidia/canary-1b-v2, https://arxiv.org/abs/2505.12969, checked |
| Empty labels on clips that hold only other people's speech | not found in any paper. The Meta paper shows the failure that the method would address, which is a voice after the speaker written as inserted words | not known | https://arxiv.org/abs/2210.11588, checked |
| A voice cue from the start of the take, Meta | 19.6% fewer errors on average than the model trained with mixing alone. A voice that follows the speaker at 5 dB falls from 38.7% to 13.3%. Full overlap at 5 dB stays at 17.4% against 18.4%, because the cue itself is then mixed | a small extra network, same training data | https://arxiv.org/abs/2210.11588, checked |
| Target-speaker filter before the recognizer, Google VoiceFilter-Lite | with an enrolled voice, errors under speech interference fall from 56.5% to 28.8%. Clean speech moves from 15.2% to 15.3%. A 2.2 MB version gives 31.4%, by my reading of the table. A version with full suppression made non-speech noise worse, from 21.1% to 27.0% | an enrollment recording per user, and a small model | https://arxiv.org/abs/2009.04323, checked |
| Target-speaker recognition, NVIDIA CONF-TSASR | 4.2% on two-voice LibriSpeech mixes and 7.6% on three-voice mixes for the enrolled speaker | 16 V100 and 480,000 updates | https://arxiv.org/abs/2308.05218, checked |
| Target-speaker Whisper with prompt tuning | Whisper large-v2 scores 13.07% on two-voice Libri2Mix and 26.51% when noise is added, with a low-rank adapter of 2.87M parameters | 100 hours of mixes, 11 epochs | https://arxiv.org/abs/2312.08079, checked |
| Target-speaker Whisper with speaker queries | 14.6% on the Libri2Mix test set and 4.4% on WSJ0-2Mix | not extracted | https://arxiv.org/abs/2412.05589, checked from the abstract |
| Target speaker inside a transducer, NTT | accuracy "comparable" to a separate extraction front end, at no extra cost at run time | not extracted | https://arxiv.org/abs/2209.04175 and https://arxiv.org/abs/2305.15971, checked from the abstracts |
| A frozen Whisper with a 3-second enrollment | better than earlier methods on LibriMix, with no numbers in the abstract | Whisper stays frozen | https://arxiv.org/abs/2407.09817, checked from the abstract |

### NVIDIA's multitalker Parakeet

The multitalker model is not a drop-in for us, and the facts from its card are the following (https://huggingface.co/nvidia/multitalker-parakeet-streaming-0.6b-v1, checked):

- The model is built on Nemotron Speech Streaming English 0.6B and not on Parakeet v3. Its license is the NVIDIA Open Model License and not CC BY 4.0.
- A separate diarization model, Streaming Sortformer, reports which speaker is active. The recognizer receives "speaker kernels" that are made from the speaker activity, at the layer before its encoder, so it needs no enrollment recording.
- One copy of the recognizer runs for each speaker, so two voices cost twice the compute.
- The error rate over all speakers is 21.26% on AMI close microphones, 37.44% on AMI distant microphones, 15.81% on CH109 and 23.81% on Mixer 6. With one speaker the average is 7.44% against 7.16% for the base model.
- The training data includes Fisher from the LDC, AMI, NOTSOFAR, ICSI and LibriSpeech mixes.
- In the paper a 238M model reaches 2.2%, 2.8% and 5.0% on LibriSpeechMix with one, two and three voices, after training on mixes in the ratio 1 to 3 to 6 (https://arxiv.org/abs/2506.22646, checked).

The card states that streaming recognizers have an "inherent tendency" to follow one speaker, and the method builds on that tendency. For dictation we want the first and loudest speaker without a second model. The data recipe is therefore the part of NVIDIA's work that we can reuse, and the speaker kernels are not needed for our first trial.

### What the evidence supports for our trial

- The student should hear a second voice at 0 to 20 dB under the speaker, with most clips at 0 to 10 dB. The fixed 10 dB of the Meta baseline left 5 dB and 1 dB unsolved.
- The second voice should cover less than half of the target speech in most clips, as in WavLM, so that the primary speaker is defined. It should also run before and after the target speech in some clips, because the trailing voice produced the inserted words.
- About 1% of samples should have no target speech and an empty label. The published figure is 1% to 2%.
- Enrollment gives the largest published gains under full overlap. It needs a recording step for each user, and the best published Whisper result with noise is still 26.5%. Enrollment is therefore a later step and not part of the first trial.

## 3. Front ends

### Enhancement before a strong recognizer

| Front end | Recognizer | Word errors without and with the front end | Source and mark |
|---|---|---|---|
| MetricGAN+ | Whisper, Parakeet, Gemini Flash 2.0, Parrotlet-a | worse in all 40 combinations on 500 medical recordings, by 1.1 to 46.6 points | https://arxiv.org/abs/2512.17562, checked from the abstract. A search summary gives Parakeet 10.05% to 13.29% at 10 dB, which is unchecked |
| Demucs | Whisper and a NeMo model | Whisper 9.58% to 10.21%. NeMo 12.22% to 13.54% | https://arxiv.org/abs/2410.16712, checked |
| MetricGAN+ and spectral gating | Whisper | 9.58% to 13.26% and to 14.20% | same paper, checked |
| SAM-Audio | five Whisper sizes | worse in every combination. Whisper base in English goes from 10.53% to 21.66% | https://arxiv.org/abs/2603.04710, checked from the abstract |
| RNNoise and Asteroid | Whisper base to large-v2 on voice mail | the authors conclude that noise reduction "can have a positive impact, especially for small language models", and they explain that the larger Whisper models were trained on noisy data. The numbers are only in a figure | https://www.scitepress.org/Papers/2024/124571/124571.pdf, checked |
| DeepFilterNet | any strong recognizer | no measurement found | not found |
| An enhancer trained on matched distant data, NVIDIA | Parakeet RNNT 1.1B, Parakeet CTC 1.1B and a 120M transducer | 20.14% to 13.01%, 20.54% to 15.15% and 25.91% to 15.44% on a simulated distant microphone at minus 5 to 20 dB. Deleted words fall from 15.88% to 4.71% for Parakeet RNNT, and substituted words rise from 3.96% to 7.73% | https://arxiv.org/abs/2505.04237, checked |
| Target-speaker filter with enrollment, Google | an on-device recognizer | 56.5% to 28.8% under speech interference, with clean speech unchanged | https://arxiv.org/abs/2009.04323, checked |

Researchers at NTT give the reason for the losses. They split the error of an enhancer into leftover noise and artifacts, and they found the artifacts to be "the main cause of performance degradation". Adding a scaled copy of the unprocessed signal back to the output improved recognition (https://arxiv.org/abs/2201.06685, checked from the abstract). The same group wrote that "single-channel noise reduction for non-speech noise (non-overlapping speech) often does not improve ASR", and that separation also hurts under some conditions with overlapping speech (https://arxiv.org/abs/2106.00949, checked from the abstract). The review of the CHiME-7 and CHiME-8 challenges reports that every team still used a multi-microphone separation method, because "current neural SSE techniques are still unable to reliably deal with complex scenarios" (https://arxiv.org/abs/2507.18161, checked from the abstract).

The NVIDIA result is the exception, and its conditions differ from ours. The speech was at a distance with room echo, the unprocessed model lost 16% of the words as deletions, and the enhancer had been trained on the same kind of simulated data. A person who dictates into a laptop or phone is close to the microphone, so the case for an enhancer is weaker for us than in the NVIDIA test.

### Apple's voice processing and Voice Isolation

- **A third-party app can use Apple's voice processing.** The call is `setVoiceProcessingEnabled(_:)` on the input node of AVAudioEngine, available from macOS 10.15 and iOS 13, or the AUVoiceIO audio unit (https://developer.apple.com/documentation/avfaudio/avaudioionode/setvoiceprocessingenabled(_:), checked). Apple says the processing includes "echo cancellation, noise suppression, automatic gain control" and is tuned for each product model (https://developer.apple.com/videos/play/wwdc2023/10235/, checked).
- **The app cannot choose the microphone mode.** The modes are Standard, Voice Isolation and Wide Spectrum, from macOS 12 and iOS 15. The declaration is `class var preferredMicrophoneMode: AVCaptureDevice.MicrophoneMode { get }`, and the active mode can differ "if the app's active audio route doesn't support the mode" (checked in Apple's documentation). The app can open the system panel with `showSystemUserInterface(_:)` and ask the user to choose (https://developer.apple.com/documentation/avfoundation/avcapturedevice/showsystemuserinterface(_:), checked).
- **The user's choice is kept for each app.** Apple's support page says "Your selection affects only the app you're using" and "Mic Modes persist for that app until you choose a different Mic Mode" (https://support.apple.com/en-us/101993, checked).
- **On iPhone, recording apps got Voice Isolation in iOS 26.** The support page says "To use Voice Isolation in an audio or video recording app such as Voice Memos, or in certain third-party apps, you need iOS 26 or later". An Automatic mode exists from iOS 18 (same page, checked).
- **Apple describes the effect in words only.** The documentation says Voice Isolation is "A mode that processes microphone audio to isolate the voice and attenuate other signals", and the support page says it "Prioritizes your voice and blocks ambient noises" (checked). I found no measurement of its effect on background voices, by Apple or by anyone else.
- **Voice processing changes other audio.** Apple lowers the volume of other audio while voice processing is on, and since 2023 an app can set the amount to a minimum (WWDC session above, checked).
- **The MacBook's three microphones.** Apple's specification page for the 14-inch MacBook Pro of 2024 lists a "Studio-quality three-mic array with high signal-to-noise ratio and directional beamforming" (https://support.apple.com/en-us/121553, checked). On this Mac, which is that model with macOS 27.0.1, the built-in microphone has one input channel at 48 kHz (checked with `system_profiler SPAudioDataType`). An app therefore cannot read the three microphones apart. I could not verify whether the one channel that plain capture receives is already beamformed, or whether beamforming is applied only inside voice processing.

## 4. Evaluation

### Measures beyond plain word error rate

| Measure | Definition | Who uses it | Mark |
|---|---|---|---|
| Inserted, deleted and substituted words, reported apart | the three parts of the word error rate | the Meta paper found that inserted words were 77.5% of the errors when a voice followed the speaker. NVIDIA's enhancement paper prints all three columns. CrisperWhisper reports an insertion error rate | checked, https://arxiv.org/abs/2210.11588, https://arxiv.org/abs/2505.04237, https://arxiv.org/abs/2408.16589 |
| Runs of errors per hour | a fabrication is a run of 5 or more inserted or substituted words. An omission is a run of 5 or more deleted words. The rate is the number of runs per hour of audio | AssemblyAI, on 146 hours of English | checked, https://arxiv.org/abs/2404.09841 |
| Text written on audio with no speech | words, characters or non-empty outputs on clips that hold no speech | AssemblyAI used 200 clips each from AudioSet and a second noise set, with the speech classes removed. NVIDIA reports characters per minute on 48 hours of MUSAN. Voice Arena counts words on five clips of silence, room tone and fan noise, and all ten apps wrote 0 words | checked, https://arxiv.org/abs/2404.09841, https://huggingface.co/nvidia/canary-1b-v2, Voice Arena white paper |
| Hallucination error rate | a rate of invented text that the authors introduce. I did not read its exact definition | a study of more than 20 models, which found that a low word error rate can hide invented text | checked from the abstract, https://arxiv.org/abs/2502.12414 |
| Hallucination profiles | separate scores for lexical, phonetic, morphological and semantic errors | the SHALLOW benchmark | checked from the abstract, https://arxiv.org/abs/2510.16567 |
| Human labels of invented text | spans marked by people in earnings calls transcribed by seven models. The best detection method reaches an F1 score of 53.1% | the HALAS dataset | checked from the abstract, https://arxiv.org/abs/2606.23048 |
| Missing stretch | 5 or more words missing in a row, noted by its place in the take | a study of streaming dictation with eleven systems | checked, https://arxiv.org/abs/2611.16919 |
| Share of drafts that need no edit, and share of characters to change | a language model that acts as a judge makes the smallest edits that a draft needs. The first measure is named ZER and is decided by a majority of five such judges. The second is named AMEND | Voice Arena's Dictation Bench, with intervals from resampling whole speakers | checked, Voice Arena white paper |
| Takes that fail badly | the count of clips with more than 50% of the words wrong | Voice Arena used the count to find takes where an app answered the request and did not transcribe it. The white paper also warns that a few large failures can dominate a pooled score | checked, Voice Arena white paper |
| Error rates for several speakers | cpWER and tcpWER score every speaker, ORC-WER ignores who spoke, and TS-WER scores the enrolled speaker | NVIDIA's multitalker card, the CHiME-7 and CHiME-8 challenges, and the target-speaker papers | checked that each source uses the measure. The definitions are from memory |

I found no paper or challenge that reports a percentile of the word error rate over single utterances, such as the 95th percentile. The count of takes above 50% in the Voice Arena white paper is the closest published measure.

One caution about scoring comes from a 2026 study by de Oliveira, Peer and Gerkmann. The authors write that word error scores "depend heavily on the choice of ASR system and text normalization pipeline" (https://arxiv.org/abs/2605.12107, checked from the abstract). Our board should therefore fix one text normalizer and publish it.

### Public benchmarks that we could run or compare against

| Benchmark | What it scores | Data | License | Noise or other voices | Mark |
|---|---|---|---|---|---|
| Google SVQ, part of the Massive Sound Embedding Benchmark | speech models on short questions | 171,434 clips from about 700 speakers | CC BY 4.0 | background speech, media noise and traffic noise, all recorded and not mixed in afterwards | checked, https://huggingface.co/datasets/google/svq |
| FluidVoice's SVQ table | eight open models on SVQ English | SVQ | vendor page | background speech. Mini 10.9%, Whisper large-v3 11.8%, Ultra 14.3%, Parakeet v3 20.4% | checked, the numbers are the vendor's own |
| Open ASR Leaderboard, URGENT24 | speech models | 1.92 hours | research and non-commercial only | noise and room echo that were mixed in, with no separate condition for a competing voice | checked |
| Voice Arena Dictation Bench, November 2026 | ten Mac dictation apps, which are Apple Dictation, ChatGPT, Claude, Gemini, Granola, Meta AI, Perplexity, Superwhisper, Willow Voice and Wispr Flow | 761 clips by 87 US English speakers, 4.09 hours, recorded in a quiet room and played through a virtual audio device | "The benchmark audio and its references stay private". The harness is MIT at https://github.com/VoiceArenaAI/Dictation-harness, and the scoring tool is at https://github.com/VoiceArenaAI/AMEND | none, apart from five clips with no speech | checked, https://voicearena.com/dictation-bench and its white paper |
| Superwhisper benchmarks | 16 models on 8 sets, which include AMI meetings, Common Voice, Earnings 22, LibriSpeech other and Loquacious | public sets | vendor page. It says each run writes clip-level output to a benchmark repository, which I did not find | none, apart from AMI | checked, https://superwhisper.com/benchmarks |
| Artificial Analysis AA-WER v2 | speech models | a private set of 469 samples with half of the weight, and cleaned VoxPopuli and Earnings22 | the two cleaned sets are public | none. AMI-SDM was removed | checked, https://artificialanalysis.ai/articles/aa-wer-v2 |
| Streaming dictation study | eleven systems | 106 English dictations by one speaker in a quiet room, with a fan on, and whispered. 107 EARS speakers for the whisper test | the paper is CC BY 4.0 and says "The code, the recordings, both references and every transcript are released". I did not read the license of the recordings | a fan and whispering, no other voices | checked, https://arxiv.org/abs/2611.16919 |
| Speech Robust Bench | speech models under 114 kinds of distortion | not read | not read | whether a competing voice is among the 114 is unchecked | checked from the abstract, https://arxiv.org/abs/2403.07937 |
| Wispr Flow's Canto evaluation | six models | 10 hours of Wispr dictations from more than 2,300 speakers, and a 3-hour challenge set | private | the challenge set has a noisy part with "traffic, wind, competing background speech" | checked, https://wisprflow.ai/canto |

SVQ is the only public set in the table that has recorded speech from another source in the background, and its background speech comes from a loudspeaker playing media. None of the benchmarks has a live crowd or a café.

## 5. Competitors' claims

| App | Where recognition runs | What the vendor says about noise, quiet speech and other voices | Independent measurement | Mark |
|---|---|---|---|---|
| Wispr Flow | in the cloud. The privacy page says the audio is "Sent to our servers over TLS 1.2+" | the blog says "Even with background noise, whispering and one- or two-word replies, real-time dictation can now hold errors to 9.1%", measured on Wispr's private challenge set. The Canto page says its next model "targets the conditions where dictation still breaks most often: noisy rooms, conversations with multiple speakers, and languages beyond English". The whispering page says the mode is "optimized for podium mics" and advises speaking about 1 cm from the microphone | Voice Arena ranks it first of ten, with 79.4% of drafts needing no edit, on quiet clips. Its raw word error rate there is 2.0% | checked, https://wisprflow.ai/dictation-blogs/speech-to-text-how-it-works, https://wisprflow.ai/canto-1-results, https://wisprflow.ai/workflow/whispering-in-an-open-office, https://wisprflow.ai/privacy |
| Superwhisper | on the Mac or in the cloud. The site says "Works offline" and "Intel Macs work best with Cloud models" | no claim about noise on the home page | Voice Arena ranks it eighth with 59.8%, and counts it among the nine tools that transcribed in the cloud at their default settings. Its raw word error rate there is 2.9% | checked, https://superwhisper.com/ |
| Aqua Voice | in the cloud, through its Avalon models | no figure for noise. The home page quotes one user, "Impressed with @aquavoice accuracy in a noisy airport." Its own benchmark scores product names and technical terms, and not noise | none found | checked, https://aquavoice.com/ |
| Willow Voice | in the cloud, with an "Offline mode" | "Whisper mode. Handles background noise, whispering, and fast speakers without slowing you down." A blog post claims "98%+ accuracy" for quiet speech tools and gives no measurement | Voice Arena ranks it second or third with 75.7% | checked, https://willowvoice.com/ |
| Typeless | in the cloud. The site says "Your audio is processed securely in real time and never stored in the cloud", and the history stays on the device | no claim about noise on the home page | none found. One comparison site gives café scores for Wispr Flow and Typeless, and I did not open it | checked for the vendor page, the comparison site is unchecked, https://www.typeless.com/ |
| MacWhisper | on the Mac, with optional cloud models. The site says "Easily switch between different models hosted remotely or locally on your Mac" | no claim about noise found | none found | checked, https://www.macwhisper.com/ |
| VoiceInk | on the Mac. The README says "100% offline processing" and lists whisper.cpp, Parakeet and transcribe.cpp | "99% accuracy", with no claim about noise | none found | checked, https://github.com/Beingpax/VoiceInk |
| Handy | on the computer. The README says it "works completely offline" | no claim about noise. The README says "Silence is filtered using VAD (Voice Activity Detection) with Silero" | none found | checked, https://github.com/cjpais/Handy |
| Apple Dictation | on the device for general text. Apple says the input is "processed on your device and not sent to Siri servers" | no claim about noise found | Voice Arena ranks it last of ten with 34.6%, and it was the only tool in the round that ran on the device | checked, https://support.apple.com/guide/mac-help/use-dictation-mh40584/mac |
| FluidVoice | on the device | "trained to handle nearby voices", with the SVQ numbers in section 4 | our own measurement of Fluid Speech Pro is in section 2 | checked, https://fluidvoice.com/labs/fluid-speech-mini |

The local apps are Superwhisper with its offline models, MacWhisper, VoiceInk, Handy, Apple Dictation and FluidVoice. Willow has an offline mode. Wispr Flow, Aqua Voice and Typeless run in the cloud.

Whispered speech has one independent measurement, and it covers speech services and not the apps in the table. In the streaming dictation study, Zoom Scribe and OpenAI's GPT-Live-Transcribe had nearly the same errors on quiet English, 7.4% and 7.3%, and they had 34.7% and 8.8% on whispered English. Zoom and both AssemblyAI models left out 26% to 28% of the whispered words (https://arxiv.org/abs/2611.16919, checked from the abstract). No vendor in the table publishes a number for whispered speech alone.

No vendor publishes a test with a competing voice except FluidVoice and Wispr Flow. FluidVoice uses a public set, and Wispr Flow uses a private set and gives one combined figure for noise, whispering and short replies.

## What I could not verify

- The effect of Apple's Voice Isolation on background voices. Apple gives no number, and I found no outside measurement.
- Whether a third-party app that captures without voice processing receives a beamformed signal from the MacBook's three microphones.
- A word error measurement for DeepFilterNet in front of a strong recognizer. The RNNoise study gives its numbers only in a figure.
- A paper that trains a recognizer with empty labels on clips that hold only other people's speech, and a paper that measures the gain from distant interfering voices against a close target.
- The data, hours, mixing levels and number of talkers in FluidVoice's noise training. The page does not give them.
- Which SVQ clips FluidVoice scored. The page names the background-speech condition and gives the count of all English clips.
- The hours of crowd, chatter and conversation sound in FSD50K under CC0 and CC BY, and the number of CC0 crowd recordings on Freesound.
- Whether the Freesound files in the DNS Challenge noise can be told apart from the AudioSet and DEMAND files.
- The licenses of LibriheavyMix, RUSAVIC, the CHiME-9 MCoRec set, and the recordings released with the streaming dictation study.
- The hours of QUT-NOISE, SONYC-UST and LibriCSS.
- Whether the Parakeet v3 training included the non-speech clips that Canary-1b-v2 used. The paper says v3 was trained "exclusively on the ASR subset".
- The two example numbers for the MetricGAN+ study and the café scores on the comparison site, which come from search summaries.
- The definitions of cpWER, tcpWER, ORC-WER and TS-WER, which I wrote from memory.
- Aqua Voice, Typeless, MacWhisper and VoiceInk were checked on their main pages only. A claim about noise may exist on a page that I did not open.
- Superwhisper's benchmark repository, which the page mentions and which I did not find.

Raw pages that I fetched are in `/private/tmp/claude-501/-Users-mikwiseman-Documents-Code-openramble/22dace77-19da-4e5b-a7d6-e691fe6e282c/scratchpad/web`. The folder is cleared on restart.
