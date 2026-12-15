# OpenRamble Voice v4 — Source-by-Source Data License Audit

**Audit date:** 2026-12-15  
**Scope:** Every dataset, noise/room corpus, base checkpoint, and teacher model across the Voice v4 weight lineage (`v4-final-A`, `v4-final-B`, `v4-final-C` = published `mikwiseman/openramble-voice-v4-gguf` commit `abd567b5`), plus candidate corpora for the upcoming **Crowded-Rooms Champion** model.

**Strict compliance rule (Mik's policy):**
> Training data: sources that only ask for a credit (Public Domain, CC0, CC-BY, Apache-2.0, MIT, CDLA-Permissive, equivalent open-government licenses) and YODAS — **YES (KEEP)**.  
> Non-commercial (`CC-BY-NC`), Share-Alike (`CC-BY-SA`), no-derivatives (`CC-BY-ND`), research-only/click-through gates, unclear or statutory-only rights with no explicit open license, Sber, and Russian state sources — **NO (DROP)**.

---

## 1. Executive Verdict on Published `openramble-voice-v4-gguf` (`abd567b5` / `v4-final-C`)

**VERDICT: FAIL — DO NOT SHIP `abd567b5` (`v4-final-C`) AS A CLEAN CC-BY-4.0 MODEL. RETRAIN CROWDED-ROOMS CHAMPION FROM CLEAN `moondream/parakeet-ultra` (CC-BY-4.0).**

Live verification confirmed `mikwiseman/openramble-voice-v4-gguf` (`sha = abd567b58ae302fde9ca2a1d04126d834c52744c`, `private: false`, `downloads: 0`) is currently tagged `license: cc-by-4.0`. Two compliance failures entered `v4-final-C`, plus one minor sub-license caveat:

1. **HARD LEGAL FAIL — `eurospeech-el` (`disco-eth/EuroSpeech`, config `greece`):**
   - **Entered `v4-final-C`:** **YES** — directly in Wave-2 (`210,144` clips / `865.9h` in `cafe-run-a`, `cafe-run-b`, `wave2c-quiet-music-sil`, `v4-stage2-s2a`, `v4-stage2-s2b`) AND indirectly via `greek2-avg4.pt` (`1,200h`, 48% mix), `unified-avg4.pt`, and `clean-ear-avg4.pt`.
   - **Why it fails:** `eurospeech-el` has **no open license**. `disco-eth/EuroSpeech` cites `Greek Copyright Law Article 2(5) and Article 25(1)(b)`. Art. 2(5) excludes official state legislative/judicial texts (not parliamentary video/audio broadcasts), and Art. 25(1)(b) applies only to mass-media news reporting of political speeches. The Hellenic Parliament's own Terms of Use (`https://www.hellenicparliament.gr/termsOfUse`) explicitly retain all rights (`"διατηρούνται όλα τα πνευματικά δικαιώματα"`), and Greece argued before the CJEU (Case C-250/25) that EU TDM Art. 4 does not cover AI training. Even OpenRamble's own `prep_el_euro.py` (line 58) notes `# no licence`.
   - **Action:** **DROP `eurospeech-el` completely.** Replace with `CC0-1.0` `facebook/voxpopuli` Greek (`17,700h` raw European Parliament Greek; `10,982h` already transcribed in `FBK-MT/mosel` under CC-BY-4.0, or relabeled fresh with Apache-2.0 Cohere 2.0 + Qwen3-ASR-1.7B).

2. **POLICY FAIL — Sber `GigaAM-v4` labels inherited via `v3-nemo.pt` (upstream weight ancestry):**
   - Wave-2 manifests (`cafe-run-a`, `cafe-run-b`, `wave2c`, `s2a`, `s2b`) had **0** Sber, GigaAM, Golos, SOVA, or RuLS rows (`yodas-ru-whisper-qwen` used Apache-2.0 `openai/whisper-large-v3` + Apache-2.0 `Qwen/Qwen3-ASR-1.7B`).
   - **However**, `v4-final-C` inherits weights from shipped `v3-nemo.pt` (directly via `cafe-b-v3`, `s2b_init`, `s12_c1k_v25`, `v4w1_sharp_best`, and indirectly via `unified-avg4` and `clean-ear-avg4`). Shipped `v3-nemo.pt` trained on `605.27h` of `YODAS-RU` verified with **Sber `GigaAM-v4`** and `48.44h` of `SOVA RuDevices` punctuated with **Sber `GigaAM-v4`** (source: `research/voice-2026-11/publish/openramble-voice-v3-article.md`).
   - Although `salute-developers/GigaAM` is MIT-licensed on GitHub, it is a Sber model and violates Mik's explicit **zero-Sber** rule.
   - **Action:** Initialize the Crowded-Rooms Champion directly from **`moondream/parakeet-ultra` (CC-BY-4.0)** or **`nvidia/parakeet-tdt-0.6b-v3` (CC-BY-4.0)** — never from `v3-nemo.pt`, `unified-avg4`, `clean-ear-avg4`, `greek2-avg4`, or `v4-final-C`.

3. **VERIFIED CLEAN — `scotus-en` (`thelarryproject/scotus`, `98,523` clips / `420.0h`) DID NOT COME FROM OYEZ:**
   - Forensically verified via `thelarryproject/scotus/provenance.json`, `thelarryproject/scotus-unaligned`, `thelarryproject/scotus-manifest`, sampled rows across offsets `0..1000`, and all 10 SCOTUS files in `https://github.com/Mekadrom/larry`:
     - **0 references to Oyez** anywhere in the pipeline, manifest, or URLs.
     - 100% of sampled `page_url`, `mp3_url`, and `pdf_url` fields point directly to **`https://www.supremecourt.gov/`** (`media/audio/mp3files/*.mp3` and `oral_arguments/argument_transcripts/*/*.pdf`), crawled from `supremecourt.gov` at 1 req/s per `robots.txt`.
     - Forced alignment was built independently by `thelarryproject` using **`facebook/wav2vec2-large-960h-lv60-self` (`Apache-2.0`)**, and the resulting dataset is licensed **`CC-BY-4.0`** under `thelarryproject`.
     - *Legal note on contractor transcripts:* Courtroom audio recorded by the Supreme Court is a U.S. Federal Government work in the Public Domain (`17 U.S.C. § 105`). Transcript PDFs on `supremecourt.gov` are produced by private court-reporting contractors (Alderson / Heritage Reporting) under contract to the Court; while contractors are not federal employees under § 105, verbatim factual transcription of spoken judicial proceedings lacks copyrightable originality (*Feist*; U.S. Copyright Office Compendium § 313.6(C)(2)), falls under the government-edicts doctrine (*Georgia v. Public.Resource.Org*, 590 U.S. 255), and is distributed free on `supremecourt.gov` without copyright claim.
   - **Action:** **KEEP** (credit `thelarryproject`, CC-BY-4.0).

4. **MINOR SUB-LICENSE CAVEAT — `MUSAN` `music/` (`musan-noise-and-music` used in `wave2c`, `s2a`, `s2b`):**
   - OpenSLR 17 lists MUSAN as `CC-BY-4.0`, and Snyder et al. (`arXiv:1510.08484`) guarantee **zero non-commercial tracks** (*"we only include content that allows for commercial use"*).
   - However, individual tracks under `musan/music/jamendo/` and `musan/music/fma/` carry per-track artist licenses listed in each subdirectory's `LICENSE` file, which include **`CC-BY-SA`** tracks alongside Public Domain / CC0 / CC-BY tracks.
   - **Action:** **KEEP `musan/speech` and `musan/noise` as-is; filter `musan/music`** via its per-directory `LICENSE` files to keep only Public Domain / CC0 / CC-BY tracks (excluding any `CC-BY-SA` or `CC-BY-ND` tracks).

*(Transparency note: `/data/allgreen/neon-source-audit/` on `openramble-ctl` has permissions `0700 root:root` and was not readable by `ramble-green`. All lineage and source counts below were reconstructed directly from the actual training scripts, manifests, and run logs.)*

---

## 2. Exact Weight Lineage of `v4-final-C` (`abd567b5`)

```text
nvidia/parakeet-tdt-0.6b-v3 (CC-BY-4.0)
 └─ moondream/parakeet-ultra (CC-BY-4.0)
     ├─ greek2-avg4.pt  [48% eurospeech-el (FAIL) + yodas2-el + voxpopuli-el + cv22-el + fleurs + librispeech-100]
     └─ v3-nemo.pt      [YODAS-RU (Sber GigaAM-v4 verified -> POLICY FAIL) + RuLS + SOVA (GigaAM-v4 punct) + LibriSpeech + YODAS-EN + FLEURS-25]
         ├─ unified-avg4.pt   [init v3-nemo; + eurospeech-el (FAIL), scotus-en, hf-ruls, hf-sova, yodas-en/ru, fleurs-25, librispeech, ami/musan/rirs]
         ├─ clean-ear-avg4.pt [init v3-nemo; same corpus as unified-avg4]
         ├─ wave1c-clean-sil  [init clean-ear-avg4; 100%-labeled fleurs-train-25 + musan/rirs/ami] -> s12_c1k_v25 (0.75 c1k + 0.25 v3)
         ├─ blend-u40-c30-g15-v15 (0.40 unified + 0.30 clean-ear + 0.15 greek2 + 0.15 v3)
         │   ├─ wave1c-blend-sil-sharp -> v4w1_sharp_best -> wave2c-quiet-music-sil [33 Wave-2 srcs + musan/music]
         │   └─ cafe-a-hybrid [33 Wave-2 srcs (incl. eurospeech-el FAIL), 3,825.3h]
         └─ cafe-b-v3 [init v3-nemo; 33 Wave-2 srcs (incl. eurospeech-el FAIL), 3,825.3h]
             └─ s2a_init / s2b_init -> v4-final-s2a / v4-final-s2b [33 Wave-2 srcs + musan/music]
                 └─ v4_final_A (50/50 s2a/s2b@600) + v4_final_B (40/40/20 s2a/s2b/w2c) + s12_c1k_v25
                     └─ v4_final_C (50% B + 25% A + 25% s12) = published abd567b5
```

---

## 3. Complete Source-by-Source Audit Table

### 3A. All 33 Supervised Speech Sources in Wave-2 Manifests (`cafe-run-a`, `cafe-run-b`, `wave2c`, `v4-stage2-s2a`, `v4-stage2-s2b` — `1,498,326` clips, `3,825.3h`)

*(Note: raw `fleurs-train-el` `10.0h` was removed during final manifest assembly because zero-leak `fleurs-el-train` `10.7h` already covered Greek FLEURS `train+dev`, leaving **33 exact supervised sources**.)*

| # | Source (Manifest Key) | Upstream / HF Repo | Languages | Clips / Hours | Exact License | License URL | Commercial OK? | Verdict |
|---:|---|---|---|---:|---|---|---|---|
| 1 | `yodas-en-cohere-qwen` | `espnet/yodas-granary` (`en` shards), relabeled by Cohere 2.0 + Qwen3-ASR-1.7B | `en` | 451,798 / 1,009.8h | CC BY 3.0 (YouTube CC-BY audio) / CC BY 4.0 (YODAS packaging); labels Apache-2.0 teachers | https://huggingface.co/datasets/espnet/yodas-granary · https://creativecommons.org/licenses/by/3.0/ | Yes (YODAS allowed per policy; uploader-declared CC-BY) | **KEEP** |
| 2 | `yodas-ru-whisper-qwen` | `espnet/yodas-granary` (`ru` shards), relabeled by Whisper large-v3 + Qwen3-ASR-1.7B | `ru` | 486,982 / 783.1h | CC BY 3.0 (audio) / CC BY 4.0 (packaging); labels Apache-2.0 teachers | https://huggingface.co/datasets/espnet/yodas-granary · https://creativecommons.org/licenses/by/3.0/ | Yes (YODAS allowed per policy; zero Sber/GigaAM) | **KEEP** |
| 3 | `librispeech` (`train-clean-100` + `train-clean-360` + `LibriSpeech-PC`) | OpenSLR 12 (`openslr/librispeech_asr`) + OpenSLR 145 (`LibriSpeech-PC`) | `en` | 121,445 / 424.7h | CC BY 4.0 (LibriVox Public Domain audio + CC BY 4.0 punctuation manifests) | https://www.openslr.org/12/ · https://www.openslr.org/145/ · https://creativecommons.org/licenses/by/4.0/ | Yes | **KEEP** |
| 4 | `scotus-en` | `thelarryproject/scotus` (built directly from `supremecourt.gov` via `scotus-manifest` -> `scotus-unaligned`; **ZERO Oyez**) | `en` | 98,523 / 420.0h | US Federal Public Domain audio (17 U.S.C. § 105) + public court record PDFs; CC BY 4.0 packaging (`thelarryproject`), aligned with Apache-2.0 `wav2vec2-large-960h-lv60-self` | https://huggingface.co/datasets/thelarryproject/scotus · https://www.law.cornell.edu/uscode/text/17/105 · https://creativecommons.org/licenses/by/4.0/ | Yes (confirmed NOT Oyez; credit `thelarryproject`) | **KEEP** |
| 5 | `eurospeech-el` | `disco-eth/EuroSpeech` (rev `7a55bbce`, config `greece`, scraped from `hellenicparliament.gr`) | `el` | 210,144 / 865.9h *(1,200h in `greek2`)* | **No open license** — cites Greek Copyright Law Art. 2(5) & Art. 25(1)(b); Hellenic Parliament Terms retain all rights (`διατηρούνται όλα τα πνευματικά δικαιώματα`) | https://huggingface.co/datasets/disco-eth/EuroSpeech · https://www.hellenicparliament.gr/termsOfUse · https://library.opi.gr/wp-content/uploads/2121_1993_en.pdf | **NO / Unclear** (statutory TDM only; Greece contests AI TDM) | **DROP** |
| 6 | `yodas2-el` | `espnet/yodas2` (`data/el000`, 18 shards), relabeled by Cohere 2.0 + Nano | `el` | 40,520 / 44.6h | CC BY 3.0 (YouTube CC-BY audio) / CC BY 4.0 (YODAS2 packaging); Apache-2.0 teachers | https://huggingface.co/datasets/espnet/yodas2 · https://creativecommons.org/licenses/by/4.0/ | Yes (YODAS allowed per policy) | **KEEP** |
| 7 | `voxpopuli-el` | `facebook/voxpopuli` (`dl.fbaipublicfiles.com/voxpopuli`, `el` 2019–2020 OGGs), relabeled by Cohere 2.0 + Nano | `el` | 7,745 / 43.4h | CC0 1.0 (data); European Parliament Legal Notice permits commercial reuse with attribution | https://huggingface.co/datasets/facebook/voxpopuli · https://creativecommons.org/publicdomain/zero/1.0/ · https://www.europarl.europa.eu/legal-notice/en/ | Yes (credit European Parliament) | **KEEP** |
| 8 | `cv22-el` | `fsicoli/common_voice_22_0` (`el` train+dev+other; test excluded) | `el` | 11,481 / 13.4h | CC0 1.0 Universal (Mozilla Common Voice; do not attempt speaker identification or re-host audio) | https://huggingface.co/datasets/fsicoli/common_voice_22_0 · https://creativecommons.org/publicdomain/zero/1.0/ | Yes | **KEEP** |
| 9 | `fleurs-el-train` | `google/fleurs` (`el_gr` train+dev; zero overlap with test) | `el` | 3,459 / 10.7h | CC BY 4.0 | https://huggingface.co/datasets/google/fleurs · https://creativecommons.org/licenses/by/4.0/ | Yes | **KEEP** |
| 10 | `fleurs-train-en` | `google/fleurs` (`en_us` train+dev) | `en` | 2,602 / 7.5h | CC BY 4.0 | https://huggingface.co/datasets/google/fleurs · https://creativecommons.org/licenses/by/4.0/ | Yes | **KEEP** |
| 11 | `fleurs-train-ru` | `google/fleurs` (`ru_ru` train+dev) | `ru` | 2,562 / 8.1h | CC BY 4.0 | https://huggingface.co/datasets/google/fleurs · https://creativecommons.org/licenses/by/4.0/ | Yes | **KEEP** |
| 12 | `fleurs-train-bg` | `google/fleurs` (`bg_bg` train+dev) | `bg` | 2,973 / 9.5h | CC BY 4.0 | https://huggingface.co/datasets/google/fleurs · https://creativecommons.org/licenses/by/4.0/ | Yes | **KEEP** |
| 13 | `fleurs-train-cs` | `google/fleurs` (`cs_cz` train+dev) | `cs` | 2,811 / 8.4h | CC BY 4.0 | https://huggingface.co/datasets/google/fleurs · https://creativecommons.org/licenses/by/4.0/ | Yes | **KEEP** |
| 14 | `fleurs-train-da` | `google/fleurs` (`da_dk` train+dev) | `da` | 2,465 / 7.5h | CC BY 4.0 | https://huggingface.co/datasets/google/fleurs · https://creativecommons.org/licenses/by/4.0/ | Yes | **KEEP** |
| 15 | `fleurs-train-de` | `google/fleurs` (`de_de` train+dev) | `de` | 2,987 / 9.0h | CC BY 4.0 | https://huggingface.co/datasets/google/fleurs · https://creativecommons.org/licenses/by/4.0/ | Yes | **KEEP** |
| 16 | `fleurs-train-es` | `google/fleurs` (`es_419` train+dev) | `es` | 2,796 / 8.8h | CC BY 4.0 | https://huggingface.co/datasets/google/fleurs · https://creativecommons.org/licenses/by/4.0/ | Yes | **KEEP** |
| 17 | `fleurs-train-et` | `google/fleurs` (`et_ee` train+dev) | `et` | 2,501 / 7.3h | CC BY 4.0 | https://huggingface.co/datasets/google/fleurs · https://creativecommons.org/licenses/by/4.0/ | Yes | **KEEP** |
| 18 | `fleurs-train-fi` | `google/fleurs` (`fi_fi` train+dev) | `fi` | 2,704 / 8.8h | CC BY 4.0 | https://huggingface.co/datasets/google/fleurs · https://creativecommons.org/licenses/by/4.0/ | Yes | **KEEP** |
| 19 | `fleurs-train-fr` | `google/fleurs` (`fr_fr` train+dev) | `fr` | 3,193 / 10.3h | CC BY 4.0 | https://huggingface.co/datasets/google/fleurs · https://creativecommons.org/licenses/by/4.0/ | Yes | **KEEP** |
| 20 | `fleurs-train-hr` | `google/fleurs` (`hr_hr` train+dev) | `hr` | 3,461 / 11.8h | CC BY 4.0 | https://huggingface.co/datasets/google/fleurs · https://creativecommons.org/licenses/by/4.0/ | Yes | **KEEP** |
| 21 | `fleurs-train-hu` | `google/fleurs` (`hu_hu` train+dev) | `hu` | 3,095 / 9.3h | CC BY 4.0 | https://huggingface.co/datasets/google/fleurs · https://creativecommons.org/licenses/by/4.0/ | Yes | **KEEP** |
| 22 | `fleurs-train-it` | `google/fleurs` (`it_it` train+dev) | `it` | 3,030 / 9.0h | CC BY 4.0 | https://huggingface.co/datasets/google/fleurs · https://creativecommons.org/licenses/by/4.0/ | Yes | **KEEP** |
| 23 | `fleurs-train-lt` | `google/fleurs` (`lt_lt` train+dev) | `lt` | 2,937 / 9.8h | CC BY 4.0 | https://huggingface.co/datasets/google/fleurs · https://creativecommons.org/licenses/by/4.0/ | Yes | **KEEP** |
| 24 | `fleurs-train-lv` | `google/fleurs` (`lv_lv` train+dev) | `lv` | 2,110 / 6.5h | CC BY 4.0 | https://huggingface.co/datasets/google/fleurs · https://creativecommons.org/licenses/by/4.0/ | Yes | **KEEP** |
| 25 | `fleurs-train-mt` | `google/fleurs` (`mt_mt` train+dev) | `mt` | 2,895 / 9.9h | CC BY 4.0 | https://huggingface.co/datasets/google/fleurs · https://creativecommons.org/licenses/by/4.0/ | Yes | **KEEP** |
| 26 | `fleurs-train-nl` | `google/fleurs` (`nl_nl` train+dev) | `nl` | 2,918 / 7.7h | CC BY 4.0 | https://huggingface.co/datasets/google/fleurs · https://creativecommons.org/licenses/by/4.0/ | Yes | **KEEP** |
| 27 | `fleurs-train-pl` | `google/fleurs` (`pl_pl` train+dev) | `pl` | 2,841 / 9.2h | CC BY 4.0 | https://huggingface.co/datasets/google/fleurs · https://creativecommons.org/licenses/by/4.0/ | Yes | **KEEP** |
| 28 | `fleurs-train-pt` | `google/fleurs` (`pt_br` train+dev) | `pt` | 2,793 / 10.2h | CC BY 4.0 | https://huggingface.co/datasets/google/fleurs · https://creativecommons.org/licenses/by/4.0/ | Yes | **KEEP** |
| 29 | `fleurs-train-ro` | `google/fleurs` (`ro_ro` train+dev) | `ro` | 2,891 / 10.1h | CC BY 4.0 | https://huggingface.co/datasets/google/fleurs · https://creativecommons.org/licenses/by/4.0/ | Yes | **KEEP** |
| 30 | `fleurs-train-sk` | `google/fleurs` (`sk_sk` train+dev) | `sk` | 1,957 / 5.9h | CC BY 4.0 | https://huggingface.co/datasets/google/fleurs · https://creativecommons.org/licenses/by/4.0/ | Yes | **KEEP** |
| 31 | `fleurs-train-sl` | `google/fleurs` (`sl_si` train+dev) | `sl` | 2,512 / 7.8h | CC BY 4.0 | https://huggingface.co/datasets/google/fleurs · https://creativecommons.org/licenses/by/4.0/ | Yes | **KEEP** |
| 32 | `fleurs-train-sv` | `google/fleurs` (`sv_se` train+dev) | `sv` | 2,385 / 8.4h | CC BY 4.0 | https://huggingface.co/datasets/google/fleurs · https://creativecommons.org/licenses/by/4.0/ | Yes | **KEEP** |
| 33 | `fleurs-train-uk` | `google/fleurs` (`uk_ua` train+dev) | `uk` | 2,810 / 9.0h | CC BY 4.0 | https://huggingface.co/datasets/google/fleurs · https://creativecommons.org/licenses/by/4.0/ | Yes | **KEEP** |

### 3B. Noise, Background-Voice, and Room-Reverb Augmentation Sources Used in Wave-1 / Wave-2

| Source | Upstream / HF Repo | Languages | Size / Hours | Exact License | License URL | Commercial OK? | Verdict |
|---|---|---|---:|---|---|---|---|
| `musan/noise` | OpenSLR 17 (`musan.tar.gz`, `noise/`) | Non-speech | 930 files / ~6h | CC BY 4.0 (FreeSound PD + SoundBible CC-BY; all commercial-safe per arXiv:1510.08484) | https://www.openslr.org/17/ · https://arxiv.org/abs/1510.08484 | Yes | **KEEP** |
| `musan/speech` | OpenSLR 17 (`musan.tar.gz`, `speech/`) | 12 langs (mostly `en`) | 426 files / ~60h | Public Domain (LibriVox ~20h + US Gov hearings ~40h) under OpenSLR 17 CC BY 4.0 | https://www.openslr.org/17/ · https://arxiv.org/abs/1510.08484 | Yes | **KEEP** |
| `musan/music` *(used in `wave2c`, `s2a`, `s2b`)* | OpenSLR 17 (`musan.tar.gz`, `music/`) | Instrumental + vocal | 660 files / ~42h | OpenSLR 17 tagged CC BY 4.0; paper guarantees zero NC tracks, **but per-directory `LICENSE` files in `jamendo/` & `fma/` include some `CC-BY-SA` tracks** | https://www.openslr.org/17/ · https://arxiv.org/abs/1510.08484 | Yes, **must filter out `CC-BY-SA` tracks** | **KEEP (FILTERED)** |
| `rirs-noises/simulated_rirs` | OpenSLR 28 (`rirs_noises.zip`, `simulated_rirs/` ONLY) | RIRs | 60,007 WAVs | Apache 2.0 (JHU-generated simulated RIRs; third-party `real_rirs_isotropic_noises` was NOT used) | https://www.openslr.org/28/ · https://www.apache.org/licenses/LICENSE-2.0 | Yes | **KEEP (`simulated_rirs` ONLY)** |
| `ami-sdm` | `edinburghcstr/ami` (`sdm` train split) | `en` | ~78h (background talkers) | CC BY 4.0 | https://huggingface.co/datasets/edinburghcstr/ami · https://creativecommons.org/licenses/by/4.0/ | Yes | **KEEP** |

### 3C. Upstream-Only Sources Present in `v3-nemo.pt` / `Unified` / `Clean Ear` / Early Wave-1

| Source | Where Used in Lineage | Upstream / HF Repo | Languages | Hours | Exact License | License URL | Commercial OK? | Verdict |
|---|---|---|---:|---:|---|---|---|---|
| `hf-ruls` (Russian LibriSpeech) | `v3-nemo.pt`, `unified`, `clean-ear` *(NOT Wave-2)* | OpenSLR 96 / `bond005/rulibrispeech` | `ru` | ~92.8h | Public Domain in the USA (LibriVox Russian audiobooks) | https://www.openslr.org/96/ · https://huggingface.co/datasets/bond005/rulibrispeech | Yes (US PD; verify non-US Russian book copyright if strict) | **KEEP (US PD caveat)** |
| `hf-sova` (SOVA RuDevices) | `v3-nemo.pt`, `unified`, `clean-ear` *(NOT Wave-2)* | `sovaai/sova-dataset` / `bond005/sova_rudevices` | `ru` | ~48.4h–82h | CC BY 4.0 (by Virtual Assistant, LLC — **not Sber**) | https://github.com/sovaai/sova-dataset · https://huggingface.co/datasets/bond005/sova_rudevices | Yes *(re-punctuate with Whisper/Qwen, NOT GigaAM!)* | **KEEP (clean punctuation only)** |
| `audio32h` (`a32_*`) | Early Wave-1 only *(dropped before `wave1b`/`wave1c`/Wave-2)* | Subset of `google/fleurs` (6 langs) + `espnet/yodas-granary` (22 langs), empty texts | 25 EU/RU/EN | 32.8h | CC BY 4.0 (`fleurs`) + CC BY 3.0/4.0 (`yodas-granary`) | https://huggingface.co/datasets/google/fleurs · https://huggingface.co/datasets/espnet/yodas-granary | Yes (not needed; dropped) | **KEEP (obsolete)** |

### 3D. Base Weights and Teacher / Aligner Models Used Across Lineage

| Model | Role in Lineage | HF / GitHub Repo | Exact License | License URL | Commercial OK? | Verdict |
|---|---|---|---|---|---|---|
| `parakeet-tdt-0.6b-v3` | Upstream base architecture/weights | `nvidia/parakeet-tdt-0.6b-v3` | CC BY 4.0 | https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3 | Yes | **KEEP** |
| `parakeet-ultra` | Base checkpoint (`greek2`, `v3-nemo`) | `moondream/parakeet-ultra` | CC BY 4.0 | https://huggingface.co/moondream/parakeet-ultra | Yes | **KEEP** |
| `cohere-transcribe-2.0` & `-nano` | EN & EL teacher writer/voter (Step 2A) | `CohereLabs/cohere-transcribe-2.0`, `CohereLabs/cohere-transcribe-2.0-nano` | Apache 2.0 | https://huggingface.co/CohereLabs/cohere-transcribe-2.0 | Yes | **KEEP** |
| `Qwen3-ASR-1.7B` | EN & RU teacher voter (Step 2A) | `Qwen/Qwen3-ASR-1.7B` | Apache 2.0 | https://huggingface.co/Qwen/Qwen3-ASR-1.7B | Yes | **KEEP** |
| `whisper-large-v3` | RU teacher writer (Step 2A) | `openai/whisper-large-v3` | Apache 2.0 *(HF card)* / MIT *(Whisper repo)* | https://huggingface.co/openai/whisper-large-v3 | Yes | **KEEP** |
| `whisper-large-v3-turbo` | `v3-nemo` EN-in-RU pass | `openai/whisper-large-v3-turbo` | MIT | https://huggingface.co/openai/whisper-large-v3-turbo | Yes | **KEEP** |
| `thewhisper-large-v3-turbo` | `prep_el_cc0.py` dual-Whisper option | `TheStageAI/thewhisper-large-v3-turbo` | CC BY 4.0 | https://huggingface.co/TheStageAI/thewhisper-large-v3-turbo | Yes | **KEEP** |
| `wav2vec2-large-960h-lv60-self` | Aligner inside `thelarryproject/scotus` | `facebook/wav2vec2-large-960h-lv60-self` | Apache 2.0 | https://huggingface.co/facebook/wav2vec2-large-960h-lv60-self | Yes | **KEEP** |
| **`GigaAM-v4` (Sber)** | **`v3-nemo` YODAS-RU verifier & SOVA punctuator** | `salute-developers/GigaAM` | MIT *(Sberbank / SaluteDevices)* | https://github.com/salute-developers/GigaAM | MIT legally, **banned by Mik's zero-Sber policy** | **DROP (policy)** |

---

## 4. EuroSpeech (`disco-eth/EuroSpeech`) Country-by-Country Legal Audit (All 22 Countries)

Verified directly from ETH Zurich's EuroSpeech paper (`arXiv:2510.00514` Tables 2 & 5), `disco-eth/EuroSpeech` README, `SamuelPfisterer/EuroSpeech` scraper code, and each national parliament's primary legal notice/statute. Note that the EuroSpeech dataset creators explicitly disclaim warranty over national parliament terms.

**Result: ONLY 4 of 22 countries (`Norway`, `Italy`, `France`, `Bulgaria`) carry verified commercial-permissive attribution/open-government licenses. The remaining 18 countries — including `Greece`, which entered `v4-final-C` — MUST BE DROPPED.**

| Country | Lang | CER<20% / <10% (h) | Used in v4? | Actual Scraped Domain / Body | License / Legal Basis Cited | Official Legal URL | Commercial OK? | Verdict |
|---|---|---:|:---:|---|---|---|---|---|
| **Norway** | `no` | 3,866.7 / 2,252.2 | No | Stortinget (`stortinget.no`) | **NLOD 2.0** (Norwegian Licence for Open Government Data; CC-BY-4.0 compatible per Sec. 9) | https://data.norge.no/nlod/en/2.0 | **Yes** (credit Stortinget) | **KEEP** *(non-Parakeet lang)* |
| **Italy** | `it` | 2,813.7 / 1,767.3 | No | Senato della Repubblica (`senato.it`, `webtv.senato.it`) | **CC BY 4.0** (Senato della Repubblica portal license) | https://creativecommons.org/licenses/by/4.0/legalcode.it · https://www.senato.it/ | **Yes** (credit Senato della Repubblica) | **KEEP** |
| **France** | `fr` | 2,249.8 / 1,347.6 | No | Assemblée nationale (`videos.assemblee-nationale.fr`) & Sénat | **Licence Ouverte / Open Licence 2.0** (Etalab; commercial reuse permitted, CC-BY-4.0 compatible) | https://www.etalab.gouv.fr/licence-ouverte-open-licence/ | **Yes** (credit Assemblée nationale / Sénat) | **KEEP** |
| **Bulgaria** | `bg` | 2,200.1 / 1,472.8 | No | National Assembly (`parliament.bg`) *(Note: EuroSpeech Table 5 mis-linked `president.bg` CC BY 2.5 BG)* | **CC BY 4.0** (`parliament.bg` copyright policy under Annex 2 to Art. 16(1) PSI Ordinance; commercial reuse with attribution) | https://parliament.bg · https://creativecommons.org/licenses/by/4.0/ | **Yes** (credit National Assembly of Bulgaria) | **KEEP** |
| **Greece** | `el` | 2,395.4 / 1,620.9 | **YES (FAIL)** | Hellenic Parliament (`hellenicparliament.gr`) | **No open license.** EuroSpeech cites Law 2121/1993 Art. 2(5) (state texts) & Art. 25(1)(b) (news reporting). Parliament Terms state **"all rights are retained"** (`διατηρούνται όλα τα πνευματικά δικαιώματα`). | https://www.hellenicparliament.gr/termsOfUse · https://library.opi.gr/wp-content/uploads/2121_1993_en.pdf | **NO / Unclear** | **DROP** |
| **Germany** | `de` | 2,184.4 / 1,698.4 | No | Deutscher Bundestag Parliamentary TV (`bundestag.de`) | **Explicit commercial ban:** Conditions of Use § 3.2 verbatim: *"The material may not be used for commercial or advertising purposes."* § 4.1 forbids alteration without written consent. | https://www.bundestag.de/resource/blob/296018/45ce89d3a71fea6b068511a93da129bb/nutzungsbedingungen_en.pdf | **NO (explicitly banned)** | **DROP** |
| **United Kingdom** | `en` | 2,609.3 / 1,175.0 | No | UK Parliament (`parliamentlive.tv` / Hansard) | Open Government/Parliament Licence v3 covers transcripts **only** and explicitly excludes live/archive audio & video broadcasts. PRU audio T&Cs prohibit commercial/broadcast use without a paid license. | https://www.parliament.uk/site-information/copyright-parliament/pru-licence-agreements/downloading--sharing-terms--conditions/ | **NO (audio restricted)** | **DROP** |
| **Denmark** | `da` | 5,559.8 / 3,443.7 | No | Folketinget (`ft.dk`) | Danish copyright + Folketinget TV `Deling og rettigheder`: forbids editing/altering footage, collages, and commercial/product use. | https://www.ft.dk/da/aktuelt/tv-fra-folketinget/deling-og-rettigheder | **NO** | **DROP** |
| **Estonia** | `et` | 1,014.9 / 382.5 | No | Riigikogu (YouTube `youtube.com/riigikogu`) | Estonian Copyright Act + Riigikogu YouTube **CC BY-SA 4.0** (Share-Alike) | https://creativecommons.org/licenses/by-sa/4.0/ · https://www.riigiteataja.ee/en/eli/525112013002/consolide | **NO (Share-Alike)** | **DROP** |
| **Croatia** | `hr` | 5,615.8 / 4,592.0 | No | Croatian Parliament (`sabor.hr`, `itv2.sabor.hr`) | Legal Notice states *"Copyright All rights reserved. Content from these pages can be used without a prior consent by the author under the condition that the source of information is quoted."* Does not expressly grant commercial/derivative rights for video broadcasts. | https://www.sabor.hr/index.php/en/legal-notice | **Unclear** | **DROP** |
| **Sweden** | `sv` | 2,312.8 / 1,360.1 | No | Sveriges riksdag (`riksdagen.se`) | Cites Law (2022:818) (Swedish PSI Act). Riksdagen states website material remains protected under Swedish Copyright Act (not CC0/CC-BY), with no blanket commercial license for audio/video. | https://www.riksdagen.se/sv/dokument-och-lagar/dokument/svensk-forfattningssamling/lag-2022818-om-den-offentliga-sektorns_sfs-2022-818/ | **Unclear** | **DROP** |
| **Malta** | `mt` | 613.0 / 143.9 | No | Parliament of Malta | Statutory PSI Act (Re-Use of Public Sector Information Act, Cap. 546); no express parliament open license. | https://legislation.mt/eli/cap/546/20250311/eng | **Unclear** | **DROP** |
| **Portugal** | `pt` | 3,293.5 / 2,105.9 | No | Assembleia da República | Statutory copyright exception only (Portuguese Copyright Code Art. 75); no open license. | https://www.pgdlisboa.pt/leis/lei_mostra_articulado.php?artigo_id=484A0075&nid=484&tabela=leis&pagina=1&ficha=1&so_miolo=&nversao=#artigo | **Unclear (statutory only)** | **DROP** |
| **Lithuania** | `lt` | 2,681.2 / 956.6 | No | Seimas | Statutory copyright exception only (Law on Copyright and Related Rights Art. 22); no open license. | https://www.wipo.int/edocs/lexdocs/laws/en/lt/lt081en.pdf | **Unclear (statutory only)** | **DROP** |
| **Slovakia** | `sk` | 2,553.6 / 2,070.8 | No | National Council of Slovakia | Statutory copyright exclusion only (Slovak Copyright Act Ch. 1 Sec. 5(e)); no open license for audio. | https://wipolex-res.wipo.int/edocs/lexdocs/laws/en/sk/sk096en.pdf | **Unclear (statutory only)** | **DROP** |
| **Serbia** | `sr` | 1,855.7 / 1,374.1 | No | National Assembly of Serbia | Statutory exclusion only (Law on Copyright and Related Rights Art. 6(2)); no open license. | https://wipolex-res.wipo.int/edocs/lexdocs/laws/en/rs/rs061en.html | **Unclear (statutory only)** | **DROP** |
| **Finland** | `fi` | 1,848.2 / 1,442.2 | No | Eduskunta | Statutory copyright exceptions only (Copyright Act Arts. 9, 22, 25); no open license for broadcasts. | https://wipolex-res.wipo.int/edocs/lexdocs/laws/en/fi/fi001en.pdf | **Unclear (statutory only)** | **DROP** |
| **Latvia** | `lv` | 1,218.8 / 499.9 | No | Saeima | Statutory exception only (Latvian Copyright Law Sec. 21 — informational/non-commercial uses); no open license. | https://likumi.lv/ta/en/en/id/5138 | **NO / Unclear** | **DROP** |
| **Ukraine** | `uk` | 1,191.1 / 1,029.8 | No | Verkhovna Rada | Statutory exclusion only (Law on Copyright and Related Rights Art. 8(1)(3)); no open license for audio. | https://wipolex-resources-eu-central-1-358922420655.s3.amazonaws.com/edocs/lexdocs/laws/en/ua/ua210en_1.pdf | **Unclear (statutory only)** | **DROP** |
| **Slovenia** | `sl` | 1,156.4 / 900.5 | No | Državni zbor | Statutory copyright limitations only (Copyright and Related Rights Act Arts. 46–51); no open license. | https://wipolex-res.wipo.int/edocs/lexdocs/laws/en/si/si082en.html | **Unclear (statutory only)** | **DROP** |
| **Bosnia & Herz.** | `bs` | 691.3 / 447.8 | No | Parliamentary Assembly of BiH | Statutory copyright exceptions only (Copyright Law Arts. 44 & 47); no open license. | https://original.co.ba/file/bih-copyright-law/36 | **Unclear (statutory only)** | **DROP** |
| **Iceland** | `is` | 647.4 / 171.4 | No | Alþingi | Statutory copyright exception only (Copyright Act Art. 22); no open license. | https://www.wipo.int/wipolex/en/text/128153 | **Unclear (statutory only)** | **DROP** |

---

## 5. Verified 100%-Compliant Allowlist for the Crowded-Rooms Champion Model

Start from clean **`moondream/parakeet-ultra` (CC-BY-4.0)** (or **`nvidia/parakeet-tdt-0.6b-v3` (CC-BY-4.0)**) so zero `eurospeech-el` or Sber `GigaAM` weights exist anywhere in the lineage.

### 5A. Cleared Speech & Multi-Speaker / Conversational Corpora (`KEEP`)

| Source | Upstream / HF Repo | Languages | Scale | Exact License | License URL | Notes for Crowded-Rooms Champion |
|---|---|---|---:|---|---|---|
| **AMI Meeting Corpus (IHM + SDM)** | `edinburghcstr/ami` | `en` | ~100h IHM + ~100h SDM | CC BY 4.0 | https://huggingface.co/datasets/edinburghcstr/ami | **Gold-standard real multi-speaker meeting room** (close-talk IHM + far-field SDM). |
| **ICSI Meeting Corpus** | `edinburghcstr/icsi` / Edinburgh AMI portal | `en` | ~72h (IHM + far-field) | CC BY 4.0 | https://groups.inf.ed.ac.uk/ami/icsi/license.shtml | Natural multi-talker meetings with heavy overlap & interruptions. |
| **NOTSOFAR-1** | `microsoft/NOTSOFAR1-Challenge` | `en` | ~280+ real office meetings (close + far-field) | CC BY 4.0 | https://github.com/microsoft/NOTSOFAR1-Challenge | Real office conference-room multi-speaker conversations, overlap, and background noise. |
| **DiPCo (Dinner Party Corpus)** | Amazon Science / CHiME | `en` | ~5.5h close + far-field dinner parties | CDLA-Permissive-1.0 | https://www.openslr.org/ · https://cdla.dev/permissive-1-0/ | Real dinner-party / cafe-style overlapping talkers and clatter. |
| **YODAS-Granary & YODAS2 (EN, RU, EL, 22 EU)** | `espnet/yodas-granary`, `espnet/yodas2` | 25 langs | 10,000+h available | CC BY 3.0 (audio) / CC BY 4.0 (packaging) | https://huggingface.co/datasets/espnet/yodas-granary · https://huggingface.co/datasets/espnet/yodas2 | Relabel with Apache-2.0 teachers (`Cohere 2.0`, `Qwen3-ASR-1.7B`, `Whisper large-v3`). |
| **BUT-FIT YODAS-2-MT (recipe)** | `BUT-FIT/YODAS-2-MT` | 23 langs (incl. 596h `ru`, `en`, EU) | 4,627h multi-talker overlapping chunks | CC BY 4.0 (mining recipe) over YODAS2 CC BY 3.0 | https://huggingface.co/datasets/BUT-FIT/YODAS-2-MT | Only open multi-talker overlapping Russian + EU speech recipe! |
| **VoxPopuli (`el` + 22 EU + `en`)** | `facebook/voxpopuli` (+ `FBK-MT/mosel` labels) | 23 EU langs (incl. `el`, `en`) | 17,700h raw `el` (10,982h MOSEL), 543h `en`, etc. | CC0 1.0 (data); `FBK-MT/mosel` labels CC BY 4.0 | https://huggingface.co/datasets/facebook/voxpopuli · https://huggingface.co/datasets/FBK-MT/mosel | **Direct 100% CC0 replacement for dropped `eurospeech-el`!** Credit European Parliament. |
| **Common Voice (v22 / v27 Scripted + Spontaneous)** | `fsicoli/common_voice_22_0`, Mozilla Data Collective (`cv-dataset`) | `en`, `ru`, `el`, `el-CY`, 22 EU | 2,827h `en`, 257h `ru`, 13h+ `el` | CC0 1.0 Universal | https://creativecommons.org/publicdomain/zero/1.0/ · https://github.com/common-voice/cv-dataset | Consumer mics, accents; honor Mozilla non-identification / no-rehost rule. |
| **FLEURS (train + dev)** | `google/fleurs` | All 25 Parakeet langs | ~220h (25 langs) | CC BY 4.0 | https://huggingface.co/datasets/google/fleurs | Keep test splits strictly held out. |
| **LibriSpeech 960h + LibriSpeech-PC** | OpenSLR 12 + OpenSLR 145 | `en` | 960h | CC BY 4.0 | https://www.openslr.org/12/ · https://www.openslr.org/145/ | Full 960h clean+other read speech with punctuation/capitalization. |
| **LibriHeavy** | `k2-fsa/libriheavy` / `pkufool/libriheavy` | `en` | 50,000h | Apache 2.0 (manifests) + Public Domain LibriVox audio | https://github.com/k2-fsa/libriheavy · https://huggingface.co/datasets/pkufool/libriheavy | Long-form punctuated & cased audiobooks. |
| **Multilingual LibriSpeech (MLS)** | OpenSLR 94 / `facebook/multilingual_librispeech` | `en`, `de`, `nl`, `fr`, `es`, `it`, `pt`, `pl` | ~50,000h | CC BY 4.0 | https://www.openslr.org/94/ · https://huggingface.co/datasets/facebook/multilingual_librispeech | Clean EU replay across 8 major languages. |
| **SCOTUS Oral Arguments (`thelarryproject`)** | `thelarryproject/scotus` | `en` | ~1,182h (420h filtered) | CC BY 4.0 packaging over `supremecourt.gov` PD audio & public transcripts (**not Oyez**) | https://huggingface.co/datasets/thelarryproject/scotus | Fast interruptions, rapid speaker turns, clean conversational cadence. |
| **Russian LibriSpeech (RuLS)** | OpenSLR 96 / `bond005/rulibrispeech` | `ru` | ~98h | Public Domain in the USA (LibriVox) | https://www.openslr.org/96/ | Clean Russian read speech (re-punctuate with Whisper/Qwen if needed). |
| **SOVA RuDevices** | `sovaai/sova-dataset` / `bond005/sova_rudevices` | `ru` | ~82h train | CC BY 4.0 (Virtual Assistant, LLC — not Sber) | https://github.com/sovaai/sova-dataset | Live Russian device speech — punctuate with Whisper/Qwen only (zero GigaAM!). |
| **EuroSpeech — CLEARED 3 Parakeet EU Countries ONLY** | `disco-eth/EuroSpeech` configs `italy`, `france`, `bulgaria` *(plus `norway` if non-Parakeet)* | `it`, `fr`, `bg` | 7,264h CER<20% (`it`+`fr`+`bg`) | Italy CC BY 4.0 (`senato.it`), France Licence Ouverte 2.0, Bulgaria CC BY 4.0 (`parliament.bg`) | See Section 4 | Optional clean EU replay; strictly exclude all other 18 EuroSpeech countries. |

### 5B. Cleared Noise, Acoustic Scene, and Room Impulse Response Corpora (`KEEP`)

| Source | Upstream / Repo | Type | Exact License | License URL | Notes |
|---|---|---|---|---|---|
| **MUSAN (`noise` + `speech`, plus filtered `music`)** | OpenSLR 17 | Ambient noise (6h), distractor speech (60h), commercial-safe music | CC BY 4.0 / Public Domain *(filter `music/` via per-dir `LICENSE` to drop any `CC-BY-SA` tracks)* | https://www.openslr.org/17/ | Core distractor/noise/music bank. |
| **OpenSLR 26 + OpenSLR 28 (`simulated_rirs` ONLY)** | OpenSLR 26 & 28 | Simulated room impulse responses | Apache 2.0 | https://www.openslr.org/26/ · https://www.openslr.org/28/ | **Do NOT use `real_rirs_isotropic_noises`** from OpenSLR 28 (unverified RWCP/REVERB/AIR sub-licenses). |
| **BUT ReverbDB (RIR + env noise package)** | Brno Univ. of Technology (`BUT_ReverbDB_rel_19_06_RIR-Only`) | Real room impulse responses & room background noises | CC BY 4.0 | https://speech.fit.vutbr.cz/software/but-speech-fit-reverb-database | Real offices, conference rooms, stairs, lecture halls. |
| **RealMAN** | `Audio-WestlakeU/RealMAN` | Real multi-channel indoor/outdoor background noises & room recordings | CC BY 4.0 | https://github.com/Audio-WestlakeU/RealMAN | Cafes, offices, cars, streets, kitchens — ideal for crowded-room augmentation. |
| **EigenScape** | Zenodo record `1284156` (Green & Murphy, Univ. of York) | Real acoustic scenes (beach, busy street, park, pedestrian zone, quiet street, shopping centre, train station, woodland) | CC BY 4.0 | https://zenodo.org/records/1284156 | Real public-space background ambiences. |

### 5C. Explicit Reject List for Crowded-Rooms Champion (`DROP` — Never Include in Training)

| Rejected Source | Exact Reason for Rejection | Primary Reference |
|---|---|---|
| **EuroSpeech (18 countries, incl. `greece`, `germany`, `uk`, `denmark`, `estonia`, `croatia`, `sweden`, etc.)** | Explicit commercial bans (`de`, `uk`, `da`), Share-Alike (`et`), or no open license / statutory-only (`el` & 12 others). | Section 4 above |
| **Oyez SCOTUS archives** | `CC BY-NC 4.0` (non-commercial). Use `thelarryproject/scotus` (`supremecourt.gov`) instead. | https://www.oyez.org/ |
| **WHAM! / WHAMR!** | Noise is `CC BY-NC 4.0` (non-commercial) + WSJ0 is proprietary LDC. | https://arxiv.org/abs/1907.01160 |
| **GigaSpeech / GigaSpeech 2** | Click-through access terms restrict use to non-commercial / academic research despite `apache-2.0` metadata tag. | https://github.com/SpeechColab/GigaSpeech |
| **AudioSet** | Google licenses labels `CC BY 4.0` only, **not** the underlying YouTube audio. | https://research.google.com/audioset/ |
| **DNS-Challenge (as a bundle)** | Mixes AudioSet (uncleared YouTube audio) + DEMAND (`CC-BY-SA-3.0` conflict) + Freesound. | https://github.com/microsoft/DNS-Challenge |
| **ESC-50** | Licensed `CC BY-NC 3.0` (non-commercial). | https://github.com/karolpiczak/ESC-50 |
| **FSD50K (unfiltered)** | Mixes `CC-BY-NC` & `Sampling+` Freesound clips; Zenodo card asks commercial users to contact authors. Skip (covered cleanly by MUSAN + RealMAN + EigenScape + BUT ReverbDB). | https://zenodo.org/records/4060432 |
| **People's Speech (`_sa` & NVIDIA Granary-v2 People's Speech labels)** | Contains `CC BY-SA 4.0` items; NVIDIA tagged its derived labels `CC BY-SA 4.0`. Do not use without per-item CC-BY verification & clean re-labeling. | https://huggingface.co/datasets/MLCommons/peoples_speech |
| **OpenSLR 28 `real_rirs_isotropic_noises`** | Bundles RWCP, REVERB 2014, and AIR real-RIR databases whose upstream terms are not uniformly Apache-2.0. Use `simulated_rirs` + BUT ReverbDB + RealMAN instead. | https://www.openslr.org/28/ |
| **Sber (`GigaAM`, `Golos`, `Dusha`) & Russian state sites (`duma.gov.ru`, `kremlin.ru`, `government.ru`, `council.gov.ru`)** | Banned by Mik's explicit policy (`Sber and Russian state sources, no`); Golos/Dusha also carry Sber custom Share-Alike clauses. | `legal-lens.md`, `data-licenses.md` |
| **SOVA RuYoutube** | SOVA cannot grant CC-BY over third-party YouTube videos it does not own. | https://github.com/sovaai/sova-dataset |
| **CS-YODAS / CS-FLEURS / TED-LIUM 3 / mTEDx / HParl** | `CC BY-NC` or `CC BY-NC-ND` (evaluation only, never training). | `data-licenses.md`, `data-russian-2.md` |
