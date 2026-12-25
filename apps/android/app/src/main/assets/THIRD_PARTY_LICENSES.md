# Third-party components

OpenRamble distributes or downloads the following third-party components.

## Speech-recognition models

### OpenRamble Voice v5.2, GGUF conversion

Fine-tuned by WaiWai, LLC from Moondream's Parakeet Ultra, a post-trained
version of NVIDIA's Parakeet TDT 0.6B v3, expanded to a 42-layer encoder with
in-encoder target-speaker conditioning (`TS-FastConformer`).
Weights are published under
[CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/) (CC BY 4.0
until 22 December 2026), because some of the training data below is share-alike.
We distribute model weights only and do not distribute or republish any
training audio, including Golos and Dusha audio.

- Published GGUF weights: https://huggingface.co/mikwiseman/openramble-voice-v5-gguf
- Base model: https://huggingface.co/moondream/parakeet-ultra (CC BY 4.0)
- Upstream model: https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3 (CC BY 4.0)
- Speaker encoder: WeSpeaker ResNet34-LM (CC BY 4.0)
- Transcript teachers: GigaAM-v4 (MIT), GigaAM-Multilingual-v2 (MIT), and
  Cohere Transcribe 2.0 (`CohereLabs/cohere-transcribe-2.0`, Apache 2.0)
- Pinned revision: `d3ba8890f6c36dd8a49a5481a740137e6cac33af`

Training data sources and licenses:

We cut the recordings into short pieces, mixed some of them with noise and
other voices, corrected some of the transcripts, and trained the weights on the
result. The datasets come as is, without warranties, and their creators do not
endorse OpenRamble.

- Golos (share-alike): Nikolay Karpov, Alexander Denisenko and Fedor Minkin,
  Salute Developers, https://github.com/salute-developers/golos/tree/master/golos,
  https://github.com/salute-developers/golos/blob/master/license/en_us.pdf
- Dusha (share-alike): Artem Sokolov, Fedor Minkin, Nikita Savushkin, Nikolay
  Karpov, Oleg Kutuzov and Vladimir Kondratenko, Salute Developers,
  https://github.com/salute-developers/golos/tree/master/dusha,
  https://github.com/salute-developers/golos/blob/master/license/en_us.pdf
- CHiME-6 (CC BY-SA 4.0): Jon Barker, Shinji Watanabe, Emmanuel Vincent, Jan
  Trmal and the CHiME-6 organizers, https://www.openslr.org/150/
