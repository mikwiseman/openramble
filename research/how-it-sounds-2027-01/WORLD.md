# What the world has for hearing how something was said

1 January 2027. Web reading, licences quoted from the publishers. Not legal advice.

**We found nobody who hands this to an AI together with a dictation, and the cloud hears it badly.** Hardly any open tool may simply be put into Ramble: the good ones forbid selling, the free ones were never tested on ordinary people. So we measure the sound and the face ourselves, and write a short note.

## Three ideas worth taking

1. **Compare a person with themselves.** A low voice or a cheap microphone moves the same numbers as a mood does. The difference from the person's own usual removes both.
2. **Write it down for the AI.** When words and tone disagree, six audio models followed the words [78% of the time](https://arxiv.org/abs/2610.25599). Models read a note far better than they hear.
3. **Let the camera find the smile.** People hear acted joy in the voice [29% of the time and see it with the face 80%](https://pmc.ncbi.nlm.nih.gov/articles/PMC5955500/). On natural video with strangers the gain [shrinks a lot](https://arxiv.org/html/2403.02112), so this needs its own proof.

## Who does it already

| Product | What it says | Independent test, seven feelings, acted English ([VocalAffectBench](https://arxiv.org/html/2608.28932)) |
|---|---|---|
| [OpenAI realtime](https://openai.com/index/introducing-gpt-realtime/) | "can capture non-verbal cues (like laughs)" | 28% |
| [Gemini](https://aistudio.google.com/docs/models/gemini-3.8-live) | "Affective dialogue is removed from the API" (3.8 Live) | 44% (3.5 Flash) |
| [Hume](https://www.hume.ai/expression-measurement) | 600+ tags, whisper too | 38% |
| [Inworld](https://docs.inworld.ai/stt/voice-profiles) | voice style and emotion | 29% |
| [Wispr Flow](https://wisprflow.ai/features) | punctuation from "pauses and tone" | none found |
| [Siri](https://www.apple.com/newsroom/2026/06/apple-unveils-next-generation-of-apple-intelligence-siri-ai-and-more/) | nothing about tone | none |

All of them work in the cloud, Siri partly. On the device there is Google's [Expressive Captions](https://blog.google/products-and-platforms/platforms/android/google-android-expressive-captions/) for Android: captions in capitals when somebody is loud, and sighs and gasps. It is for people who watch, not for an AI.

## Voice: models and libraries

| Name | Licence | Size, languages | For us |
|---|---|---|---|
| [emotion2vec+](https://github.com/ddlBoJack/emotion2vec) | code of one part MIT, weights unclear | nine feelings, several languages | no: names feelings, failed our own test |
| [SenseVoice](https://huggingface.co/FunAudioLLM/SenseVoiceSmall) | code MIT, weights under their own terms | five languages, no Russian | no: its tags failed our own test |
| [audEERING dimensional](https://huggingface.co/audeering/wav2vec2-large-robust-12-ft-emotion-msp-dim) | CC BY-NC-SA | 661 MB, English | no: not for products |
| [openSMILE, eGeMAPS](https://github.com/audeering/opensmile) | research only | 88 numbers a take | no; the idea of few plain numbers is right |
| [Praat](https://github.com/praat/praat) | GPL 3 | any language | no |
| [SwiftF0](https://github.com/lars76/swift-f0) | MIT | 135 kB, pitch only | not needed: our C already finds pitch |
| [VesperASR](https://github.com/Xsysrith/VesperASR#whispers) | MIT heads | whisper for each word | not needed: our whisper mark works |
| [Apple's sound classes](https://developer.apple.com/documentation/soundanalysis) | part of macOS | 303 sounds, among them laughing and giggling | **to test**: laughing while talking is unproven |
| [Zencastr laughter](https://huggingface.co/zencastr/laughter-detection) | MIT | 90.7M numbers | too big, podcasts only |

## Face

| Name | Licence | Size | For us |
|---|---|---|---|
| [Apple Vision lip points](https://developer.apple.com/documentation/vision/detectfacelandmarksrequest) | part of macOS | 0 | **yes**: Ramble already uses it to read lips |
| [MediaPipe Face Landmarker](https://storage.googleapis.com/mediapipe-assets/Model%20Card%20Blendshape%20V2.pdf) | Apache 2.0 | 3.76 MB | the spare plan for Windows and Linux |
| [Apple's smile sign](https://developer.apple.com/documentation/coreimage/cidetectorsmile) | part of macOS | 0 | yes or no only |
| [OpenFace 3](https://github.com/CMU-MultiComp-Lab/OpenFace-3.0), [Py-Feat 2](https://huggingface.co/py-feat/face_multitask_v2), [LibreFace](https://github.com/ihp-lab/LibreFace) | research only | 100 to 167 MB | no |
| [EmotiEffLib](https://github.com/sb-ai-lab/EmotiEffLib) | Apache 2.0, taught on a set that forbids selling | 8 to 31 MB | no |

## Recordings

| Set | Licence | People, language | Used here |
|---|---|---|---|
| AVID (soft, normal, loud, very loud, measured level) | CC BY 4.0 | 50, English | teaches and decides, split by person |
| [Emozionalmente](https://openslr.org/161/) | CC BY 4.0 | 431 at home, Italian | the same |
| [ProsodyEmoji](https://huggingface.co/datasets/GiulioZh/ProsodyEmoji) | CC BY 4.0 | 124 at home, British English | the same |
| Common Voice | CC0 | English and Russian crowd | ordinary sentences |
| [AMI](https://groups.inf.ed.ac.uk/ami/download) | CC BY 4.0 | meetings with faces, English | ordinary faces |
| [CREMA-D](https://github.com/CheyneyComputerScience/CREMA-D) | ODbL, share-alike | 91 with faces, English | tests only |
| [EmoDB](https://audeering.github.io/datasets/datasets/emodb.html) | CC0 | 10, German | tests only |
| [RESD](https://huggingface.co/datasets/Aniemore/resd) | MIT | 20, Russian, no names of speakers | nothing: without names there is no usual |

Not used: MEAD and MSP (research only), VocalSound (share-alike, and only laughs without speech), ASVP-ESD (cut from films), Dusha and Golos.

**Missing in the world:** people who laugh while they speak into their own microphones, and Russian speech in many voices with a measured level. Two people agree only weakly on feelings in natural speech ([0.44 to 0.51](https://www.lab-msp.com/MSP/publications/Busso_2025.pdf), where 1 is full agreement), but 95 times in 100 on acted whispers. This is one more reason to name sounds and not feelings.
