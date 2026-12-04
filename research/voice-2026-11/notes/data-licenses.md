Research notes, read on 25 November 2026. The notes describe what each license says. They are not legal advice.

# Licenses of speech data, noise data and teacher models for our training plan

I read every license at its source on 25 November 2026. I used direct page reads, the Hugging Face and GitHub metadata endpoints, and the Zenodo record endpoint. I did not download any dataset or any model weights. Hours and sizes come from the dataset cards unless I mark them as my estimate. A few numbers are marked "from memory" because I did not read them again today. Nothing I read contained instructions aimed at me. The Exa tool failed with a bad key, so I used web search and direct reads.

## How to read the "safe for us" column

Our plan is to train Parakeet Ultra further, publish the model under CC BY 4.0, and ship it in an app that commercial users also use. The column uses three values:

- **yes** means the license lets us train, publish under CC BY 4.0 and ship commercially, and attribution is the only duty.
- **no** means the license forbids commercial use or derivatives, limits use to research, or has a share-alike condition. A share-alike condition is marked "no (share-alike)" because Creative Commons' own conservative reading would force the same license on the model. The law on that point is not settled, and section 5 explains it.
- **unclear** means I could not read the license text, two sources state different licenses, or the publisher may not hold the rights it grants.

## Short answers to the four questions the plan depends on

### 1. Golos

The Golos license is a custom license written by Sber, and it is not a Creative Commons license. The English file is titled "Public license with attribution and conditions reserved". The Russian file is titled "Публичная лицензия с указанием авторства и с сохранением условий". A footnote in the file says "This license is not a Creative Commons license. The text of this license is a reworking of a Creative Commons Corporation (Attribution-ShareAlike 4.0) license". The file is the same in both repositories, https://github.com/salute-developers/golos/blob/master/license/en_us.pdf and https://github.com/sberdevices/golos/blob/master/license/en_us.pdf, and OpenSLR 114 links to the same file (https://www.openslr.org/114/).

The terms that decide our question are the following:

- **Commercial use is allowed.** Neither the English nor the Russian text has a non-commercial condition. Section 2(a)(1) grants "a worldwide, royalty-free, non-sublicensable, non-exclusive, irrevocable license" to reproduce the material and to create and provide "Adapted Material".
- **Attribution is required.** Section 3(a) asks us to keep the creator's name, the copyright notice, the license notice, the warranty disclaimer and a link, and to say whether we changed the material.
- **Share-alike applies to "Adapted Material".** Section 3(b)(1) says "The Adapted Material License that you apply must be a license with the same License Elements, this version or a later version, or a BY-SA-compatible license." Section 1(f) says the elements are "with attribution and with conditions reserved".
- **The definition of Adapted Material is the Creative Commons one.** Section 1(a) defines it as material "derived from or based on Licensed Material and that contains a translation, modified version, arrangement, transformed version or other reworking of Licensed Material in a way that requires permission from Licensor under Copyright and other Related Rights".
- **Copyright exceptions come first.** Section 2(a)(2) says the license does not apply where an exception or limitation already allows the use.