- Other speech corpora: YODAS2 and YODAS-Granary (recordings published under
  CC BY 3.0, collected by ESPnet), Mozilla Common Voice 22 (CC0 1.0),
  LibriSpeech, Google FLEURS, AMI Meeting Corpus, NOTSOFAR-1, VOiCES, SOVA
  RuDevices and `thelarryproject/scotus` (all CC BY 4.0), Russian LibriSpeech
  OpenSLR 96 (US Public Domain), People's Speech (CC BY subset only), EgoCom
  (copyright Facebook, Inc. and its affiliates, license in
  https://github.com/facebookresearch/EgoCom-Dataset)
- Noise, music, and room corpora: OpenSLR 28 `pointsource_noises` and
  `simulated_rirs` (Apache 2.0), BUT ReverbDB (CC BY 4.0), RealMAN (CC BY 4.0),
  CHiME-3 background noise (CC BY 4.0), SONYC-UST (CC BY 4.0), FSD50K (CC0 and
  CC BY subset only), MUSAN (CC BY 4.0 speech, noise, and license-filtered
  music), and Free Music Archive (FMA, CC BY and CC0 vocal music subset only).

The desktop test used `Q8_0` (`openramble-voice-v5.2-Q8_0.gguf`,
1165703108 bytes). The mobile test used `Q4_plus_top8`
(`openramble-voice-v5.2-Q4_plus_top8.gguf`, 735786948 bytes).
Windows and Linux 0.58.0 offered the desktop model. The files remain
available on Hugging Face and GitHub Releases (`models-36073af6`).

### OpenRamble Voice v5, GGUF conversion

The default model on all platforms is Voice 5.1, labeled v5 in the file names.

Fine-tuned by WaiWai, LLC from Moondream's Parakeet Ultra, a post-trained
version of NVIDIA's Parakeet TDT 0.6B v3, with in-encoder target-speaker
conditioning (`TS-FastConformer`).
Weights are published under
[CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/) (CC BY 4.0
until 22 December 2026), because some of the training data below is share-alike.
We distribute model weights only and do not distribute or republish any
training audio, including Golos audio.

- Published GGUF weights: https://huggingface.co/mikwiseman/openramble-voice-v5-gguf
- Base model: https://huggingface.co/moondream/parakeet-ultra (CC BY 4.0)
- Upstream model: https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3 (CC BY 4.0)
- Speaker encoder: WeSpeaker ResNet34-LM (CC BY 4.0)
- Russian punctuation and casing teacher: GigaAM-v4 (MIT, used for Golos and SOVA transcripts)
- Pinned revision: `69945daa93523cc4b9fef3c1ef3be64fad6e7467`

Training data sources and licenses:

We cut the recordings into short pieces, mixed some of them with noise and
other voices, corrected some of the transcripts, and trained the weights on the
result. The datasets come as is, without warranties, and their creators do not
endorse OpenRamble.

- Golos (share-alike): Nikolay Karpov, Alexander Denisenko and Fedor Minkin,
  Salute Developers, https://github.com/salute-developers/golos/tree/master/golos,
  https://github.com/salute-developers/golos/blob/master/license/en_us.pdf
- CHiME-6 (CC BY-SA 4.0): Jon Barker, Shinji Watanabe, Emmanuel Vincent, Jan
  Trmal and the CHiME-6 organizers, https://www.openslr.org/150/
- Other speech corpora: YODAS2 and YODAS-Granary (recordings published under
  CC BY 3.0, collected by ESPnet), Mozilla Common Voice 22 (CC0 1.0),
  LibriSpeech, Google FLEURS, AMI Meeting Corpus, NOTSOFAR-1, VOiCES, SOVA
  RuDevices and `thelarryproject/scotus` (all CC BY 4.0), Russian LibriSpeech
  OpenSLR 96 (US Public Domain), EgoCom (copyright Facebook, Inc. and its
  affiliates, license in https://github.com/facebookresearch/EgoCom-Dataset)
- Noise and room corpora: OpenSLR 28 (Apache 2.0), BUT ReverbDB (CC BY 4.0),
  RealMAN (CC BY 4.0), CHiME-3 background noise (CC BY 4.0), SONYC-UST (CC BY 4.0), FSD50K
  (CC0 and CC BY subset only), and MUSAN (CC BY 4.0 speech, noise, and
  license-filtered music).

On macOS, Windows, and Linux OpenRamble uses the `Q8_0` quantization, one file
of `894238180` bytes (`openramble-voice-v5-Q8_0.gguf`). On iOS and Android
OpenRamble uses `Q4_plus_heads`, one file of `489487844` bytes
(`openramble-voice-v5-Q4_plus_heads.gguf`). Each file is verified against its
SHA-256 checksum. The app downloads from Hugging Face first and keeps a
byte-identical mirror in this repository's GitHub Releases (`models-2e016d73`)
as a fallback.

### OpenRamble Voice v4, GGUF conversion

Earlier versions of OpenRamble downloaded this model. An existing install keeps
using it until OpenRamble Voice v5 is downloaded and verified, and then removes it.

Fine-tuned by WaiWai, LLC fresh from Moondream's Parakeet Ultra, a post-trained
version of NVIDIA's Parakeet TDT 0.6B v3.
Licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).

- Published GGUF weights: https://huggingface.co/mikwiseman/openramble-voice-v4-gguf
- Base model: https://huggingface.co/moondream/parakeet-ultra
- Upstream model: https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3
- Pinned revision: `06d480a594c22ec6234c2b89b4ba62a7862016c7`

Changes from the base model: trained fresh from `moondream/parakeet-ultra`
(CC BY 4.0) exclusively on permissively licensed CC BY, CC0, Apache 2.0, and
US Public Domain corpora with no non-commercial or share-alike sources, then
converted to GGUF and quantized with `transcribe.cpp`.

- Speech corpora: LibriSpeech and LibriSpeech-PC (CC BY 4.0), AMI Meeting
  Corpus (CC BY 4.0), `thelarryproject/scotus` (`supremecourt.gov`, CC BY 4.0 /
  US Public Domain), YODAS and YODAS2 (CC BY 3.0 / 4.0), VoxPopuli (CC0 1.0,
  European Parliament, Greek transcripts generated with Apache-2.0
  `CohereLabs/cohere-transcribe-2.0`), Mozilla Common Voice 22 (CC0 1.0),
  Google FLEURS (CC BY 4.0), Russian LibriSpeech OpenSLR 96 (US Public Domain),
  and SOVA RuDevices (CC BY 4.0, human transcripts).
- Noise and room corpora: MUSAN speech, noise, and license-filtered music
  (CC BY 4.0 / Public Domain, excluding CC-BY-SA tracks), OpenSLR 28
  `pointsource_noises` and `simulated_rirs` (Apache 2.0), MIT Acoustical
  Reverberation Scene Statistics Survey RIRs (CC BY 4.0), and BUT ReverbDB
  (CC BY 4.0).

On macOS, iOS, Windows, Linux, and Android OpenRamble uses the unified Q4_K_M
quantization, one file of 486,280,128 bytes (Q8_0, one file of 740,363,200
bytes, is also published for CLI and server installs). Each is verified against
its SHA-256 checksum; the app downloads from Hugging Face first and keeps a
byte-identical mirror in this repository's GitHub Releases (`models-3240900a`)
as a fallback.

### OpenRamble Voice v3, GGUF conversion

Earlier versions of OpenRamble downloaded this model. An existing install keeps
using it until OpenRamble Voice v4 is downloaded and verified, and then removes it.

Fine-tuned by WaiWai, LLC from Moondream's Parakeet Ultra, a post-trained
version of NVIDIA's Parakeet TDT 0.6B v3.
Licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).

