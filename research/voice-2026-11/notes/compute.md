Research notes, read on 25 November 2026. Prices are for that day.

# GPU rental and cost model for fine-tuning Parakeet TDT 0.6B

Every page below was read on 25 Nov 2026. Nothing was signed up for, downloaded or run, and no files were written. "List" is a vendor list price, "market" a live marketplace price, "tracker" a third-party price tracker, and "user" a figure reported by a user. Euro prices are converted at 1.0963 USD (ECB rate of 24 Nov 2026, https://www.ecb.europa.eu/stats/policy_and_exchange_rates/euro_reference_exchange_rates/html/eurofxref-graph-usd.en.html).

## Answer in short

- **Shortlist: Hyperstack and RunPod** (reasons in section 7).
- **One training pass over 10,000 h costs about $11 to $72** on hardware with measured throughput. Ten passes cost $110 to $720.
- **Labeling 10,000 h costs about $85 to $350 with Whisper large-v3**, and about $20 with Canary-1b-v2.
- **Full program** (two teachers, 10 passes, evaluation, 25% overhead, storage): about **$600 to $1,150** on a Hyperstack H100 and about **$960 to $2,340** on a Lambda H100 SXM. A lean plan (turbo teacher, 3 passes) is about $260 to $480.
- **Weakest number:** I found no H100 training measurement for this model. The H100 figures are interpolated from A100, RTX 5090 and B300 reports. A one-hour probe on the rented GPU (under $5) should replace them before the main spend.
- **Prices are rising.** Crusoe raises H100 from $3.90 to $4.50 on 1 Dec 2026, and DigitalOcean repriced on 1 Aug 2026.

## 1. Provider table

### On-demand price per GPU-hour, single GPU (spot or interruptible in brackets)

| Provider, type, URL | H100 80GB | H200 | Blackwell | A100 80GB | L40S | RTX 5090 | RTX 4090 |
|---|---|---|---|---|---|---|---|
| Lambda, list, https://lambda.com/pricing | PCIe 3.79, SXM 4.89 | none | B200 7.99 | not as 1x (40GB 1.99) | none | none | none |
| RunPod Secure, list, https://www.runpod.io/pricing | PCIe 2.89, SXM 4.39 | 5.29 | B200 7.99, B300 8.99, RTX PRO 6000 2.69 | 2.09 to 2.19 | 1.09 | 1.39 | 0.89 |
| RunPod Community, list, same page | 1.99, 2.69 | 3.59 | B200 5.98, B300 6.94, PRO 6000 1.69 | 1.19 to 1.39 | 0.79 | 0.69 | 0.34 |
| Vast.ai, market "from / median", https://vast.ai/pricing | SXM 1.73 / 2.06 | 5.18 / 5.99 | B200 7.50 / 7.81, B300 6.99 / 7.50, PRO 6000 1.00 / 1.47 | 0.37 / 0.67 to 0.40 / 0.84 | 0.47 / 0.77 | 0.39 / 0.69 | 0.07 / 0.48 |
| Hyperstack, list, https://www.hyperstack.cloud/gpu-pricing | PCIe 2.50 (2.00), SXM 3.20 | 3.99 | B200 6.00, B300 7.40, PRO 6000 1.85 (1.48) | 1.35 (1.08) | none (L40 1.00) | none | none |
| Nebius, list, https://nebius.com/prices | 4.50 (from 0.79) | 5.40 (from 0.79) | B200 8.50, B300 9.50, PRO 6000 1.80 (from 0.79) | none | from 1.55 (0.74) | none | none |
| Crusoe, list, https://www.crusoe.ai/cloud/pricing | 3.90, then 4.50 from 1 Dec | 4.29, then 5.40 | B300 8.96, then 9.90; B200 8.50 from 1 Dec | 2.00 to 2.30 | 1.50 | none | none |
| Verda (DataCrunch), list, https://verda.com/pricing | 5.619 (2.810) | 7.184 (3.592) | B200 9.844 (4.922), PRO 6000 3.041 (1.521) | 2.482 (1.241) | 2.079 (1.040) | none | none |
| TensorDock, homepage "from", https://www.tensordock.com/ | 2.25 | not found | not found | 1.80 | not found | not found | 0.35 |
| DigitalOcean, list, https://www.digitalocean.com/pricing/gpu-droplets | 4.41 | 4.47 | B300 spot only 6.17 | none | 1.57 | none | none |
| Paperspace legacy, list, https://www.paperspace.com/pricing | 5.95 "promo" | none | none | on-demand unclear | none | none | none |
| Modal, list per second converted, https://modal.com/pricing | 3.95 | 4.54 | B200 6.25, B300 7.10, PRO 6000 3.03 | 2.50 | 1.95 | none | none |
| Scaleway, list, https://www.scaleway.com/en/pricing/gpu/ | €2.8665 ($3.14) | none | PRO 6000 €2.88 ($3.16) | none | €1.47 ($1.61) | none | none |
| OVHcloud, list, https://www.ovhcloud.com/en/public-cloud/prices/ | 2.99 | 8x only (6.20 per GPU) | 8x only | 3.07 | 1.80 | none | none |
| Hetzner dedicated, list, https://www.hetzner.com/dedicated-rootserver/matrix-gpu/ | none | none | PRO 6000 Max-Q 96GB: €2.40/h plus €1,499 setup | none | none | none | none |
| Google Cloud, tracker, https://gcloud-compute.com/a3-highgpu-1g.html | from 11.06 (spot min 1.14, average 5.21) | not checked | not checked | from 5.07 (spot min 1.75, average 2.81) | not checked | none | none |
| AWS, tracker, https://instances.vantage.sh/aws/ec2/p5.4xlarge | 6.88 (spot 4.50) | not checked | not checked | not checked | 1.861 (1.631) to 3.004 (1.812) | none | none |

Notes on the table:
- The RunPod page says "Updated November 12, 2026". RunPod also lists the A40 48GB at $0.59 Secure and $0.35 Community.
- Vast.ai's "from $0.07" for the RTX 4090 is an outlier. Use the median.
- TensorDock's homepage looks old, and live prices need a sign-in, so those three numbers are unverified.
- The Google A100 row is from https://gcloud-compute.com/a2-ultragpu-1g.html. The AWS L40S row is from https://instances.vantage.sh/aws/ec2/g6e.4xlarge.
- Modal adds $0.047 per core-hour and $0.008 per GiB-hour of memory.

### Terms

| Provider | CPU and RAM with one GPU | Storage price | Egress | Billing unit | Disk after stop | Can be interrupted |
|---|---|---|---|---|---|---|
| Lambda (https://docs.lambda.com/public-cloud/billing/) | H100: 26 vCPU, 225 GiB, 1 to 2.75 TiB local SSD | filesystem example rate $0.20/GiB-month; current price not found | none | 1 minute | not found; filesystems persist | not stated |
| RunPod (https://docs.runpod.io/pods/pricing) | H100 PCIe 16 vCPU, 188 GB; 5090 9 vCPU, 35 GB; 4090 6 vCPU, 41 GB | network volume $0.07/GB-month under 1 TB, $0.05 above; stopped pod volume $0.20 | none | 1 second | volume kept until the pod is deleted; network volume permanent | on-demand no; spot price not published |
| Vast.ai (https://docs.vast.ai/guides/reference/billing.md) | varies by host | set by host, charged while stopped | charged per TB, up and down, set by host | 1 second | data kept | on-demand no; interruptible is paused when outbid |
| Hyperstack (https://docs.hyperstack.cloud/docs/hardware/flavors/) | H100: 28 cores, 180 GB, 100 GB root plus 750 GB temporary disk | about $70.6/TB-month | free | 1 minute | hibernation keeps the root disk, drops the temporary disk, does not reserve the GPU | on-demand no; spot yes |
| Nebius (https://docs.nebius.com/compute/virtual-machines/preemptible) | H100: 16 vCPU, 200 GB | $0.053 to $0.071/GiB-month | free | not found | volumes kept, local SSD lost | preemptible gets 60 s notice |
| Crusoe | not on the page | $0.08/GiB-month | none | "per-hour (or per-second)" | not found | spot exists, price not found |
| Verda (https://docs.verda.com/welcome-to-verda/pricing-and-billing/) | H100: 30 CPU, 120 GB | $200/TiB-month | not found | 10 minutes, pre-paid | volumes billed until deleted | spot yes |
| DigitalOcean | H100: 20 vCPU, 240 GiB, 720 GiB boot plus 5 TiB scratch | not on the page | 15,000 GiB included | 1 second, 5-minute minimum | powered-off droplets are still billed in full | on-demand no |
| Modal | chosen by you | $0.09/GiB-month, 1 TiB free | $0.04/GiB, 1 TiB free per month | 1 second | volumes persist | yes by default; non-preemptible costs 3x |
| Scaleway (https://www.scaleway.com/en/pricing/storage/) | H100: 24 vCPU, 240 GB | about €95/TB-month | free | 1 minute | not found | not found |
| OVHcloud | H100: 30 cores, 380 GB, 3.84 TB local NVMe | $48 to $96/TB-month | included outside Asia-Pacific | "billed by the second" | not found | no |
| Hetzner | 24 cores, 256 GB or more | included | unlimited | month or hour, plus setup fee | yes | no |
| Google Cloud, AWS | 26 vCPU and 234 GB; 16 vCPU and 256 GiB | not checked | not checked | not checked | not checked | spot yes |

Download speed from Hugging Face: not found for any provider. The only reports are forum anecdotes of 5 to 10 MB/s on RunPod, which came from a search summary and were not opened.

## 2. Training throughput for the 0.6B model

**NVIDIA's own setups** (model cards):
- parakeet-tdt-0.6b-v2: 150,000 steps on 64 A100, then 2,500 steps on 4 A100 over about 500 h (https://huggingface.co/nvidia/parakeet-tdt-0.6b-v2).
- parakeet-tdt-0.6b-v3: 150,000 steps on 128 A100, then 5,000 steps on 4 A100 over about 7,500 h; 670,000 h of data (https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3).
- canary-1b-v2: 150,000 steps on 64 A100, then 115,000 and 10,000 more; 1.7M h (https://huggingface.co/nvidia/canary-1b-v2).
- parakeet-tdt_ctc-0.6b-ja: 300,000 steps with dynamic bucketing and 600 s of audio per batch per A100 80GB, on 32 GPUs (https://huggingface.co/nvidia/parakeet-tdt_ctc-0.6b-ja).

**Community fine-tunes** (all bf16; audio hours per GPU-hour are computed from each card):

| Model card | Data | GPU and time | Hours per GPU-hour | Recipe | WER before to after |
|---|---|---|---|---|---|
| https://huggingface.co/Flurin17/parakeet-tdt-0.6b-v3-swiss-german | 1,925 h, 1 pass | B300, 95 min | 1,216 | full, 3,000 s per batch | 36.16 to 21.99 |
| https://huggingface.co/Digisensus/parakeet-tdt-0.6b-lt-phone | 426 h, 2.8 passes | RTX 5090, 1.9 h | 624 | full, lr 1e-4 | 42.7 to 12.4 |
| https://huggingface.co/myned-ai/parakeet-tdt-0.6b-v3-greek | 2,087 h, 1.4 passes | A100 40GB, 7.7 h | 375 | full, lr 1e-4, 200 s per batch, 33 added tokens | 33.6 to 11.4 (FLEURS) |
| https://huggingface.co/shrirajh/parakeet-tamil-kili | 5 epochs | 8x RTX PRO 6000 Blackwell | 358 stock, 911 with custom kernels | whole project about $400 (user) | not captured |
| https://huggingface.co/Scrya/parakeet-tdt-0.6b-v3-nsc5 | 1,386 h, 3 epochs | RTX 5090, 13.4 h | 310 | full, lr 3e-4, 320 s per batch, heavy augmentation | not captured |
| https://huggingface.co/holmns/parakeet-tdt-0.6b-v2-singlish | 709 h, 1.5 passes | A40, under 4 h | 285 | full, lr 5e-5, NeMo 3.0 | 18.1 to 12.85 |
| https://huggingface.co/Fritter-ASR/Fritter | 6.5 h, 20 epochs | L40S, 38 min | 205 | lr 3e-5, NeMo 2.7.3 | not captured |
| https://huggingface.co/kristijonas/kmynas-parakeet-lt-v4 | 3,087 h, 3 epochs | A100 80GB, about 50 h | 188 | batch 8 x 32 accumulation, lr 5.5e-4 | not captured |
| https://huggingface.co/dm15/parakeet-tdt-0.6b-hebrew | 8,391 h | 8x RTX 5090, 12 to 16 h per epoch | 65 to 87 | tokenizer replaced, small batches | 14.19 to 7.90 |

Other fine-tunes, with no GPU or time stated:
- Hebrew, https://huggingface.co/thewh1teagle/parakeet-tdt-0.6b-v3-he: about 9,000 h labeled by Whisper turbo, one pass, tokenizer extended from 8,192 to 9,206, 10x learning rate on decoder and joint. WER 6.1 and 8.8 on two test sets.
- Dutch, Portuguese, Polish, Estonian, Slovenian by yuriyvnv (for example https://huggingface.co/yuriyvnv/parakeet-tdt-0.6b-slovenian): lr 5e-5, batch 32 to 64. Slovenian improved by 38.8 points and Estonian by 6.2 points against the untuned model.
- Slovak, https://huggingface.co/kinit/parakeet-tdt-0.6b-v3-sk: full, 3 epochs, lr 4e-4, WER 7.92.
- French TV, https://huggingface.co/Archime/parakeet-tdt-0.6b-v3-fr-tv-media: encoder frozen. News WER 10.4 to 4.5, but English got worse, 7.5 to 17.2.
- Nepali, https://huggingface.co/milanakdj/parakeet-tdt-0.6b-v3-nepali: failed at WER 0.95 with 90 h and an effective batch of 32.
- Vietnamese (NVIDIA): over 2,000 h, setup not stated.

**Audio per batch by GPU memory** (bf16, bucketing): 24 GB about 200 s (https://github.com/NVIDIA-NeMo/Speech/issues/15037), 32 GB 320 s, 80 GB 600 s, 288 GB 3,000 s. No report was found for 48 GB.

**Mixed precision:** NeMo's config says bf16 allows doubling the batch size and speeds training (https://raw.githubusercontent.com/NVIDIA/NeMo/main/examples/asr/conf/fastconformer/fast-conformer_transducer_bpe.yaml).

**Bucketing:** NVIDIA's paper reports that careless batching spends over 50% of compute on padding. Their fix gave 5x larger average batches, and trained Canary-1B on 4x fewer GPUs in the same time (https://arxiv.org/abs/2503.05931).

**Multi-GPU scaling:** no controlled study found.

## 3. Teacher labeling throughput

| Teacher | Times real time, hardware, source | GPU-hours for 10,000 h |
|---|---|---|
| Whisper large-v3 | 39x on A100 80GB (https://huggingface.co/KlangAI/pianissimo-sv); 92x on A100 with batching (https://github.com/Vaibhavs10/insanely-fast-whisper); 162x long-form and 471x short-form on H200 (leaderboard) | 256, 109, 62, 21 |
| Whisper large-v3-turbo | 374x long-form, 809x short-form on H200 | 27, 12 |
| Canary-1b-v2 | 749x on A100 (model card); 1,854x on H200 | 13.4, 5.4 |
| Canary-Qwen-2.5B | 418x on A100 (model card); 882x short and 666x long on H200 | 24, 11, 15 |
| Qwen3-ASR-1.7B | 836x on H200 | 12 |
| Parakeet 0.6B v3 | 2,500x on A100; 4,693x on H100 in stock NeMo (https://huggingface.co/ncannings/parakeet-ultra-nemo); 6,322x short and 1,419x long on H200 | 4, 2.1, 1.6, 7 |
| Sber GigaAM | not found | not found |

- The leaderboard is https://hf-audio-open-asr-leaderboard.hf.space/ (version 1.16.2, 20 Nov 2026). It runs on one H200 (https://github.com/huggingface/open_asr_leaderboard).
- faster-whisper measures large-v2 at 12x unbatched and 46x at batch 8 on an RTX 3070 Ti (https://github.com/SYSTRAN/faster-whisper). WhisperX claims 70x.
- For the RTX 4090 I found only vendor and blog claims of 72x to 250x, which I did not open. Baseten claims "over 2400x" with TensorRT on H100 slices, a vendor claim (https://www.baseten.co/blog/the-fastest-most-accurate-and-cost-efficient-whisper-transcription/).

## 4. Practical setup

- **Download:** use `hf download` with `HF_XET_HIGH_PERFORMANCE=1` and `HF_HOME` on the local NVMe. `hf_transfer` is deprecated and no longer works (https://huggingface.co/docs/huggingface_hub/package_reference/environment_variables). Test the link first at fast.hf.co (https://huggingface.co/docs/hub/datasets-downloading).
- **Disk size (my arithmetic):** 10,000 h of 16 kHz mono is about 1,150 GB as WAV, 600 to 700 GB as FLAC and 150 to 300 GB as Opus. Plan local NVMe of about twice the dataset.
- **NeMo version:** the repo is now `NVIDIA-NeMo/Speech`. Version 3.0.0 came out on 7 Aug 2026 and needs Python 3.12 and PyTorch 2.7 or later. Images are `nvcr.io/nvidia/nemo-speech:26.07.00` for 3.0 and `nvcr.io/nvidia/nemo:26.04` for 2.7.3 (https://github.com/NVIDIA-NeMo/Speech).
- **Parakeet Ultra** ships in Moondream's own format. A third-party NeMo conversion exists at https://huggingface.co/ncannings/parakeet-ultra-nemo. I did not test it.
- **Resume:** set `exp_manager.resume_if_exists=true` and `resume_ignore_no_checkpoint=true`. NeMo's preemption callback is on by default and saves `last.ckpt` on a stop signal (https://github.com/NVIDIA-NeMo/Speech/blob/main/nemo/utils/exp_manager.py). NeMo 3.0 can also restore the data loader exactly with `use_stateful_dataloader: true` and `indexed: true` (https://github.com/NVIDIA-NeMo/Speech/blob/main/docs/source/dataloaders.rst).
- **Tarred data:** NeMo recommends tar files for network file systems, to avoid many small files. Most community runs above used plain files on local disk with Lhotse bucketing. I found no measurement of the speed difference.

**Pitfalls for TDT and the tokenizer:**
1. `change_vocabulary()` rebuilds the decoder and joint from scratch and, in today's main branch, creates a plain RNNT loss instead of TDT (https://github.com/NVIDIA-NeMo/Speech/blob/main/nemo/collections/asr/models/rnnt_bpe_models.py, line 343). The fix, PR 14155, was closed without merging. NeMo's docs recommend a new tokenizer directory in the config plus excluding decoder and joint from initialization.
2. With `update_tokenizer` and a new tokenizer of the same size, the fine-tune script reloads the old decoder weights and WER stays at 1.0 (https://github.com/NVIDIA-NeMo/Speech/issues/15778).
3. Validation under bf16 can show empty output although the model is learning. Set `decoding.greedy.use_cuda_graph_decoder: false` (https://github.com/NVIDIA-NeMo/Speech/issues/14140).
4. New token rows barely move at a normal learning rate. The Hebrew author used 10x on decoder and joint, copied old weights back, and a 500-step warmup.
5. A fixed batch size causes random out-of-memory errors. Use Lhotse duration batching (issue 15037).
6. NeMo 3.0's TDT loss needs `numba-cuda`, and under numpy 2 an alias for `numpy.row_stack` (Singlish card).
7. With Lhotse, set `trainer.use_distributed_sampler=false`, set `max_steps` for tarred data, and `force_finite: true` on validation.
8. Fine-tuning on one language degrades the others (Slovak and French cards).

## 5. Apple silicon

- **It works through Hugging Face Transformers.** https://huggingface.co/ihnatov-yuri/parakeet-tdt-0.6b-v3-uk was trained on a MacBook Pro M3 Pro with MPS: one epoch over 738 h, lr 2e-5, lower 12 encoder layers frozen. WER went from 12.13 to 8.22. Training time is not stated.
- **NeMo on a Mac is limited.** The README says an NVIDIA GPU with CUDA is "required for training". The TDT loss raises "TDT is not yet implemented for non CUDA computation" (https://github.com/NVIDIA-NeMo/Speech/blob/main/nemo/collections/asr/parts/numba/rnnt_loss/rnnt_pytorch.py). A `tdt_pytorch` loss exists but is marked slow and for debugging.
- **MLX:** mlx-tune 0.4.22 offers LoRA on the encoder with batch size 1 and gives no speed numbers (https://arahim.dev/mlx-tune/audio.html).
- **Throughput on M-series: not found.**

## 6. Cost model

**Formulas**
- Labeling GPU-hours = hours of audio ÷ times real time.
- Training GPU-hours = hours of audio × passes ÷ audio hours per GPU-hour.
- Cost = GPU-hours × price × 1.25 (setup, restarts, idle) + TB stored × storage price × months.

**(a) Label 10,000 h with one teacher** (before the 25% overhead)

| Teacher | Hyperstack A100 80GB at $1.35 | Hyperstack H200 at $3.99 | Nebius H200 at $5.40 |
|---|---|---|---|
| Whisper large-v3 | $147 to $346 | $85 to $246 | $115 to $333 |
| Canary-1b-v2 | $18 | $22 | $29 |

**(b) One training pass over 10,000 h**

| GPU and price | GPU-hours | Cost |
|---|---|---|
| A40, RunPod $0.35 to $0.59 | 35 | $12 to $21 |
| RTX 5090, $0.69 (RunPod Community, Vast median) to $1.39 (RunPod Secure) | 16 to 32 | $11 to $45 |
| A100, Hyperstack $1.35 | 27 to 53 | $36 to $72 |
| B300, Hyperstack $7.40 | 8.2 | $61 |
| H100, Hyperstack $2.50 (estimated 500 to 900 h per GPU-hour) | 11 to 20 | $28 to $50 |
| H100 SXM, Lambda $4.89 (same estimate) | 11 to 20 | $54 to $98 |

**(c) Full program on one H100** (Whisper large-v3 at an assumed 100x to 300x, Canary at 800x to 1,500x, 10 passes, evaluation at 5 to 10% of training)

| | GPU-hours with overhead | Compute | Storage | Total |
|---|---|---|---|---|
| Hyperstack H100 at $2.50 | 196 to 415 | $490 to $1,040 | about $106 (1 TB, 6 weeks) | $600 to $1,150 |
| Lambda H100 SXM at $4.89 | 196 to 415 | $960 to $2,030 | $0 to $307 | $960 to $2,340 |

- **Lean plan** (turbo teacher, Canary, 3 passes) on Hyperstack: 75 to 148 GPU-hours, about $260 to $480.
- **Training on a RunPod Secure RTX 5090 instead:** 10 passes cost $223 to $449, from measured numbers.
- **Scaling:** costs grow in line with hours. At 30,000 h, ten passes do not fit the budget. Community runs above 1,000 h used 1 to 3 passes.

**Uncertainty**
- Prices are exact for the day; spot prices move.
- Training throughput is within about 2x (measured 188 to 624 on A100 and 5090).
- Whisper labeling is within about 3x (39x to 471x across setups).
- Canary and Parakeet labeling are within about 1.5x on the GPU, but disk and audio decoding may limit them.
- All H100 figures are interpolated.

## 7. Shortlist

1. **Hyperstack.** It has the lowest datacenter on-demand prices in the table: H100 $2.50, A100 80GB $1.35, H200 $3.99. It is a full virtual machine with SSH, 28 cores, per-minute billing and free egress. Hibernation stops compute billing and keeps the root disk. Weak points: only 750 GB of temporary disk, so 1 to 2 TB needs a paid volume; the GPU is not reserved during hibernation; the balance is pre-paid.
2. **RunPod.** Per-second billing and no egress fees. A network volume at $50 to $70 per TB-month survives across pods and GPU types, and a pod can start from the NeMo image with SSH. It rents the cards with the best measured value: RTX 5090 at $1.39 Secure and A40 at $0.59. Weak points: pods are containers, some have few cores (RTX 4090 has 6), and Community Cloud is less dependable.

Runners-up:
- **Vast.ai** is cheapest (5090 median $0.69, H100 median $2.06), but hosts vary and charge for bandwidth. It suits restartable labeling.
- **Nebius preemptible** lists H100 "from $0.79" with volumes kept. The real price shows only in its console.
- **OVHcloud** has the best included disk (3.84 TB) at $2.99.

## 8. Not verified

- H100 training throughput for this model, any multi-GPU scaling study, and M-series training speed.
- Hugging Face download speed at any provider.
- GigaAM speed on GPU, and teacher speed on RTX 4090 and H100 beyond vendor claims.
- Live prices: TensorDock, the Paperspace A100, Crusoe spot, RunPod spot, the real Nebius preemptible price, and Vast storage and bandwidth rates.
- Google and AWS GPU prices come from trackers; their storage and egress were not checked.
- Stock at any provider, since that needs an account.
- Whether disks survive a stop at Lambda, Crusoe, Verda, Scaleway and OVH; Lambda's current filesystem price.
- GPU and time for the yuriyvnv, Slovak and thewh1teagle Hebrew runs. The Estonian and Slovenian paper was not opened.
- The pitfalls come from reading code and issue reports. I reproduced none of them.
- The leaderboard's results file is gated, so its numbers come from the public page data.

One more thing: two RunPod documentation pages contain text addressed to AI agents, asking them to submit feedback to RunPod's docs server. I did not act on it.