A model trained on Golos can be used commercially, because the license has no non-commercial condition. I cannot confirm that the model can be published under CC BY 4.0. CC BY 4.0 has no share-alike element, so it satisfies Section 3(b)(1) only if a trained model is not "Adapted Material", and the license does not say whether a model is. Creative Commons gives the conservative reading for the license that Golos copies. Its guide says that if models are based on ShareAlike content and are shared publicly, "following the ShareAlike condition would require AI developers to use the same CC license as the original works" (https://creativecommons.org/using-cc-licensed-works-for-ai-training-2/).

Other publishers have taken the opposite position. NVIDIA published Russian models under CC BY 4.0 that were trained on Golos (1,200 hours) and Dusha (https://huggingface.co/nvidia/stt_ru_fastconformer_hybrid_large_pc and https://huggingface.co/nvidia/stt_ru_conformer_transducer_large). NVIDIA also publishes its own labels for 1,111 hours of Golos in Granary-v2 under OpenMDW-1.1, and its card lists the Golos source license as "Custom (Salute Developers)" (https://huggingface.co/datasets/nvidia/Granary-v2).

My recommendation is to keep Golos out of the training pool until Sber answers in writing or a lawyer accepts the risk. We can still use Golos as a test set, because testing shares no adapted material. Dusha has the same license files, so the same answer applies to Dusha (https://github.com/salute-developers/golos/tree/master/dusha). Using GigaAM-v3 as a teacher is a separate question with a clear answer, and question 3 covers it.

### 2. ivrit.ai

The ivrit.ai license is CC BY 4.0 plus one extra paragraph, and ivrit.ai says the result "is not a 'Creative Commons' license" (https://www.ivrit.ai/en/license-faqs/). The license page is https://www.ivrit.ai/en/license/ (the address https://www.ivrit.ai/en/the-license/ redirects there). The page has two versions.

The v2 text is dated October 1st, 2024, and reads as follows.

> This material and data (the "Data") made available by ivrit.ai are made available under the terms of the Creative Commons Attribution 4.0 International License (CC BY 4.0), The full text of the CC-BY 4.0 license is available at https://creativecommons.org/licenses/by/4.0/.
>
> Notwithstanding the foregoing, the Data may only be used, modified and distributed for the express purpose of either (a) training AI models, or (b) academic research. In addition, the Data may not be used in order to create audiovisual material that simulates the voice or likeness of the specific individuals appearing or speaking in such materials and data (a "deep-fake"). The Data may not be distributed in violation of applicable export controls or economic sanctions. To the extent this paragraph is inconsistent with the CC-BY-4.0 license, the terms of this paragraph shall govern.

The v1 text is dated June 30th, 2023, and reads as follows.

> This material and data is licensed under the terms of the Creative Commons Attribution 4.0 International License (CC BY 4.0), The full text of the CC-BY 4.0 license is available at https://creativecommons.org/licenses/by/4.0/.
>
> Notwithstanding the foregoing, this material and data may only be used, modified and distributed for the express purpose of training AI models, and subject to the foregoing restriction. In addition, this material and data may not be used in order to create audiovisual material that simulates the voice or likeness of the specific individuals appearing or speaking in such materials and data (a "deep-fake"). To the extent this paragraph is inconsistent with the CC-BY-4.0 license, the terms of this paragraph shall govern.

Both versions add a third paragraph in which the user accepts that ivrit.ai gives no warranty and has no liability.

The other reader's summary is close, and the text differs from it in the following details:

- **Purpose.** v1 allows only "training AI models". v2 allows "training AI models" or "academic research".
- **Voices.** The text does not ban voice cloning work in general. It bans using the data to create material that simulates the voice or likeness of "the specific individuals appearing or speaking" in the data.
- **Sanctions.** v2 adds that the data may not be distributed in violation of export controls or economic sanctions.

Commercial use is allowed. The FAQ says "the additional restrictions imposed by Ivrit.ai do not restrict the use of the material for commercial purposes", and the license page says the license enables "use for training AI models for any reasonable purpose" and names commercial purposes among them.

The license limits what we do with the data, and it adds no condition on the trained model. ivrit.ai publishes its own models under Apache-2.0, and those models were trained on the same datasets (https://huggingface.co/ivrit-ai/whisper-large-v3-turbo). A model that we publish under CC BY 4.0 and ship in a commercial app is therefore inside the license. Our duties are attribution to ivrit.ai, no use of the data to imitate the speakers, and no redistribution of the data for other purposes.

I could not match every dataset to a version. The license page says the audio-base, audio-vad and audio-transcripts datasets are under v1, and that v2 "is currently used for data collected via our crowd-recording efforts". The audio-v2 card says the data is "all licensed under the ivrit.ai v1 license". The Hugging Face metadata uses the name "ivrit.ai-v2" for knesset-plenums-whisper-training, eval-whatsapp and eval-forced-alignment, and the name "ivrit.ai" for the other datasets. The organisation readme says datasets use "the ivrit.ai License (v2)" (https://huggingface.co/ivrit-ai). Both versions allow our use, so the version changes nothing for training.

Gated datasets need a Hugging Face account and one checkbox, "I have read the license, and agree to its terms". Approval is automatic. Without a token, the files and the license file inside the repository return an error. The gated datasets are the following:

- crowd-transcribe-v5, crowd-transcribe-v4, crowd-transcribe-v4-wm
- crowd-recital, crowd-recital-whisper-training
- knesset-plenums, knesset-plenums-whisper-training, knesset-committees, VoxKnesset
- audio-v2, audio-v2-opus, audio-v2-transcripts, audio-base, audio-vad, audio-transcripts, audio-labeled, whisper-training
- the evaluation sets eval-d1, eval-whatsapp and eval-forced-alignment
- the Yiddish sets crowd-recital-yi, crowd-recital-yi-whisper-training, crowd-whatsapp-yi and crowd-whatsapp-yi-whisper-training
- hebrew-handwriting-ocr-benchmark and jpress-demo

The datasets that are not gated are turbo-benchmark, audio-v2-40s, jbd, jpress2 and tts-arena-preferences. The ivrit.ai leaderboard scores models on five sets, ivrit-ai/eval-d1, ivrit-ai/eval-whatsapp, ivrit-ai/saspeech, google/fleurs (Hebrew) and imvladikon/hebrew_speech_kan (https://huggingface.co/spaces/ivrit-ai/hebrew-transcription-leaderboard/raw/main/benchmark.csv). The ivrit-ai/saspeech repository answers with an error without a login, so I could not read its card. The source of all gating facts is https://huggingface.co/api/datasets?author=ivrit-ai.

One small point needs a human. v1 names training as the only purpose, and we would also use eval-d1 to test. Testing is part of training a model, and ivrit.ai publishes eval-d1 for testing, so I read it as covered. An email to ivrit.ai would remove the doubt.

### 3. GigaAM-v3 as a teacher, and Russian audio to label with it

GigaAM-v3 may be used as a teacher. The Hugging Face repository is tagged "mit" and its card says "License: MIT" (https://huggingface.co/ai-sage/GigaAM-v3). The code repository has a standard MIT license file whose first lines are "MIT License" and "Copyright (c) 2024 GigaChat Team" (https://github.com/salute-developers/GigaAM/blob/main/LICENSE), and the readme says the project moved to MIT in December 2024. The MIT license lets anyone "use, copy, modify, merge, publish, distribute, sublicense, and/or sell" the software, and it has no term about the text that the software produces. Labels that we make with GigaAM-v3 are therefore ours to train on. The `e2e_ctc` and `e2e_rnnt` variants write punctuation and normalized text, so they can label in the style our model needs.

One check is outside the license. Sber is under sanctions in several countries, and a human should confirm that using software that Sber published openly raises no problem for us.

The teacher's license does not clear the audio. Each audio collection needs its own license, and the table lists the Russian collections I found.

| Collection | Hours | License of the audio | Safe for us |
|---|---|---|---|
| YODAS, Russian shards (https://huggingface.co/datasets/espnet/yodas) | 5,596 with uploader captions, 34,026 with automatic captions | "cc-by-3.0" | yes, see the YODAS caveat in section 1 |
| YODAS-Granary, Russian (https://huggingface.co/datasets/espnet/yodas-granary) | about 20,000 by my estimate from 2.3 TB of 16 kHz WAV | "CC-BY-3.0" | yes, same caveat, already labelled by Whisper large-v3 |
| YO-CPT-ru (https://huggingface.co/datasets/NCSpeech/YO-CPT-ru) | 6,052 | audio "CC BY 3.0", annotations "CC BY 4.0" | yes, the audio is denoised, and GigaAM v3 is already one of its three labelling models |
| Common Voice Scripted Speech 27.0, Russian | 293 in total, 257 validated | "CC0-1.0" | yes, see the Mozilla Data Collective terms in section 1 |
| Russian LibriSpeech (https://www.openslr.org/96/) | about 98 | "The dataset is Public Domain in the USA." | yes |
| SOVA RuDevices and RuAudiobooksDevices (https://github.com/sovaai/sova-dataset) | 101 and 298 | "Creative Commons BY 4.0" | yes |
| SOVA RuYoutube (same page) | 17,451 | "Creative Commons BY 4.0" as stated by SOVA | unclear, SOVA does not own the YouTube recordings |
| Shkolkovo webinars (https://huggingface.co/datasets/ZeroAgency/shkolkovo-bobr.video-webinars-audio, repacked as https://huggingface.co/datasets/Vikhrmodels/ToneWebinars) | 2,208 | "License: MIT", and the card says "The copyright for course materials belongs to Shkolkovo.online. Intended use - LLM and STT/TTS models training." | unclear until we confirm that the publisher may license the recordings |
| Golos (https://www.openslr.org/114/) | 1,240 | "Public license with attribution and conditions reserved" | no (share-alike), see question 1 |
| Dusha, crowd part (https://github.com/salute-developers/golos/tree/master/dusha) | 255.7 | same license as Golos | no (share-alike) |
| Open STT (https://github.com/snakers4/open_stt) | 20,108 | "CC-BY-NC and commercial usage available after agreement with dataset authors" | no |
| MLCommons Unsupervised People's Speech (https://huggingface.co/datasets/MLCommons/unsupervised_peoples_speech) | more than 1,000,000 in all languages, Russian share not stated | per file CC-BY or CC-BY-SA, and the card says "We license this dataset under https://creativecommons.org/licenses/by-sa/4.0/" | unclear, would need a filter by file license and by language |
| VoxLingua107, Russian (https://huggingface.co/datasets/TalTechNLP/voxlingua107_wds) | 73 | "Creative Commons Attribution 4.0 International License", and "The copyright remains with the original owners of the video" | unclear |

The largest cleared source of Russian audio is YODAS, with about 39,600 hours in the Russian shards. The human-labelled Russian sets that are cleared add up to only about 750 hours, so teacher labelling of YODAS audio is the main way to get more Russian data.

### 4. Training splits of the Open ASR Leaderboard sets

| Set | License as stated | May we train a CC BY 4.0 model on it | Source |
|---|---|---|---|
| LibriSpeech | "CC BY 4.0" | yes | https://www.openslr.org/12/ |
| AMI | "cc-by-4.0" | yes | https://huggingface.co/datasets/edinburghcstr/ami |
| VoxPopuli | data "CC0" | yes | https://github.com/facebookresearch/voxpopuli |
| GigaSpeech | card tag "apache-2.0", and the access terms say "Researcher shall use the Database only for non-commercial research and educational purposes" | no | https://huggingface.co/datasets/speechcolab/gigaspeech |
| SPGISpeech | Kensho terms say "The Content is provided for academic research purposes and internal use only" and "You shall not modify the Content; create derivative works based on the Content" | no | https://huggingface.co/datasets/kensho/spgispeech |
| Earnings-22 | "CC BY-SA 4.0" | no (share-alike), and the set has 119 hours and is used as a test set | https://github.com/revdotcom/speech-datasets/tree/main/earnings22 |

Three of the six sets are cleared for training. They are LibriSpeech, AMI and VoxPopuli.

## 1. English, Russian and Hebrew datasets

### English

| Dataset | Hours | Speech | Transcripts | License as stated | Terms | Gated | Size | Host and source | Safe for us |
|---|---|---|---|---|---|---|---|---|---|
| LibriSpeech | about 1,000 (960 for training) | read audiobooks | book text aligned to audio, normalized, no punctuation or capitals | "CC BY 4.0" | commercial use allowed, no share-alike | no | about 59 GB of training archives, 61.4 GB as parquet | https://www.openslr.org/12/ and `openslr/librispeech_asr` | yes |
| LibriSpeech-PC | same audio as LibriSpeech | read audiobooks | the same text with punctuation and capitals restored, some samples dropped | "CC BY 4.0" | commercial use allowed | no | 25 MB of manifests | https://www.openslr.org/145/ | yes |
| LibriHeavy (labels for Libri-Light) | 50,794 in "large", 5,042 in "medium", 509 in "small" | read audiobooks | original book text with punctuation and capitals, and a normalized version | manifests "Apache-2.0", Libri-Light code "MIT", audio from LibriVox | commercial use allowed | no | audio 3.05 TB for large, 321 GB for medium, 35 GB for small, manifests 49 GB, a packaged copy is 1,554 GB | https://github.com/k2-fsa/libriheavy, https://github.com/facebookresearch/libri-light/blob/main/data_preparation/README.md, `pkufool/libriheavy`, `mythicinfinity/libriheavy` | yes |
| Multilingual LibriSpeech, English | 44,659.74 | read audiobooks | normalized book text | "CC BY 4.0" | commercial use allowed | no | 2.4 TB as FLAC, 651 GB as Opus | https://www.openslr.org/94/ and `parler-tts/mls_eng` | yes, same LibriVox source as LibriHeavy |
| Common Voice Scripted Speech 27.0, English (cut-off 11 September 2026) | 3,795.9 in total, 2,826.8 validated | read sentences, many accents, consumer microphones | the sentence the speaker was shown, checked by votes | "CC0-1.0" | no conditions in the license, extra platform terms apply | account and license acceptance on Mozilla Data Collective | 95.0 GB (shown as 88.43 GB on the site) | https://mozilladatacollective.com/organization/cmfh0j9o10006ns07jq45h7xk, stats at https://github.com/common-voice/cv-dataset | yes, a human should read the platform terms |
| Common Voice Spontaneous Speech 5.0, English | 5,898 clips, hours not read | spontaneous answers to questions | human | "CC0-1.0" | same as above | same as above | 0.54 GB | same as above | yes |
| VoxPopuli, English | 543 transcribed, 29 accented English for testing, 24,100 unlabelled | European Parliament speeches | official transcripts, `raw_text` and `normalized_text` fields | data "CC0", code "CC BY-NC 4.0" | commercial use allowed for the data | no | 98.8 GB for the English labelled set, 4.9 GB for the accented set | https://github.com/facebookresearch/voxpopuli and `facebook/voxpopuli` | yes |
| The People's Speech | "30,000+ hours" in total, at least 8,593 in the `clean` subset | interviews, public hearings and other speech from the Internet Archive | existing transcripts aligned by machine, lower case in the card example | card tags "cc-by-2.0", "cc-by-2.5", "cc-by-3.0", "cc-by-4.0", "cc-by-sa-3.0", "cc-by-sa-4.0", and the card says "We provide CC-BY and CC-BY-SA subsets" | commercial use allowed, the `clean_sa` and `dirty_sa` subsets are share-alike | no | clean 398.6 GB, dirty 1,496.7 GB, clean_sa 72.5 GB, dirty_sa 149.3 GB | `MLCommons/peoples_speech`, paper https://arxiv.org/abs/2111.09344 | yes for `clean` and `dirty`, no (share-alike) for the two `_sa` subsets |
| GigaSpeech | 10,000 labelled (from memory) | audiobooks, podcasts, YouTube | not read today | card tag "apache-2.0", access terms limit use to "non-commercial research and educational purposes" | no commercial use | yes, form and terms | 3.0 TB on the hub | `speechcolab/gigaspeech` | no |
| SPGISpeech | 5,000 (from memory) | earnings calls | professional, with punctuation and capitals (from memory) | "other", Kensho terms of usage | research and internal use only, no derivative works | yes | 1.2 TB on the hub | `kensho/spgispeech` | no |
| Earnings-21 and Earnings-22 | 39 and 119 | earnings calls, many accents in Earnings-22 | human, with punctuation and capitals | "CC BY-SA 4.0" | commercial use allowed, share-alike | no | not found | https://github.com/revdotcom/speech-datasets | no (share-alike), good test sets |
| AMI | 100 | meetings, headset and far-field microphones, mostly non-native speakers | human, normalized in the hub version | "cc-by-4.0" | commercial use allowed | no | 15.2 GB headset, 13.8 GB far-field | `edinburghcstr/ami` | yes |
| TED-LIUM 3 | 452 (from memory) | TED talks | not read today | "CC BY-NC-ND 3.0" | no commercial use, no derivatives | the OpenSLR page now says "Resource not found: 51" and `LIUM/tedlium` returns an error | about 51 GB | https://lium.univ-lemans.fr/en/ted-lium3/, tag on `distil-whisper/tedlium` | no |
| YODAS and YODAS2, English | 29,155 with uploader captions, 140,697 with automatic captions | YouTube videos that uploaders marked with a Creative Commons license | captions as uploaded, "not necessarily transcribed by a human", noisy | "cc-by-3.0" | commercial use allowed, attribution required | no | each shard is at most 500 GB, English uploader-caption shards are en000 to en005, the whole YODAS repository is 34.9 TB | `espnet/yodas`, `espnet/yodas2`, paper https://arxiv.org/abs/2406.00899 | yes, with a caveat on attribution, see below |
| Granary and YODAS-Granary (NVIDIA) | about 643,000 for recognition in 25 languages, 275,000 in English | YouTube, parliament, audiobooks | machine labels from Whisper large-v3 with punctuation and capitals restored by Qwen2.5-7B | Granary "cc-by-4.0", YODAS-Granary "CC-BY-3.0", MOSEL "CC-BY-4.0", and "Original Audio Corpora: See respective source licenses" | commercial use allowed | no | YODAS-Granary English is 11.3 TB with audio, the other parts are label files | `nvidia/Granary`, `espnet/yodas-granary`, `FBK-MT/mosel`, paper https://arxiv.org/abs/2505.13404 | yes for the YODAS, VoxPopuli and Libri-Light parts, unclear for the YouTube-Commons part because its audio must be fetched from YouTube |
| Granary-v2 (NVIDIA) | labels for 419,974 in 48 languages | 16 source sets | machine labels, with normalized, written-form and other text fields | "OpenMDW-1.1", except the People's Speech labels under "CC BY-SA 4.0" | OpenMDW places no limit on use | no | label files only, 306 GB for all languages | `nvidia/Granary-v2` | yes for the labels, except the People's Speech labels, and the audio follows each source license |
| Emilia and Emilia-YODAS, English | 46,800 and 92,200 | talk shows, podcasts, YouTube | machine labels, audio processed for speech generation | Emilia "CC BY-NC 4.0", Emilia-YODAS "CC BY 4.0" | Emilia has no commercial use | yes, terms of access | 7.2 TB for all languages | `Amphion/Emilia-Dataset` | no for Emilia, yes for Emilia-YODAS |
| FLEURS, English | about 12 per language | read sentences | human, raw and normalized text | "cc-by-4.0" | commercial use allowed | no | 2.4 GB | `google/fleurs`, paper https://arxiv.org/abs/2205.12446 | yes, better kept as a test set |
| CoVoST 2 | 2,880 in all languages | Common Voice clips with translations | human | the repository says CoVoST data is "CC0", the hub card is tagged "cc-by-nc-4.0" | the two sources disagree | no | 0.4 GB of text, audio comes from Common Voice | https://github.com/facebookresearch/covost and `facebook/covost2` | unclear, and it adds nothing to Common Voice for recognition |
| Europarl-ASR | 1,300 | European Parliament debates in English | official non-verbatim transcripts, plus machine-filtered and machine-made verbatim versions, 18 hours revised by hand | parliament data under the European Parliament legal notice, the rest "CC BY 4.0" | the notice allows "non-commercial or commercial dissemination, provided that the entire item is reproduced and the source is acknowledged" | no | not found | https://www.mllp.upv.es/europarl-asr/ and its LICENSE file | yes |
| EdAcc | about 40 | video-call conversations in many first-language and second-language accents | professional, with hesitations and overlaps | "CC-BY-SA", and the earlier files were withdrawn "due to a change in the license" | commercial use allowed, share-alike | no | 5.51 GB | https://doi.org/10.7488/ds/7914 and `edinburghcstr/edacc` | no (share-alike), good test set |
| L2-ARCTIC | 24 non-native speakers with about one hour each | read speech and some spontaneous speech | the sentences that were read, plus manual annotation of a subset | "CC BY-NC 4.0" | no commercial use | form with name and email | not found | https://psi.engr.tamu.edu/l2-arctic-corpus/ | no |
| GLOBE V2 | 535 | Common Voice clips from 23,519 speakers and 164 accents, filtered and enhanced | human | "cc0-1.0" | no conditions | no | 76.5 GB | `MushanW/GLOBE_V2`, paper https://arxiv.org/abs/2406.14875 | yes, overlaps Common Voice |
| VCTK 0.92 | 82 in NVIDIA's count | 110 speakers with various accents reading newspaper text | human | "Creative Commons License: Attribution 4.0 International" | commercial use allowed | no | 10.94 GB | https://datashare.ed.ac.uk/handle/10283/3443 | yes |
| speechocean762 | 5,000 utterances | non-native speakers whose first language is Mandarin, half of them children | human | "Attribution 4.0 International (CC BY 4.0)" on OpenSLR, "apache-2.0" on the hub | commercial use allowed | no | 520 MB | https://www.openslr.org/101/ | yes |
| NOTSOFAR-1 | 315 recorded meetings of about 6 minutes, plus a simulated set of up to about 1,000 hours | far-field meetings in 30 rooms | human | "Creative Commons Attribution 4.0 International License (CC BY 4.0)" | commercial use allowed | no | not found for the recorded part | https://github.com/microsoft/NOTSOFAR1-Challenge and `microsoft/NOTSOFAR` | yes |
| LibriTTS, LibriTTS-R, Hi-Fi TTS | 585, 585, 291.6 | read audiobooks | from the original materials of LibriSpeech | "CC BY 4.0" | commercial use allowed | no | about 79 GB, 82 GB and 41 GB | https://www.openslr.org/60/, https://www.openslr.org/141/, https://www.openslr.org/109/ | yes, overlaps LibriSpeech |
| Loquacious Set | 25,000 | a mix of LibriHeavy, YODAS, People's Speech `clean`, Common Voice and VoxPopuli | normalized to 26 letters and the apostrophe | "cc-by-3.0" and "cc-by-4.0", built from CC0 and CC BY sources | commercial use allowed | no | 2 TB of shards | `speechbrain/LoquaciousSet`, paper https://arxiv.org/abs/2505.21578 | yes |
| AfriSpeech-200 | 200 (from the name) | African accents, clinical and general text | human | "cc-by-nc-sa-4.0" | no commercial use | yes, manual | not read | `intronhealth/afrispeech-200` | no |
| UK and Ireland dialects, Nigerian English | not read | read sentences | human | "Attribution-ShareAlike 4.0 International" | share-alike | no | not summed | https://www.openslr.org/83/ and https://www.openslr.org/70/ | no (share-alike) |
| Svarah (Indian English) | 9.6 | read and spontaneous | human | not found | not found | yes | 1.1 GB | https://github.com/AI4Bharat/Svarah | unclear |
| National Speech Corpus (Singapore) | 2,723 labelled by NVIDIA | read and conversational Singapore English | human | "Singapore Open Data Licence" according to NVIDIA's card, not checked at the source | not checked | request to IMDA | not found | https://www.imda.gov.sg/how-we-can-help/national-speech-corpus | unclear |
| Basis Conversations 1500, English | 174.4 | strangers talking on calls, two to four people, one track per speaker | machine, and the card says not to train on them | "basis-data-license-1.0", text not readable without access | not read | yes, a person reviews each request | 254.5 GB for all languages | `basis-ai/basis-conversations-1500` | unclear |
| Seamless Interaction, WorldSpeech | not read | conversations, many languages | not read | "cc-by-nc-4.0" | no commercial use | no | 25.6 TB and 2.8 TB | `facebook/seamless-interaction`, `disco-eth/WorldSpeech` | no |
| Multilingual TEDx | not read | TEDx talks in 8 languages, Russian included | human | "Creative Commons Attribution-NonCommercial-NoDerivs 4.0 (CC BY-NC-ND 4.0)" | no commercial use, no derivatives | no | 10 GB for Russian | https://www.openslr.org/100/ | no |

The YODAS caveat applies to every set built from YODAS. CC BY 3.0 asks for attribution to the creator of each video. The YODAS2 card says its `video_id` "is not the video_id in Youtube", and the YO-CPT-ru card says YODAS2 does not expose the source identifiers directly. We can therefore credit the YODAS dataset, and we cannot credit each uploader from the released files. A second risk is that an uploader marked a video with a Creative Commons license without owning it. The YODAS card gives an email address for removal requests. NVIDIA trained Parakeet v3 on YODAS-Granary, so the model we start from already depends on the same position.

The Mozilla Data Collective terms add conditions on top of CC0 (https://mozilladatacollective.com/terms, last updated 28 October 2026). The terms require an account. They forbid attempts to "re-identify the individual contributor", and they forbid hosting the dataset elsewhere "except as expressly permitted under the applicable Data Consumer License". Appendix 1 also says that the user "shall ensure that any synthetic data, derivative datasets, or model outputs generated using the Dataset (a) do not contain personal data, copyrighted material without authorization, harmful or unlawful speech, or other prohibited content, and (b) are clearly disclosed to downstream users as machine-generated." A human should decide whether the last sentence affects a dictation model. Older Common Voice versions are still on the hub as third-party copies, e.g., `fsicoli/common_voice_22_0`, while the official `mozilla-foundation` repositories are now empty or closed.

### Russian

| Dataset | Hours | Speech | Transcripts | License as stated | Terms | Gated | Size | Host and source | Safe for us |
|---|---|---|---|---|---|---|---|---|---|
| Golos (Sber) | about 1,240 (1,095 crowd and 132.4 far-field for training, 12.6 for testing) | short read phrases from crowd workers, and far-field speech to smart devices | human, normalized text | "Public license with attribution and conditions reserved" | commercial use allowed, share-alike on adapted material | no | 20.5 GB as Opus, about 144 GB as WAV | https://www.openslr.org/114/ and https://github.com/salute-developers/golos | no (share-alike), see question 1 |
| Dusha (Sber) | 346.6 (255.7 crowd, 90.9 podcast) | acted and natural emotional speech | human | same license files as Golos, and the podcast audio is not provided "According to the license issue" | same as Golos | no | 28 GB for the crowd part | https://github.com/salute-developers/golos/tree/master/dusha | no (share-alike) |
| Common Voice Scripted Speech 27.0, Russian | 293.15 in total, 256.8 validated | read sentences | the sentence shown to the speaker | "CC0-1.0" | no conditions, platform terms apply | account on Mozilla Data Collective | 7.1 GB (shown as 6.61 GB) | https://mozilladatacollective.com and https://github.com/common-voice/cv-dataset | yes |
| Common Voice Spontaneous Speech 5.0, Russian | 783 clips | spontaneous answers | human | "CC0-1.0" | same | same | 93 MB | same | yes |
| Russian LibriSpeech (RuLS) | about 98 | read audiobooks from LibriVox | book text, normalized | "The dataset is Public Domain in the USA." | no conditions in the USA | no | 9.1 GB | https://www.openslr.org/96/, copies `istupakov/russian_librispeech` (tagged "cc-by-4.0") and `bond005/rulibrispeech` | yes |
| SOVA RuDevices | 101 | live speech recorded on devices | human | "Creative Commons BY 4.0" | commercial use allowed | no | 10.42 GB | https://github.com/sovaai/sova-dataset (files on Yandex Disk), `bond005/sova_rudevices` | yes |
| SOVA RuAudiobooksDevices | 298 | audiobooks read aloud | human | "Creative Commons BY 4.0" | commercial use allowed | no | 30.24 GB | same | yes, the page does not say where the audiobooks came from |
| SOVA RuYoutube | 17,451 | YouTube speech | machine | "Creative Commons BY 4.0" as stated by SOVA | SOVA does not own the recordings | no | 1,873 GB | same | unclear |
| Open STT | 20,108 | radio, public speeches, audiobooks, YouTube, phone calls | mostly aligned or machine-made, three small sets annotated by hand | "CC-BY-NC and commercial usage available after agreement with dataset authors" | no commercial use without an agreement | no | 2,369 GB | https://github.com/snakers4/open_stt | no |
| Buriy audiobooks | 4.9 in the hand-annotated set | audiobooks | human | part of Open STT, same license | same | no | 1 GB | same | no |
| Podlodka Speech | 107 clips | podcast | human | not found, the card has no license | not found | no | 188 MB | `bond005/podlodka_speech` | unclear, treat as no |
| Taiga Speech | 173,442 clips | not described | not described | not found, the cards are empty | not found | no | 119.9 GB, and 2.6 GB for v2 | `bond005/taiga_speech`, `bond005/taiga_speech_v2` | unclear, treat as no |
| FLEURS, Russian | about 12 | read sentences | human | "cc-by-4.0" | commercial use allowed | no | 2.6 GB | `google/fleurs` | yes, better kept as a test set |
| YODAS, Russian | 5,596 with uploader captions, 34,026 with automatic captions | YouTube | captions as uploaded | "cc-by-3.0" | commercial use allowed, attribution | no | shards ru000, ru001 and ru100 to ru106, each at most 500 GB | `espnet/yodas` | yes, with the YODAS caveat |
| YODAS-Granary, Russian | 9,867,914 segments, about 20,000 hours by my estimate | YouTube | Whisper large-v3 labels with punctuation and capitals restored | "CC-BY-3.0" | commercial use allowed, attribution | no | 2.3 TB | `espnet/yodas-granary` | yes, with the YODAS caveat |
| YO-CPT-ru | 6,052 | YouTube, one speaker per clip, denoised | agreement of three recognizers, plus a punctuated field made with GPT-4.1-mini | "yo-cpt-ru", annotations "CC BY 4.0", audio "CC BY 3.0" | commercial use allowed | no | 1,008.9 GB | `NCSpeech/YO-CPT-ru` | yes for the audio and the `text` field, and I would not use the `text_denorm` field because it came from a paid OpenAI service |
| Shkolkovo webinars, also published as ToneWebinars | 2,053.55 for training and 154.34 for validation | exam-preparation webinars, spontaneous | Whisper | "License: MIT" on the source card, "apache-2.0" on the repack | commercial use allowed if the publisher holds the rights | no | 690 GB | `ZeroAgency/shkolkovo-bobr.video-webinars-audio`, `Vikhrmodels/ToneWebinars`, `TeraTTS/webinars` | unclear until we confirm the publisher's rights |
| ToneBooks, ToneBooksPlus, AudiobookRu, biggest-ru-book, SpeechRu | 188.6 for ToneBooks, "almost 1000" for biggest-ru-book, others not stated | audiobooks and podcasts scraped from the web | machine or none | uploader tags "apache-2.0", "other" or none | the uploaders do not own the recordings | no | 21 GB to 694 GB | `Vikhrmodels/ToneBooks`, `Vikhrmodels/ToneBooksPlus`, `Muncy/AudiobookRu`, `its5Q/biggest-ru-book`, `Sinoosoida/SpeechRu` | no |
| ESpeech-podcasts | not read | podcasts | machine | "cc-by-nc-4.0", and the access text limits use to non-commercial research and education | no commercial use | yes | 503.5 GB | `ESpeech/ESpeech-podcasts` | no |
| Balalaika SFT | 15,606.8 | a mix of Golos, Open STT, webinars, audiobooks and podcasts | agreement of seven recognizers, punctuation restored | not found for the main repository, the parts are tagged "cc-by-nc-4.0", "cc-by-sa-4.0" and "apache-2.0" | mixed | no | 5.3 TB | `lab260/balalaika-sft-rover7-punct` | no |
| UN transcription corpus | under 1,000 meetings, hours not stated | United Nations meetings with interpretation into six languages | official verbatim records, not aligned | "cc-by-4.0" | commercial use allowed | no | 51.8 GB | `united-nations/transcription-corpus` | yes, needs alignment |
| Basis Conversations 1500, Russian | 28.5 | spontaneous calls | machine | "basis-data-license-1.0", not readable without access | not read | yes | part of 254.5 GB | `basis-ai/basis-conversations-1500` | unclear |
| Granary-v2, Russian labels | 1,111 for Golos, 147 for Dusha, plus FLEURS and Common Voice | same audio as the sources | machine | "OpenMDW-1.1" for the labels | the audio keeps the Golos license | no | 442 MB | `nvidia/Granary-v2` | the labels are fine, the Golos and Dusha audio is not |

### Hebrew

| Dataset | Hours | Speech | Transcripts | License as stated | Terms | Gated | Size | Host and source | Safe for us |
|---|---|---|---|---|---|---|---|---|---|
| ivrit.ai crowd-transcribe-v5 | about 300 | segments of public audio, mostly podcasts | volunteers, segment by segment | "ivrit.ai" | AI training only in v1, commercial use allowed, no deep-fakes | yes, automatic | 20.0 GB | `ivrit-ai/crowd-transcribe-v5`, hours from https://huggingface.co/ivrit-ai/whisper-large-v3-turbo | yes |
| ivrit.ai crowd-recital | 50.4 | volunteers reading Wikipedia articles on their own devices | the article text, aligned by Stable Whisper | "ivrit.ai" | same | yes, automatic | 2.9 GB, or 2.4 GB in Whisper training form | `ivrit-ai/crowd-recital`, `ivrit-ai/crowd-recital-whisper-training` | yes |
| ivrit.ai knesset-plenums | about 8,825 recorded, about 4,700 above the 0.7 quality score | parliament plenary sessions, with shouting and overlap | official protocols, which are not verbatim by design, aligned by machine | "ivrit.ai", and "ivrit.ai-v2" on the training form | same, v2 also allows academic research | yes, automatic | 438.3 GB, or 365.1 GB in Whisper training form | `ivrit-ai/knesset-plenums`, `ivrit-ai/knesset-plenums-whisper-training` | yes |
| ivrit.ai knesset-committees | about 15,466 recorded, about 7,886 above the 0.7 quality score | parliament committee sessions | official protocols, not verbatim, with speaker labels | "ivrit.ai" | same | yes, automatic | 692.4 GB | `ivrit-ai/knesset-committees` | yes |
| ivrit.ai VoxKnesset | 2,307 | single-speaker parliament segments with age and background labels | from the plenary protocols | "ivrit.ai" | same | yes, automatic | 275.4 GB | `ivrit-ai/VoxKnesset` | yes, overlaps knesset-plenums |
| ivrit.ai audio-v2 and its transcripts | more than 20,000 | podcasts and other sources listed in the repository | machine, from ivrit.ai's Whisper turbo model | "ivrit.ai", and the card says v1 | same | yes, automatic | 1.21 TB, or 328 GB as Opus, plus 14.4 GB of transcripts | `ivrit-ai/audio-v2`, `ivrit-ai/audio-v2-opus`, `ivrit-ai/audio-v2-transcripts` | yes |
| ivrit.ai older sets (crowd-transcribe-v4, whisper-training, audio-base, audio-vad, audio-transcripts) | "over 250" for crowd-transcribe-v4 | same sources | volunteers or machine | "ivrit.ai" (v1 for the audio sets) | same | yes, automatic | 15.2 GB, 6.0 GB, 1,772 GB and smaller | `ivrit-ai` | yes, replaced by the newer sets |
| ivrit.ai evaluation sets | eval-whatsapp has 54 recordings and 70.8 minutes, eval-d1 is 82.2 MB, turbo-benchmark is 297 seconds | podcasts and WhatsApp voice notes | experts | "ivrit.ai" for eval-d1 and turbo-benchmark, "ivrit.ai-v2" for eval-whatsapp and eval-forced-alignment | same | yes, automatic, except turbo-benchmark | under 0.2 GB | `ivrit-ai/eval-d1`, `ivrit-ai/eval-whatsapp`, `ivrit-ai/eval-forced-alignment`, `ivrit-ai/turbo-benchmark` | yes, for testing |
| HebDB | about 2,500 | six podcast and testimony sources, spontaneous | machine labels with a quality score, plus the raw recordings | "Creative Commons Attribution 4.0 International License (CC BY 4.0)" | commercial use allowed | no | 891.2 GB with raw and processed forms | `SLPRL-HUJI/HebDB`, paper https://arxiv.org/abs/2407.07566 | yes, the card does not say how the lab cleared the podcasts |
| Common Voice Scripted Speech 27.0, Hebrew | 7.21 in total, 5.34 validated | read sentences | the sentence shown | "CC0-1.0" | no conditions, platform terms apply | account on Mozilla Data Collective | 0.2 GB | https://mozilladatacollective.com/datasets/cmu5pryjm010xmi07rcfd1gs1 | yes |
| FLEURS, Hebrew | about 12 | read sentences | human | "cc-by-4.0" | commercial use allowed | no | 2.8 GB | `google/fleurs` | yes, better kept as a test set |
| YODAS, Hebrew (code "iw") | 161 | YouTube | captions as uploaded | "cc-by-3.0" | commercial use allowed, attribution | no | one shard, about 16 GB by my estimate | `espnet/yodas` | yes, with the YODAS caveat |
| SASPEECH | 30 (4 with manual transcripts, 26 with machine transcripts) | one speaker in a studio | human and machine | "Custom non-commercial (See README)" | no commercial use | no | 11 GB | https://www.openslr.org/134/ | no |
| Hebrew speech from Kan, Coursera and Campus | not stated | broadcast and lectures | not stated | not found, the cards have no license | not found | no | 2.0 GB, 7.7 GB and 17.3 GB | `imvladikon/hebrew_speech_kan`, `imvladikon/hebrew_speech_coursera`, `imvladikon/hebrew_speech_campus` | no |
| Verbit Hebrew medical audio | not read | medical speech | human | "cc-by-nc-4.0" | no commercial use | yes | not read | `verbit/hebrew_medical_audio` | no |
| Knesset committees with speakers | not read | parliament | machine | "cc-by-sa-4.0" | share-alike | no | 1.0 GB | `knesset-asr/knesset-committees-speakers` | no (share-alike) |
| Basis Conversations 1500, Hebrew | 25.0 | spontaneous calls | machine | "basis-data-license-1.0", not readable without access | not read | yes | part of 254.5 GB | `basis-ai/basis-conversations-1500` | unclear |
| VoxLingua107, Hebrew | 96 | YouTube, no transcripts | none | "Creative Commons Attribution 4.0 International License", and "The copyright remains with the original owners of the video" | the publisher does not own the recordings | no | part of 1.55 TB | `TalTechNLP/voxlingua107_wds` | unclear |

Only about 350 Hebrew hours have human transcripts made for recognition, in crowd-transcribe-v5 and crowd-recital. The parliament sets are large, and their text is the official protocol, which follows grammar rules and differs from the spoken words. Granary-v2 has Hebrew labels only for FLEURS and Common Voice.

### Speech that mixes Russian or Hebrew with English

| Dataset | What it is | License as stated | Source | Safe for us |
|---|---|---|---|---|
| CS-YODAS | mixed-language YouTube speech found by mining YODAS, 313 hours in the paper, 1,081 records with Russian as the main language | "CC-BY-NC-4.0" in the card | `byan/cs-yodas`, https://arxiv.org/abs/2606.11514 | no |
| CS-FLEURS | 300 hours of read and synthetic mixed speech in 113 language pairs, Russian and Hebrew coverage not checked | "cc-by-nc-4.0" | `byan/cs-fleurs`, https://arxiv.org/abs/2509.14161 | no |
| SwitchLingua | recorded mixed-language speech in several languages | "cc-by-nc-4.0" | `Shelton1013/SwitchLingua_audio` | no |
| Hebrish sentence sets | English sentences with Hebrew words and Israeli names in Latin letters, read by one speaker with an Irish accent on a phone | "cc-by-4.0" | `danielrosehill/English-Hebrew-Codeswitching-Sentences`, test set `Hebrish/English-Hebrew-Codeswitching-ASR-Benchmark` | yes, one voice only, gated with automatic approval |
| Common Voice Code Switching | listed as "Alpha" with no release | not released | https://github.com/common-voice/cv-dataset | not available |
| Kazakh and Russian mixed speech | under 1,000 clips | "cc-by-4.0" | `Tim2190/kazakh-codeswitch-asr` | not our language pair |

I found no Russian and English mixed speech set with a license that allows our use. The only cleared Hebrew and English set is the single-speaker Hebrish data. Granary-v2 has a `code_switched_text` label field, which is a label on existing audio and not a separate collection.

## 2. Other languages

Common Voice figures are total hours and validated hours in version 27.0 under "CC0-1.0". YODAS figures are hours with uploader captions plus hours with automatic captions under "cc-by-3.0". Multilingual LibriSpeech is "CC BY 4.0" with normalized text. Common Voice text is the sentence shown to the speaker. YODAS text is the caption as uploaded, and YODAS-Granary adds machine labels with punctuation and capitals for the European languages.

| Language | Largest sets with a license that allows our use | Largest sets that do not |
|---|---|---|
| Ukrainian | YODAS 397 plus 450. Voice of America 390.99 hours, "cc-by-4.0" (`speech-uk/voice-of-america`). Common Voice 121.37 and 108.75 | none checked |
| German | YODAS 3,064 plus 10,949. Multilingual LibriSpeech 1,966.51. Common Voice 1,491.92 and 1,394.83 | Emilia German part, "CC BY-NC 4.0" |
| French | YODAS 2,424 plus 18,450. Multilingual LibriSpeech 1,076.58. Common Voice 1,217.36 and 1,108.28 | Multilingual TEDx, "CC BY-NC-ND 4.0" |
| Spanish | YODAS 3,738 plus 33,423. Multilingual LibriSpeech 917.68. Common Voice 2,282.72 and 597.6 | Multilingual TEDx |
| Italian | YODAS 1,455 plus 9,232. Common Voice 430.5 and 363.9. Multilingual LibriSpeech 247.38 | Multilingual TEDx |
| Portuguese | FalAR, 4,703 hours in NVIDIA's count, "cc-by-4.0", 565.5 GB (`inesc-id/FalAR`). YODAS 1,631 plus 18,678. Common Voice 230.38 and 188.84 | Multilingual TEDx |
| Polish | YODAS 758. Common Voice 189.02 and 177.02. VoxPopuli 111. Multilingual LibriSpeech 103.65 | none checked |
| Dutch | Multilingual LibriSpeech 1,554.24. YODAS 413 plus 2,490. Common Voice 141.26 and 126.51 | none checked |
| Arabic | MASC, 1,000 hours from YouTube, tagged "cc-by-4.0" on a copy (`MohamedRashad/MASC-Arabic`), rights in the videos not checked. YODAS 290. Common Voice 158.27 and 93.34 | GigaSpeech 3, 39,000 hours, "for scientific research and evaluation only" (`speechcolab/gigaspeech3`) |
| Turkish | YODAS 589 plus 4,068. Turkish Speech Corpus 218.2 hours, "mit" (`issai/Turkish_Speech_Corpus`). Common Voice 135.77 and 130.22 | none checked |
| Hindi | IndicVoices, 11,200 transcribed hours in 22 languages, "cc-by-4.0", gated, Hindi share not on the card (`ai4bharat/IndicVoices`). Shrutilipi, "over 6400" hours in 12 languages, "cc-by-4.0" (`ai4bharat/Shrutilipi`). YODAS 481 | none checked |
| Chinese | Common Voice 1,074.96 and 240.11. YODAS 299 | WenetSpeech, 10,000 hours, "available to download for non-commercial purposes" (`wenet-e2e/wenetspeech`). Emilia Chinese part, 49,900 hours, "CC BY-NC 4.0" |
| Japanese | YODAS 1,094 plus 2,930. Common Voice 726.23 and 372.6 | ReazonSpeech, 35,000 hours of television, "SOLELY FOR THE PURPOSE OF JAPANESE COPYRIGHT ACT ARTICLE 30-4" (`reazon-research/reazonspeech`) |

Sources are https://huggingface.co/datasets/espnet/yodas for YODAS, https://github.com/common-voice/cv-dataset for Common Voice, and https://huggingface.co/datasets/facebook/multilingual_librispeech for Multilingual LibriSpeech.

## 3. Noise, music and room echo

| Collection | Content and size | License as stated | Source | Safe for us |
|---|---|---|---|---|
| MUSAN | music, speech and noise, 11 GB | "Attribution 4.0 International (CC BY 4.0)" | https://www.openslr.org/17/ | yes, the per-file license lists inside the archive were not read |
| OpenSLR 26 | simulated room impulse responses, 178 MB at 16 kHz | "Apache 2.0" | https://www.openslr.org/26/ | yes |
| OpenSLR 28 | simulated and real room impulse responses and noises, 1.3 GB | "Apache 2.0" | https://www.openslr.org/28/ | yes, the real responses come from three other databases whose own terms I did not read |
| DNS Challenge | 58 GB of noise and 5.9 GB of impulse responses | repository "CC-BY-4.0", code "MIT", and "The datasets are provided under the original terms that Microsoft received such datasets" | https://github.com/microsoft/DNS-Challenge | unclear as a whole, because the noise mixes AudioSet clips from YouTube, Freesound clips under CC0 and DEMAND |
| MS-SNSD | noise from Freesound under CC0 and from DEMAND | code "MIT" | https://github.com/microsoft/MS-SNSD | yes for the Freesound part |
| FSD50K | 51,197 Freesound clips, 24.7 GB | each clip has its own license (CC0, CC-BY, CC-BY-NC or CC Sampling+), and "FSD50K is released under CC-BY" as a whole | https://zenodo.org/records/4060432 | yes for the CC0 and CC-BY clips, which the provided files identify. The page also says "If you'd like to use FSD50K for commercial purposes, please contact" the authors |
| WHAM! noise | recorded in cafes, bars and parks, 17 GB | "Creative Commons Attribution-NonCommercial 4.0 International License" | http://wham.whisper.ai/ | no |
| DEMAND | 15 multi-channel recordings of real places, 7.4 GB | the description says "Creative Commons Attribution-ShareAlike 3.0 Unported License", and the Zenodo license field says "cc-by-4.0" | https://zenodo.org/records/1227121 | no (share-alike) until the conflict is settled |
| AudioSet | labels and features for YouTube clips | the dataset is "Creative Commons Attribution 4.0 International (CC BY 4.0)", and the ontology is "CC BY-SA 4.0" | https://research.google.com/audioset/download.html | unclear, Google licenses the labels and does not license the YouTube audio |
| AudioSet copies and subsets | audio copies, e.g., `agkphysics/AudioSet` and `bond005/audioset-nonspeech` | tagged "cc-by-4.0" by the uploaders | https://huggingface.co/datasets/bond005/audioset-nonspeech | unclear, same reason |
| ESC-50 | 2,000 environmental clips | "Creative Commons Attribution Non-Commercial license", and the ESC-10 subset is CC BY | https://github.com/karolpiczak/ESC-50 | no, except ESC-10 |
| TAU Urban Acoustic Scenes 2019, MUSDB18 | city sounds, music | Zenodo license field "other-nc" | https://zenodo.org/records/2589280, https://zenodo.org/records/1117372 | no |
| BUT ReverbDB | real impulse responses and room noise from 9 rooms, 8.7 GB | "CC-BY 4.0" | https://speech.fit.vut.cz/software/but-speech-fit-reverb-database | yes |
| Arni | impulse responses of a room with variable acoustics, 50.9 GB | "cc-by-4.0" | https://zenodo.org/records/6985104 | yes |
| Motus and dEchorate | measured impulse responses, 63.6 GB and 83.9 GB | "cc-by-4.0" | https://zenodo.org/records/4923187, https://zenodo.org/records/4626590 | yes |
| DISCO noise | noise files, 2.2 GB | "cc-by-4.0" | https://zenodo.org/records/4019030 | yes |
| MIT impulse response survey | 271 real impulse responses | not found | https://mcdermottlab.mit.edu/Reverb/IR_Survey.html | unclear |
| pyroomacoustics | software that simulates rooms, so we can generate our own impulse responses | "MIT" | https://github.com/LCAV/pyroomacoustics | yes |

A cleared set for training is MUSAN for noise and music, the CC0 and CC-BY clips of FSD50K for more noise types, OpenSLR 26 and 28 and BUT ReverbDB for room echo, and our own simulated rooms. The total is about 46 GB.

## 4. Teacher models

No license in the table has a term about the text a model produces. OpenMDW-1.1 says so in words, "This agreement does not impose any restrictions or obligations with respect to any use, modification, or sharing of any outputs generated by using the Model Materials." The MOSEL authors state the common view for Whisper, "Whisper is released under the OS Apache 2.0 License which allows releasing the generated content under any license" (https://huggingface.co/datasets/FBK-MT/mosel). Paid services are different. OpenAI's terms of use forbid users to "Use Output to develop models that compete with OpenAI" (https://openai.com/policies/row-terms-of-use/), and those terms cover OpenAI's services and not the open Whisper weights.

| Model | License as stated | Languages we need | Limit on training with its output | Source | Safe for us |
|---|---|---|---|---|---|
| OpenAI Whisper large-v3 | "apache-2.0" on the hub, "MIT" in the code repository | English, Russian, Hebrew | none | https://huggingface.co/openai/whisper-large-v3, https://github.com/openai/whisper/blob/main/LICENSE | yes |
| OpenAI Whisper large-v3-turbo | "mit" | English, Russian, Hebrew | none | https://huggingface.co/openai/whisper-large-v3-turbo | yes |
| NVIDIA Canary-1b-v2 | "cc-by-4.0", "ready for commercial/non-commercial use" | English, Russian, no Hebrew | none | https://huggingface.co/nvidia/canary-1b-v2 | yes |
| NVIDIA Canary-Qwen-2.5B | "cc-by-4.0" | English only | none | https://huggingface.co/nvidia/canary-qwen-2.5b | yes |
| Qwen3-ASR-1.7B | "apache-2.0" | English, Russian, no Hebrew in the list of 30 languages | none | https://huggingface.co/Qwen/Qwen3-ASR-1.7B | yes |
| IBM Granite Speech (3.3, 4.0, 4.1, 5.0) | "apache-2.0" | English, and the 5.0 card lists no Russian and no Hebrew | none | https://huggingface.co/ibm-granite/granite-speech-5.0-2b | yes |
| Cohere Transcribe 03-2026 | "apache-2.0" | English, no Russian, no Hebrew among 14 languages | none, access needs a shared contact detail | https://huggingface.co/CohereLabs/cohere-transcribe-03-2026 | yes |
| Sber GigaAM v2 and v3 | "MIT" since December 2024 | Russian only, v3 has variants that write punctuation | none | https://huggingface.co/ai-sage/GigaAM-v3, https://github.com/salute-developers/GigaAM | yes, see question 3 |
| Sber GigaAM Multilingual | "mit" | Russian and more than 70 languages | none | https://huggingface.co/ai-sage/GigaAM-Multilingual | yes |
| ivrit.ai Whisper large-v3 and large-v3-turbo | "apache-2.0" | Hebrew | none | https://huggingface.co/ivrit-ai/whisper-large-v3-turbo | yes |
| Mistral Voxtral Mini 3B, Small 24B, Mini 4B Realtime | "apache-2.0" | English, and Russian in the Realtime model, no Hebrew listed | none for the open weights, the terms of Mistral's paid service were not read | https://huggingface.co/mistralai/Voxtral-Mini-4B-Realtime-2602 | yes |
| Kyutai STT (1B English and French, 2.6B English) | "cc-by-4.0" | English | none | https://huggingface.co/kyutai/stt-2.6b-en | yes |
| Moondream Parakeet Ultra | "cc-by-4.0", "same as the original" | English, Russian, no Hebrew | none | https://huggingface.co/moondream/parakeet-ultra | yes |
| NVIDIA Nemotron 3.5 Transcribe | "openmdw-1.1" | English, Russian and Hebrew among 40 languages | none, stated in the license | https://huggingface.co/nvidia/NVIDIA-Nemotron-3.5-Transcribe-30B-A4B | yes |

For Hebrew labels the candidates are the ivrit.ai Whisper models, Whisper large-v3 and Nemotron 3.5 Transcribe. For Russian labels the candidates are GigaAM v3, Canary-1b-v2, Qwen3-ASR, Whisper and Nemotron 3.5 Transcribe.

## 5. Practical legal consensus

Whether a share-alike or non-commercial dataset license binds a trained model is not settled, and careful open projects avoid the question by leaving such data out. Creative Commons says its licenses apply only where copyright permission is needed, so a developer who can rely on a copyright exception does not have to follow the license terms (https://creativecommons.org/faq/ and https://creativecommons.org/2023/08/18/understanding-cc-licenses-and-generative-ai/). Creative Commons also publishes a conservative guide for developers who want to follow the licenses anyway (https://creativecommons.org/using-cc-licensed-works-for-ai-training-2/). In the guide, a model that is based on ShareAlike content and shared publicly should carry the same license. NonCommercial content should be used only when "all stages, from copying the data during training to sharing the trained model" are not for commercial gain, and NoDerivatives content should not be used as training data. Open projects that want a permissive model follow the conservative guide in practice. For example, the ESPnet team trained a "low-restriction" OWSM model only on AMI, Common Voice, FLEURS, KsponSpeech, LibriSpeech, Multilingual LibriSpeech and VCTK (https://www.wavlab.org/activities/2024/owsm/), and the Loquacious Set combines only CC0 and CC BY sources so that it serves "research and commercial use" (https://huggingface.co/datasets/speechbrain/LoquaciousSet). NVIDIA keeps CC BY-SA 4.0 on the labels it derived from People's Speech in Granary-v2 and releases its other labels under OpenMDW-1.1. Practice is not uniform, because NVIDIA also released CC BY 4.0 Russian models that were trained on Golos. For our plan the safe rule is to train only on public domain, CC0, CC BY, Apache-2.0 and MIT data, and to use share-alike and non-commercial data only for testing. Copyright licenses do not cover privacy law, and Creative Commons says so in the same FAQ.

A CC BY 4.0 model that is derived from another CC BY 4.0 model must carry the notices that Section 3(a)(1) of the license lists (https://creativecommons.org/licenses/by/4.0/legalcode.en). We must keep the identification of the creators, the copyright notice, the notice that refers to the license, the notice that refers to the disclaimer of warranties, and a link to the original material, as far as the licensor supplied them. We must also say that we modified the material and keep the note of earlier modifications, and we must say that the material is under CC BY 4.0 with a link to the license. Section 3(a)(2) lets us do so "in any reasonable manner", e.g., with a link to a page that holds the information. Section 3(a)(4) says our own license must not stop recipients from complying with CC BY 4.0, and Section 2(a)(6) says we must not imply that NVIDIA or Moondream endorse us. Our notice should therefore name NVIDIA as the creator of parakeet-tdt-0.6b-v3 and Moondream as the creator of Parakeet Ultra, link both model pages, state that both are under CC BY 4.0, and state that Moondream post-trained NVIDIA's model and that we trained Moondream's model further. Moondream's card is a working example, because it says "A post-trained version of parakeet-tdt-0.6b-v3" and "License is CC-BY-4.0, same as the original" (https://huggingface.co/moondream/parakeet-ultra). The notice belongs in the model card, in the app's third-party license file, and next to any converted weights. For training data, Creative Commons says attribution "could be a simple link to the source of the dataset used to train the model", so the model card should also list each CC BY dataset with its creator and a link.

## Recommended training pool, made only of "yes" sets

### English

| Set | Hours | Download size | Why |
|---|---|---|---|
| Common Voice 27.0, validated | 2,827 | 95.0 GB | accents and consumer microphones, text with punctuation |
| VoxPopuli, English transcribed | 543 | 98.8 GB | formal speech, text with punctuation |
| LibriSpeech with the LibriSpeech-PC text | 960 | 61.4 GB | clean read speech with punctuation and capitals |
| LibriHeavy, medium | 5,042 | 321 GB of audio and 49 GB of manifests | read speech with original punctuation and capitals |
| People's Speech, `clean` | at least 8,593 | 398.6 GB | spontaneous and public speech, noisy text |
| AMI, headset and far-field | 100 | 29.0 GB | meetings |
| Europarl-ASR | 1,300 | not found | parliament debates, some hand-revised verbatim text |
| NOTSOFAR-1, recorded meetings | about 30 | not found | far-field meetings |
| VCTK | 82 | 10.9 GB | accents |

The core pool has about 19,500 hours and about 1.06 TB, plus the two sets whose size I did not find. Larger additions with the same clearance are the YODAS English shards en000 to en005 (29,155 hours, at most 3 TB), LibriHeavy large (50,794 hours, 3.05 TB), People's Speech `dirty` (1.5 TB) and YODAS-Granary English (11.3 TB with machine labels).

### Russian

| Set | Hours | Download size | Why |
|---|---|---|---|
| Common Voice 27.0, validated | 257 | 7.1 GB | read sentences, many voices |
| Russian LibriSpeech | 98 | 9.1 GB | read audiobooks |
| SOVA RuDevices | 101 | 10.4 GB | live speech on devices, human text |
| SOVA RuAudiobooksDevices | 298 | 30.2 GB | read speech on devices, human text |
| YODAS-Granary, Russian | about 20,000 by my estimate | 2.3 TB | wide range of real speech, machine labels with punctuation |

The human-labelled part has 754 hours and 56.8 GB. With YODAS-Granary the pool has about 20,750 hours and about 2.36 TB. For new teacher labels with GigaAM v3, the raw YODAS Russian shards hold 39,622 hours in nine shards of at most 500 GB each. Golos (1,240 hours), the Dusha crowd part (255.7 hours) and the Shkolkovo webinars (2,208 hours) would join the pool only after the open questions below are answered.

### Hebrew

| Set | Hours | Download size | Why |
|---|---|---|---|
| ivrit.ai crowd-transcribe-v5 | about 300 | 20.0 GB | the only large set with human transcripts of natural speech |
| ivrit.ai crowd-recital, Whisper training form | about 50 | 2.4 GB | read speech on consumer devices |
| ivrit.ai knesset-plenums, Whisper training form | about 4,700 | 365.1 GB | formal speech, protocol text |
| ivrit.ai knesset-committees | about 7,886 above the quality score | 692.4 GB | discussions, protocol text |
| HebDB | about 2,500 | 891.2 GB | podcasts, machine labels |
| Common Voice 27.0, validated | 5 | 0.2 GB | read sentences |
| YODAS, Hebrew | 161 | about 16 GB by my estimate | YouTube |

The Hebrew pool has about 15,600 hours and about 1.99 TB. The ivrit.ai audio-v2 collection adds more than 20,000 hours with machine transcripts in 342 GB (Opus audio plus transcripts). The Parakeet base model lists no Hebrew, so the Hebrew work also needs new output symbols, which is outside the scope of these notes.

### Duties that come with the pool

- The model card needs a training data section that names each dataset, its creator, its license and a link. The CC BY sets, the ivrit.ai sets and Golos-style licenses all ask for attribution, and CC0 and public domain sets do not.
- The ivrit.ai data must not be redistributed for other purposes, and it must not be used to imitate the speakers.
- The Mozilla Data Collective terms forbid attempts to identify speakers and forbid hosting the data elsewhere beyond what CC0 allows.

## Open questions for a human

1. Golos and Dusha. Decide whether to ask Sber for a written statement that a model trained on Golos may be released under CC BY 4.0, or to leave both sets out. The license is share-alike and the question is not answered by its text.
2. Sanctions. Confirm that using openly published Sber material (GigaAM under MIT, and Golos if it is cleared) raises no sanctions problem for us.
3. ivrit.ai. Confirm by email that a CC BY 4.0 model shipped in a commercial app is within "training AI models", that testing on eval-d1 is covered under v1, and which license version applies to each dataset. Ask for the attribution wording they prefer.
4. Mozilla Data Collective. Read the sentence on "model outputs" in Appendix 1 of the terms and decide whether it requires us to tell users that transcripts are machine-generated.
5. YODAS. Accept or reject attribution at the level of the dataset, because the released files do not let us credit each uploader. The same decision covers YODAS-Granary, YO-CPT-ru and Emilia-YODAS.
6. People's Speech. MLCommons says the `clean` and `dirty` subsets are CC-BY, and NVIDIA still put CC BY-SA 4.0 on the labels it derived from `clean`. Check the per-item licenses before we train on it.
7. SOVA. Ask where the RuAudiobooksDevices recordings came from. Keep RuYoutube out unless SOVA shows it holds the rights.
8. Shkolkovo webinars. Confirm that ZeroAgency published the recordings with Shkolkovo's permission.
9. HebDB. Check in the paper how the lab cleared the six podcast sources.
10. Basis Conversations 1500. Request access and read "basis-data-license-1.0". The set has spontaneous calls in English, Russian and Hebrew.
11. DEMAND. The Zenodo license field and the description disagree, and DEMAND is also inside the DNS Challenge noise.
12. FSD50K. Decide whether the sentence that asks commercial users to contact the authors needs an answer when we use only the CC0 and CC-BY clips.
13. Privacy law. Voice recordings are personal data in many countries, and none of the copyright licenses covers privacy.

## What I did not check

- The TED-LIUM 3 page at LIUM refused my read, so its license comes from a search result and from a hub tag. The corpus is gone from OpenSLR and the reason is unknown to me.
- The licence of the Singapore National Speech Corpus was not read at IMDA.
- The license texts of Svarah, Basis Conversations 1500 and ivrit-ai/saspeech were not readable.
- The license lists inside the MUSAN archive and the terms of the three databases behind the real impulse responses in OpenSLR 28 were not read.
- The MIT impulse response survey page states no license.
- People's Speech hours per subset are not on the card. The Russian and English hours of YODAS-Granary are my estimate from the stated size.
- Download sizes for Europarl-ASR, the recorded part of NOTSOFAR-1, Earnings-21 and Earnings-22 were not found. The size of the Hebrew YODAS shard is my estimate from the hours.
- The hours of GigaSpeech, SPGISpeech and TED-LIUM 3 are from memory of their papers.
- For LibriSpeech, Multilingual LibriSpeech, Common Voice, Golos, Russian LibriSpeech, SOVA and Open STT, the description of the transcript style comes from my knowledge of the sets and was not read from a card today.
- The Hindi hours of IndicVoices and Shrutilipi, and the Russian and Hebrew coverage of CS-FLEURS, were not read.
- The gating text of Cohere Transcribe and the terms of Mistral's paid transcription service were not read.
- I did not analyse the European Union rules on text and data mining or the AI Act.
- The Mozilla Data Collective page for a single dataset did not load without an account, so the license acceptance step itself was not seen.