- Published GGUF weights: https://huggingface.co/mikwiseman/openramble-voice-v3-gguf
- Base model: https://huggingface.co/moondream/parakeet-ultra
- Upstream model: https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3
- Pinned revision: `9015ceba6c82d1963692cb0c86e3eed13a3c0592`

Changes from the base model: trained on expanded clean 25-language audio
(including 754 hours of verified Russian) and live-distilled for cleaner pauses
in noisy rooms, silence without invented words, noisy English and Russian
speech, and mixed Russian and English audio, then converted to GGUF and
quantized with `transcribe.cpp`. On macOS, iOS and Android OpenRamble used the Q4_K_M
quantization, one file of 486,280,128 bytes; on Windows and Linux it used Q8_0,
one file of 740,363,200 bytes. Each is verified against its SHA-256 checksum; the app downloads from Hugging
Face first and keeps a byte-identical mirror in this repository's GitHub
Releases (`models-ef6e64d5`) as a fallback.

### OpenRamble Voice v2, GGUF conversion

Earlier versions of OpenRamble downloaded this model. An existing install keeps
using it until OpenRamble Voice v3 is downloaded and verified, and then removes it.

Fine-tuned by WaiWai, LLC from Moondream's Parakeet Ultra, a post-trained
version of NVIDIA's Parakeet TDT 0.6B v3.
Licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).

- Base model: https://huggingface.co/moondream/parakeet-ultra
- Upstream model: https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3
- Pinned revision: `cbc45afb7bb55f53cbfe27cba0ae0f1a3f58b858`

Changes from the base model: trained for cleaner pauses in noisy rooms, silence
without invented words, Russian accuracy, and mixed Russian and English audio,
then converted to GGUF and quantized with `transcribe.cpp`. On macOS and iOS
OpenRamble used the Q4_K_M quantization, one file of 486,280,032 bytes; on
Windows and Linux it used Q8_0, one file of 740,363,104 bytes. Each is verified
against its SHA-256 checksum, and both are distributed as release assets of
this repository (`models-cbc45afb`).

### Parakeet Ultra, GGUF conversion

Earlier versions of OpenRamble downloaded this model. An existing install keeps
using it until OpenRamble Voice v2 is downloaded and verified, and then removes it.

Copyright Moondream. A post-trained version of NVIDIA's Parakeet TDT 0.6B v3.
Licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).

- Original model: https://huggingface.co/moondream/parakeet-ultra
- Based on: https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3
- Converted distribution:
  https://huggingface.co/handy-computer/parakeet-ultra-gguf
- Pinned revision: `a1539be1b849ea7463b88343e5277b373d0c4ea9`

Changes from the original: handy-computer converted the model to GGUF and
quantized it. On macOS OpenRamble used the Q4_K_M quantization, one file of
486,280,096 bytes; on Windows and Linux it used Q8_0, one file of 740,363,168
bytes. Each is verified against its SHA-256 checksum, and both are mirrored
byte for byte as release assets of this repository (`models-a1539be1`).

### Parakeet TDT 0.6B v3, GGUF conversion

Earlier versions of OpenRamble downloaded this model. An existing install keeps
using it until Parakeet Ultra is downloaded and verified, and then removes it.

Copyright NVIDIA. Licensed under
[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).

- Original model: https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3
- Converted distribution:
  https://huggingface.co/handy-computer/parakeet-tdt-0.6b-v3-gguf
- Pinned revision: `85ac09ea12fc4b1112fa76810059364bc6adc9de`

Changes from the original: handy-computer, the authors of transcribe.cpp,
converted the model to GGUF for transcribe.cpp. OpenRamble used the Q8_0
quantization: one file of 739,508,576 bytes, verified against its SHA-256
checksum. The same file is mirrored byte for byte as a release asset of this
repository (`models-85ac09ea`), which the app tries first.

Model weights are not stored in this repository or bundled in the application.
The user downloads them explicitly from the app.

## Speaker diarization models (optional)

