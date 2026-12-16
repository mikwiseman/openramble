# Crowded-Rooms Benchmark — openramble-voice-v4-cr2-Q4_K_M-lock-on (`sealed`, Voice Lock `on`)

> Note on synthetic multi-speaker `H-Switch-*` suites: The five `H-Switch-*` suites stitch utterances from two different speakers to simulate language switches, while Voice Lock is enrolled on only the first speaker. Because Voice Lock filters out the second speaker's voice, WER on those synthetic clips rises to 46% to 60% under Voice Lock. In production, one bilingual user speaks both languages with one voice, and `H-Switch-*` suites remain evaluated with Voice Lock OFF (`3.58%` EN-RU and `5.75%` EN-RU-EL on `Q4_K_M`, `3.55%` EN-RU and `5.61%` EN-RU-EL on `Q8_0`).

Paired 95% cluster-bootstrap intervals (2000 draws, seed `20261215`). A row ranks **first** only when every pre-declared rival is scored on the exact same clips and beaten outside the 95% CI.

| Suite | Category | Clips (Groups) | Candidate (95% CI) | Best Rival | Verdict | Notes |
|---|---|---:|---:|---|---|---|
| `CR-Cafe-EN` | headline | 500 (50) | 17.16 [13.90, 20.36] WER % | cohere-transcribe: 7.64 (Δ +9.52) | **behind** |  |
| `CR-Cafe-RU` | headline | 500 (401) | 32.32 [29.20, 35.49] WER % | thewhisper-large-v3-turbo: 20.74 (Δ +11.58) | **behind** |  |
| `CR-TalkOver-EN` | headline | 500 (50) | 78.90 [72.98, 84.06] WER % | openai-whisper-large-v3-turbo: 53.69 (Δ +25.21) | **behind** |  |
| `CR-TalkOver-RU` | headline | 500 (377) | 76.23 [72.24, 80.16] WER % | parakeet-tdt-0.6b-v3: 70.73 (Δ +5.50) | **behind** |  |
| `CR-Pause-EN` | headline | 500 (50) | 0.19 [0.00, 0.50] words/min | openramble-voice-v3: 3.00 (Δ -2.81) | **first** | < 1.0 wpm |
| `CR-Pause-RU` | headline | 500 (401) | 0.27 [0.00, 0.73] words/min | openramble-voice-v3: 3.20 (Δ -2.93) | **first** | < 1.0 wpm |
| `CR-Bystander-EN` | headline | 500 (7) | 23.55 [13.71, 37.49] words/min | openramble-voice-v3: 152.91 (Δ -129.36) | **first** | < 1.0 wpm with Voice Lock ON |
| `CR-Bystander-RU` | headline | 500 (96) | 20.41 [15.87, 25.04] words/min | openramble-voice-v3: 84.94 (Δ -64.53) | **first** | < 1.0 wpm with Voice Lock ON |
| `CR-Ramble-Pause-EN` | headline | 500 (50) | 12.77 [10.12, 15.62] WER % | openai-whisper-large-v3-turbo: 17.71 (Δ -4.93) | **first** | pause leak: 2.23 wpm, intr: 0.34/100w |
| `CR-Ramble-Pause-RU` | headline | 500 (500) | 26.05 [23.51, 28.54] WER % | thewhisper-large-v3-turbo: 30.67 (Δ -4.62) | **first** | pause leak: 5.80 wpm, intr: 2.02/100w |
| `CR-Sounds-Open` | headline | 500 (500) | 0.00 [0.00, 0.00] words/100c | openramble-voice-v3: 18.20 (Δ -18.20) | **first** | 0 invented words |
| `CR-Short-Quiet` | headline | 1500 (49) | 99.30 [98.67, 99.81] kept % | openai-whisper-large-v3: 100.00 (Δ -0.70) | **behind** | clean 99.8%, noisy 98.8%, sil FA 3 |
| `H-Quiet-EN` | hold | 500 (50) | 2.73 [2.07, 3.46] WER % | cohere-transcribe: 2.00 (Δ +0.74) | **behind** |  |
| `H-Quiet-RU` | hold | 500 (401) | 6.94 [5.30, 8.84] WER % | thewhisper-large-v3-turbo: 3.23 (Δ +3.71) | **behind** |  |
| `H-Switch-EN-RU` | hold | 500 (262) | 45.84 [42.37, 49.86] WER % | openramble-voice-v4: 3.53 (Δ +42.31) | **behind** |  |
| `H-Switch-EN-RU-EL` | hold | 200 (144) | 60.15 [55.10, 64.82] WER % | openramble-voice-v4: 5.56 (Δ +54.59) | **behind** |  |
| `H-Switch-EN-ES` | hold | 200 (45) | 58.53 [55.28, 61.78] WER % | openramble-voice-v4: 3.09 (Δ +55.44) | **behind** |  |
| `H-Switch-EN-DE` | hold | 200 (50) | 52.52 [49.03, 56.17] WER % | openramble-voice-v3: 4.09 (Δ +48.43) | **behind** |  |
| `H-Switch-EN-FR` | hold | 200 (47) | 58.06 [55.16, 60.65] WER % | openramble-voice-v4: 4.93 (Δ +53.13) | **behind** |  |
| `H-Greek-Quiet` | hold | 200 (108) | 10.66 [8.40, 13.03] WER % | cohere-transcribe: 5.96 (Δ +4.70) | **behind** |  |
| `H-RealRoom-SVQ-EN` | hold | 730 (15) | 11.72 [9.43, 14.41] WER % | qwen3-asr-1.7b: 8.19 (Δ +3.53) | **excluded_voice_lock_pilot** |  |
| `H-RealRoom-SVQ-RU` | hold | 761 (6) | 15.58 [13.54, 17.82] WER % | thewhisper-large-v3-turbo: 10.98 (Δ +4.60) | **excluded_voice_lock_pilot** |  |
| `H-AMI-SDM` | hold | 1500 (1500) | 40.40 [38.12, 42.74] WER % | thewhisper-large-v3-turbo: 27.39 (Δ +13.01) | **behind** |  |
