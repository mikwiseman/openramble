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

## What "Learn my voice" downloads (optional, Macs with Apple silicon)

Both are downloaded only after the user switches Learn my voice on, from pinned
revisions, and are checked against pinned SHA-256 sums. The program that uses
them has no network access.

### TheWhisper large-v3-turbo, 8 bits, MLX conversion

The teacher: it writes down what was said in the dictations a lesson uses.

- Converted distribution:
  https://huggingface.co/enconvo/thewhisper-large-v3-turbo-8bit-mlx
- Pinned revision: `7f32519e6f6ffb9314426ee3c8efc2557dad94b9`
- Based on TheWhisper by TheStage AI (CC BY 4.0), which is based on Whisper
  large-v3-turbo by OpenAI (MIT)

### Recordings of other people

76 MB of short clips on which a lesson is held to what the model did before, so
that Voice Lock and every other voice stay as they are. We cut the recordings,
mixed some of them with each other and with noise, and added numbers that
describe the voices. The readers did not endorse this.

- [LibriSpeech](https://www.openslr.org/12/) dev-clean, V. Panayotov et al.
  (CC BY 4.0)
- [Multilingual LibriSpeech](https://www.openslr.org/94/), V. Pratap et al.:
  German, Spanish, French and Polish (CC BY 4.0)
- [Russian LibriSpeech](https://www.openslr.org/96/) (public domain in the USA)
- [DEMAND](https://zenodo.org/records/1227121), J. Thiemann et al.: noise of an
  office, a cafeteria, a restaurant, a street and a car (CC BY 4.0)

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