### pyannote-segmentation-3.0 and WeSpeaker ResNet34-LM, CoreML conversion

Optional 14 MB on-device speaker identification bundle downloaded only when the
user clicks Download in the app.

- Converted distribution:
  https://huggingface.co/FluidInference/speaker-diarization-coreml
- Pinned revision: `7eab74f3463c736418d0eb10296261ae581146c9`
- `pyannote_segmentation.mlmodelc`: based on `pyannote/segmentation-3.0`
  (Copyright CNRS, MIT License).
- `wespeaker_v2.mlmodelc`: based on WeSpeaker ResNet34-LM / `pyannote/wespeaker-voxceleb-resnet34-LM`
  (CC BY 4.0).

All 10 model files are verified against their pinned SHA-256 checksums before
installation.

## Libraries bundled with the application

| Component | Version | License | Purpose |
|---|---|---|---|
| [Sparkle](https://sparkle-project.org) | 2.9.4 | MIT | Application updates |

The dependency is pinned immutably:

- Sparkle: `b6496a74a087257ef5e6da1c5b29a447a60f5bd7`

The connection between a person's own devices uses these Rust crates
(`core/ramble-sync` and `apps/desktop/src-tauri`):

| Component | Version | License | Purpose |
|---|---|---|---|
| [x25519-dalek](https://github.com/dalek-cryptography/curve25519-dalek), curve25519-dalek | 2.0.1, 4.1.3 | BSD 3-Clause | Agreeing on a key |
| [subtle](https://github.com/dalek-cryptography/subtle) | 2.6.1 | BSD 3-Clause | Comparing keys in constant time |
| [RustCrypto](https://github.com/RustCrypto): chacha20poly1305, hkdf, hmac, sha2 | 0.10.1, 0.12.4, 0.12.1, 0.10.9 | MIT or Apache 2.0 | Sealing what is sent |
| [getrandom](https://github.com/rust-random/getrandom) | see `Cargo.lock` | MIT or Apache 2.0 | Random keys |
| [mdns-sd](https://github.com/keepsimple1/mdns-sd) | 0.23.1 | MIT or Apache 2.0 | Finding the devices on Windows and Linux |

x25519-dalek: Copyright (c) 2017-2021 isis agora lovecruft; Copyright (c)
2019-2021 DebugSteven. curve25519-dalek: Copyright (c) 2016-2021 isis agora
lovecruft; Copyright (c) 2016-2021 Henry de Valence; portions Copyright (c) 2012
The Go Authors. subtle: Copyright (c) 2016-2017 Isis Agora Lovecruft, Henry de
Valence; Copyright (c) 2016-2024 Isis Agora Lovecruft. All rights reserved. Each
of them comes under these terms:

> Redistribution and use in source and binary forms, with or without
> modification, are permitted provided that the following conditions are
> met:
>
> 1. Redistributions of source code must retain the above copyright
> notice, this list of conditions and the following disclaimer.
>
> 2. Redistributions in binary form must reproduce the above copyright
> notice, this list of conditions and the following disclaimer in the
> documentation and/or other materials provided with the distribution.
>
> 3. Neither the name of the copyright holder nor the names of its
> contributors may be used to endorse or promote products derived from
> this software without specific prior written permission.
>
> THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS
> IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED
> TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A
> PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
> HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
> SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED
> TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
> PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF
> LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING
> NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
> SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

The sound inside a recording's page (**Make a page** on Windows and Linux) is
packed with [Opus](https://opus-codec.org) 1.6.1, built by the crates `opus` 0.4.0
(MIT or Apache 2.0) and `opusic-sys` 0.7.9 (BSD 3-Clause). Opus: Copyright
2001-2023 Xiph.Org, Skype Limited, Octasic, Jean-Marc Valin, Timothy B.
Terriberry, CSIRO, Gregory Maxwell, Mark Borgerding, Erik de Castro Lopo,
Mozilla, Amazon. It comes under the same three conditions and the same
disclaimer as above, where the names that may not be used are those of Internet
Society, IETF or IETF Trust, and of its contributors. It is subject to the
royalty-free patent licences listed at <https://opus-codec.org/license/>.

Windows and Linux open the microphone with
[cpal](https://github.com/RustAudio/cpal) 0.18.2 (Apache 2.0). On Linux it asks
the sound server, PulseAudio or PipeWire, for the microphone the person chose,
and brings these crates for it:

| Component | Version | License | Purpose |
|---|---|---|---|
| [pulseaudio](https://github.com/colinmarc/pulseaudio-rs) | 0.3.2 | MIT | Talking to the sound server |
| [futures](https://github.com/rust-lang/futures-rs) | 0.3.34 | MIT or Apache 2.0 | Waiting for its answers |
| [enum-primitive-derive](https://gitlab.com/cardoe/enum-primitive-derive) | 0.3.0 | MIT | Reading the numbers in its messages; runs while Ramble is built |

pulseaudio: Copyright 2023 Colin Marc <hi@colinmarc.com>.
enum-primitive-derive: Copyright (c) 2017 Doug Goldstein <cardoe@cardoe.com>.
Each of them comes under these terms:

> Permission is hereby granted, free of charge, to any person obtaining a copy
> of this software and associated documentation files (the "Software"), to deal
> in the Software without restriction, including without limitation the rights
> to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
> copies of the Software, and to permit persons to whom the Software is
> furnished to do so, subject to the following conditions:
>
> The above copyright notice and this permission notice shall be included in all
> copies or substantial portions of the Software.
>
> THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
> IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
> FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
> AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
> LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
> OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
> SOFTWARE.

All platforms (Apple silicon Macs on Metal, Intel Macs, iPhone, Windows, Linux
and the Linux server) recognize speech with OpenRamble's own engine in
`engine/`. It follows transcribe.cpp and ggml closely in the places
`engine/NOTICE.md` lists, and that file carries both MIT notices.

The DMG includes the complete license texts as `ore-NOTICE.txt` and
`Sparkle-LICENSE.txt`.

The CC BY 4.0 text for the base models is included as
`Parakeet-CC-BY-4.0.txt`.

The Mac app's second recognizer for English, a trial that is off until a person
puts its file there, runs on transcribe.cpp, built from its source with the
patches in `Packages/CohereEar/patches` by `scripts/build-cohere-ear.sh`. Only
its model of Cohere Transcribe 2.0 is in the app, for Apple silicon. An app
built without that script has none of it.

| Component | Version | License | Purpose |
|---|---|---|---|
| [transcribe.cpp](https://github.com/handy-computer/transcribe.cpp) | 0.6.0, `fcdf11ce393741db1bf7a84c9d3b6d74c6684866` | MIT | Reading the clip |
| [ggml](https://github.com/ggml-org/ggml), as transcribe.cpp carries it | 1.1.0, `2ca32666e16586ff4e8008b8c92f2e534b8e4f51` | MIT | Computing on the graphics processor |

transcribe.cpp: Copyright (c) 2026 The transcribe.cpp authors. ggml: Copyright
(c) 2023-2026 The ggml authors. In ggml, the matrix products of tinyBLAS:
Copyright 2024 Mozilla Foundation, and YaRN: Copyright (c) 2023 Jeffrey Quesnelle
and Bowen Peng. In transcribe.cpp, the Unicode helpers come from llama.cpp:
Copyright (c) 2023-2026 The ggml authors, and the segments of speech from Silero
VAD: Copyright (c) 2020-present Silero Team. Each of them comes under the MIT
terms printed above. The exponential and the logarithms that place the words
follow [SLEEF](https://github.com/shibatch/sleef), Copyright Naoki Shibata and
contributors, Boost Software License 1.0.

The recognizer's weights are Cohere Transcribe 2.0
([`CohereLabs/cohere-transcribe-2.0`](https://huggingface.co/CohereLabs/cohere-transcribe-2.0),
Apache 2.0), converted to GGUF and packed to 3 or 8 bits. They are neither in
the app nor downloaded by it.

## Data bundled with the applications

| Component | Version | License | Purpose |
|---|---|---|---|
| [eyo-kernel](https://github.com/hcodes/eyo-kernel) safe dictionary | 4.1.3 | MIT | Writing ё back in Russian words that are never spelled with е |

Copyright (c) 2026 Denis Seleznev. Every app carries the dictionary's
`safe.txt`, unchanged, as `yo-safe.txt`
(`Packages/DictationCore/Sources/DictationCore/Resources/`); the Mac and iPhone
apps read it from the DictationCore resources and the Windows, Linux and
Android apps embed the same file through `core/ramble-text`. The license text
travels with it in `YO-ATTRIBUTION.md` and is kept as
`licenses/eyo-kernel-MIT.txt`.

`ru-words.bloom`, beside it, says which words are ordinary Russian, so that a
taught Latin name never replaces one. It holds hashed word stems and no text:
`scripts/build_ru_words.py` makes it from the word counts of the Russian parts
of YODAS (CC BY 3.0), Common Voice 22 (CC0 1.0), Google FLEURS (CC BY 4.0) and
Russian LibriSpeech, OpenSLR 96 (US Public Domain).

`spelling.bin` (`Packages/LocalASR/Sources/LocalASR/Resources/`) says how often
people type a word in Russian texts, so that the engine writes "digital" and not
"диджитал", but "деплой" and not "deploy". Every app carries it. It holds hashed
words with one number each and no text. `scripts/build_spelling.py` makes it from
word counts of three sources:

- [Habr Q&A](https://huggingface.co/datasets/its5Q/habr_qna), technical questions
  and answers, CC0 1.0;
- a part of the Russian web pages of
  [FineWeb-2](https://huggingface.co/datasets/HuggingFaceFW/fineweb-2),
  Open Data Commons Attribution License (ODC-By) 1.0. This product contains
  information from FineWeb-2, which is made available under the
  [ODC Attribution License](https://opendatacommons.org/licenses/by/1-0/);
- the English word lists of [SCOWL](http://wordlist.aspell.net/) up to size 50, as
  [wordlist-english](https://www.npmjs.com/package/wordlist-english) 1.2.1 packs
  them. Its notice is at the end of this file.

`en-words.bloom`, beside it, does the same for English, so that an ordinary
English word is never taken for a taught name. It holds hashes and no text:
`scripts/build_en_words.py` makes it from SCOWL (Spell Checker Oriented Word
Lists), sizes 10 to 50, Copyright 2000-2011 by Kevin Atkinson, used and
distributed under the notice that travels with it in `EN-WORDS-ATTRIBUTION.txt`.

`en-search-words.bloom` is the short list of the same kind, for the search: what
is most likely an ordinary word is no name that was written down wrong. It holds
hashes too: `scripts/build_en_search_words.py` makes it from the two smallest
sizes of [SCOWL](http://wordlist.aspell.net) 2020.12.07:

> Copyright 2000-2011 by Kevin Atkinson
>
> Permission to use, copy, modify, distribute and sell these word lists, the
> associated scripts, the output created from the scripts, and its
> documentation for any purpose is hereby granted without fee, provided that
> the above copyright notice appears in all copies and that both that copyright
> notice and this permission notice appear in supporting documentation. Kevin
> Atkinson makes no representations about the suitability of this array for any
> purpose. It is provided "as is" without express or implied warranty.

The Mac, Windows and Linux apps carry two sounds of 13 seconds, a café with a
person talking in it (`apps/desktop/src-tauri/sounds`, and the same in AAC in
`apps/macos/OpenRamble/Resources`), to show what a taught voice is
good for. Each was cut and mixed from:

- the recording PCAFETER of the [DEMAND](https://zenodo.org/records/1227121)
  corpus by Joachim Thiemann, Nobutaka Ito and Emmanuel Vincent, CC BY 4.0;
- in `cafe-en`, chapter 1 of
  [Alice's Adventures in Wonderland](https://archive.org/details/alice_in_wonderland_librivox)
  read for LibriVox, public domain;
- in `cafe-ru`, [Конёк-Горбунок](https://archive.org/details/konekgorbunok_1603_librivox)
  read by Mark Chulsky for LibriVox, public domain.

Windows and Linux also carry the noise of the game "Reed aloud": six loops of 24
to 45 seconds (`game-*.opus` in the same folder), cut, mixed down to one channel
and brought to one loudness by `scripts/voices-sounds.sh`:

- `game-radio`, [New Again](https://archive.org/details/josh-woodward-sandcastles)
  by Josh Woodward, [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/);
- `game-cafe`, a restaurant recorded by felix.blume,
  [Freesound 422097](https://freesound.org/people/felix.blume/sounds/422097/), CC0;
- `game-talk-en`, [The Importance of Being Earnest](https://archive.org/details/importanceofbeingearnest_1311_librivox)
  read for LibriVox, public domain;
- `game-talk-ru`, [a comedy by Anton Chekhov](https://archive.org/details/predlozhenie_1404_librivox)
  read for LibriVox, public domain;
- `game-band`, [The Gladiator](https://archive.org/details/TheGladiator) played by
  the United States Marine Band in 2006, public domain;
- `game-goose`, geese recorded by mycompasstv,
  [Freesound 583856](https://freesound.org/people/mycompasstv/sounds/583856/), CC0.

## Fonts bundled with the applications

| Component | Version | License | Purpose |
|---|---|---|---|
| [Onest](https://github.com/googlefonts/onest) | Variable and static | SIL Open Font License 1.1 | Interface typeface |

Copyright 2021 The Onest Project Authors. The Apple apps and extensions use
the variable font. Android uses static TrueType faces. Windows and Linux use
WOFF2. The Onest license ships as `Onest-OFL.txt`.

## Not covered by the source license

The OpenRamble name and application icon are not covered by the source-code
license.

## Notice of the SCOWL word lists

```
The collective work is Copyright 2000-2016 by Kevin Atkinson as well
as any of the copyrights mentioned below:

  Copyright 2000-2016 by Kevin Atkinson

  Permission to use, copy, modify, distribute and sell these word
  lists, the associated scripts, the output created from the scripts,
  and its documentation for any purpose is hereby granted without fee,
  provided that the above copyright notice appears in all copies and
  that both that copyright notice and this permission notice appear in
  supporting documentation. Kevin Atkinson makes no representations
  about the suitability of this array for any purpose. It is provided
  "as is" without express or implied warranty.

Alan Beale <biljir@pobox.com> also deserves special credit as he has,
in addition to providing the 12Dicts package and being a major
contributor to the ENABLE word list, given me an incredible amount of
feedback and created a number of special lists (those found in the
Supplement) in order to help improve the overall quality of SCOWL.

The 10 level includes the 1000 most common English words (according to
the Moby (TM) Words II [MWords] package), a subset of the 1000 most
common words on the Internet (again, according to Moby Words II), and
frequently class 16 from Brian Kelk's "UK English Wordlist
with Frequency Classification".

The MWords package was explicitly placed in the public domain:

    The Moby lexicon project is complete and has
    been place into the public domain. Use, sell,
    rework, excerpt and use in any way on any platform.

    Placing this material on internal or public servers is
    also encouraged. The compiler is not aware of any
    export restrictions so freely distribute world-wide.

    You can verify the public domain status by contacting

    Grady Ward
    3449 Martha Ct.
    Arcata, CA  95521-4884

    grady@netcom.com
    grady@northcoast.com

The "UK English Wordlist With Frequency Classification" is also in the
Public Domain:

  Date: Sat, 08 Jul 2000 20:27:21 +0100
  From: Brian Kelk <Brian.Kelk@cl.cam.ac.uk>

  > I was wondering what the copyright status of your "UK English
  > Wordlist With Frequency Classification" word list as it seems to
  > be lacking any copyright notice.

  There were many many sources in total, but any text marked
  "copyright" was avoided. Locally-written documentation was one
  source. An earlier version of the list resided in a filespace called
  PUBLIC on the University mainframe, because it was considered public
  domain.

  Date: Tue, 11 Jul 2000 19:31:34 +0100

  > So are you saying your word list is also in the public domain?

  That is the intention.

The 20 level includes frequency classes 7-15 from Brian's word list.

The 35 level includes frequency classes 2-6 and words appearing in at
least 11 of 12 dictionaries as indicated in the 12Dicts package.  All
words from the 12Dicts package have had likely inflections added via
my inflection database.

The 12Dicts package and Supplement is in the Public Domain.

The WordNet database, which was used in the creation of the
Inflections database, is under the following copyright:

  This software and database is being provided to you, the LICENSEE,
  by Princeton University under the following license.  By obtaining,
  using and/or copying this software and database, you agree that you
  have read, understood, and will comply with these terms and
  conditions.:

  Permission to use, copy, modify and distribute this software and
  database and its documentation for any purpose and without fee or
  royalty is hereby granted, provided that you agree to comply with
  the following copyright notice and statements, including the
  disclaimer, and that the same appear on ALL copies of the software,
  database and documentation, including modifications that you make
  for internal use or for distribution.

  WordNet 1.6 Copyright 1997 by Princeton University.  All rights
  reserved.

  THIS SOFTWARE AND DATABASE IS PROVIDED "AS IS" AND PRINCETON
  UNIVERSITY MAKES NO REPRESENTATIONS OR WARRANTIES, EXPRESS OR
  IMPLIED.  BY WAY OF EXAMPLE, BUT NOT LIMITATION, PRINCETON
  UNIVERSITY MAKES NO REPRESENTATIONS OR WARRANTIES OF MERCHANT-
  ABILITY OR FITNESS FOR ANY PARTICULAR PURPOSE OR THAT THE USE OF THE
  LICENSED SOFTWARE, DATABASE OR DOCUMENTATION WILL NOT INFRINGE ANY
  THIRD PARTY PATENTS, COPYRIGHTS, TRADEMARKS OR OTHER RIGHTS.

  The name of Princeton University or Princeton may not be used in
  advertising or publicity pertaining to distribution of the software
  and/or database.  Title to copyright in this software, database and
  any associated documentation shall at all times remain with
  Princeton University and LICENSEE agrees to preserve same.

The 40 level includes words from Alan's 3esl list found in version 4.0
of his 12dicts package.  Like his other stuff the 3esl list is also in the
public domain.

The 50 level includes Brian's frequency class 1, words appearing
in at least 5 of 12 of the dictionaries as indicated in the 12Dicts
package, and uppercase words in at least 4 of the previous 12
dictionaries.  A decent number of proper names is also included: The
top 1000 male, female, and Last names from the 1990 Census report; a
list of names sent to me by Alan Beale; and a few names that I added
myself.  Finally a small list of abbreviations not commonly found in
other word lists is included.

The name files form the Census report is a government document which I
don't think can be copyrighted.

The file special-jargon.50 uses common.lst and word.lst from the
"Unofficial Jargon File Word Lists" which is derived from "The Jargon
File".  All of which is in the Public Domain.  This file also contain
a few extra UNIX terms which are found in the file "unix-terms" in the
special/ directory.

The 55 level includes words from Alan's 2of4brif list found in version
4.0 of his 12dicts package.  Like his other stuff the 2of4brif is also
in the public domain.

The 60 level includes all words appearing in at least 2 of the 12
dictionaries as indicated by the 12Dicts package.

The 70 level includes Brian's frequency class 0 and the 74,550 common
dictionary words from the MWords package.  The common dictionary words,
like those from the 12Dicts package, have had all likely inflections
added.  The 70 level also included the 5desk list from version 4.0 of
the 12Dics package which is in the public domain.

The 80 level includes the ENABLE word list, all the lists in the
ENABLE supplement package (except for ABLE), the "UK Advanced Cryptics
Dictionary" (UKACD), the list of signature words from the YAWL package,
and the 10,196 places list from the MWords package.

The ENABLE package, mainted by M\Cooper <thegrendel@theriver.com>,
is in the Public Domain:

  The ENABLE master word list, WORD.LST, is herewith formally released
  into the Public Domain. Anyone is free to use it or distribute it in
  any manner they see fit. No fee or registration is required for its
  use nor are "contributions" solicited (if you feel you absolutely
  must contribute something for your own peace of mind, the authors of
  the ENABLE list ask that you make a donation on their behalf to your
  favorite charity). This word list is our gift to the Scrabble
  community, as an alternate to "official" word lists. Game designers
  may feel free to incorporate the WORD.LST into their games. Please
  mention the source and credit us as originators of the list. Note
  that if you, as a game designer, use the WORD.LST in your product,
  you may still copyright and protect your product, but you may *not*
  legally copyright or in any way restrict redistribution of the
  WORD.LST portion of your product. This *may* under law restrict your
  rights to restrict your users' rights, but that is only fair.

UKACD, by J Ross Beresford <ross@bryson.demon.co.uk>, is under the
following copyright:

  Copyright (c) J Ross Beresford 1993-1999. All Rights Reserved.

  The following restriction is placed on the use of this publication:
  if The UK Advanced Cryptics Dictionary is used in a software package
  or redistributed in any form, the copyright notice must be
  prominently displayed and the text of this document must be included
  verbatim.

  There are no other restrictions: I would like to see the list
  distributed as widely as possible.

The 95 level includes the 354,984 single words, 256,772 compound
words, 4,946 female names and the 3,897 male names, and 21,986 names
from the MWords package, ABLE.LST from the ENABLE Supplement, and some
additional words found in my part-of-speech database that were not
found anywhere else.

Accent information was taken from UKACD.

The VarCon package was used to create the American, British, Canadian,
and Australian word list.  It is under the following copyright:

  Copyright 2000-2016 by Kevin Atkinson

  Permission to use, copy, modify, distribute and sell this array, the
  associated software, and its documentation for any purpose is hereby
  granted without fee, provided that the above copyright notice appears
  in all copies and that both that copyright notice and this permission
  notice appear in supporting documentation. Kevin Atkinson makes no
  representations about the suitability of this array for any
  purpose. It is provided "as is" without express or implied warranty.

  Copyright 2016 by Benjamin Titze

  Permission to use, copy, modify, distribute and sell this array, the
  associated software, and its documentation for any purpose is hereby
  granted without fee, provided that the above copyright notice appears
  in all copies and that both that copyright notice and this permission
  notice appear in supporting documentation. Benjamin Titze makes no
  representations about the suitability of this array for any
  purpose. It is provided "as is" without express or implied warranty.

  Since the original words lists come from the Ispell distribution:

  Copyright 1993, Geoff Kuenning, Granada Hills, CA
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions
  are met:

  1. Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.
  2. Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in the
     documentation and/or other materials provided with the distribution.
  3. All modifications to the source code must be clearly marked as
     such.  Binary redistributions based on modified source code
     must be clearly marked as modified versions in the documentation
     and/or other materials provided with the distribution.
  (clause 4 removed with permission from Geoff Kuenning)
  5. The name of Geoff Kuenning may not be used to endorse or promote
     products derived from this software without specific prior
     written permission.

  THIS SOFTWARE IS PROVIDED BY GEOFF KUENNING AND CONTRIBUTORS ``AS IS'' AND
  ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
  IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
  ARE DISCLAIMED.  IN NO EVENT SHALL GEOFF KUENNING OR CONTRIBUTORS BE LIABLE
  FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
  DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS
  OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION)
  HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT
  LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY
  OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF
  SUCH DAMAGE.
```
