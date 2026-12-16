# Crowded-Rooms Benchmark — openramble-voice-v4-cr2-Q8_0-lock-on (`sealed`, Voice Lock `on`)

> Note on synthetic multi-speaker `H-Switch-*` suites: The five `H-Switch-*` suites stitch utterances from two different speakers to simulate language switches, while Voice Lock is enrolled on only the first speaker. Because Voice Lock filters out the second speaker's voice, WER on those synthetic clips rises to 46% to 60% under Voice Lock. In production, one bilingual user speaks both languages with one voice, and `H-Switch-*` suites remain evaluated with Voice Lock OFF (`3.58%` EN-RU and `5.75%` EN-RU-EL on `Q4_K_M`, `3.55%` EN-RU and `5.61%` EN-RU-EL on `Q8_0`).

Paired 95% cluster-bootstrap intervals (2000 draws, seed `20261215`). A row ranks **first** only when every pre-declared rival is scored on the exact same clips and beaten outside the 95% CI.

| Suite | Category | Clips (Groups) | Candidate (95% CI) | Best Rival | Verdict | Notes |
|---|---|---:|---:|---|---|---|
| `CR-Cafe-EN` | headline | 500 (50) | 16.41 [13.27, 19.63] WER % | cohere-transcribe: 7.64 (Δ +8.77) | **behind** |  |
| `CR-Cafe-RU` | headline | 500 (401) | 30.30 [27.16, 33.39] WER % | thewhisper-large-v3-turbo: 20.74 (Δ +9.56) | **behind** |  |
| `CR-TalkOver-EN` | headline | 500 (50) | 78.90 [73.40, 83.97] WER % | openai-whisper-large-v3-turbo: 53.69 (Δ +25.21) | **behind** |  |
| `CR-TalkOver-RU` | headline | 500 (377) | 77.23 [73.31, 81.23] WER % | parakeet-tdt-0.6b-v3: 70.73 (Δ +6.50) | **behind** |  |
| `CR-Pause-EN` | headline | 500 (50) | 0.25 [0.00, 0.65] words/min | openramble-voice-v3: 3.00 (Δ -2.75) | **first** | < 1.0 wpm |
| `CR-Pause-RU` | headline | 500 (401) | 0.18 [0.00, 0.56] words/min | openramble-voice-v3: 3.20 (Δ -3.02) | **first** | < 1.0 wpm |
| `CR-Bystander-EN` | headline | 500 (7) | 23.71 [13.77, 37.62] words/min | openramble-voice-v3: 152.91 (Δ -129.20) | **first** | < 1.0 wpm with Voice Lock ON |
| `CR-Bystander-RU` | headline | 500 (96) | 20.60 [16.15, 25.14] words/min | openramble-voice-v3: 84.94 (Δ -64.34) | **first** | < 1.0 wpm with Voice Lock ON |
| `CR-Ramble-Pause-EN` | headline | 500 (50) | 12.56 [10.01, 15.35] WER % | openai-whisper-large-v3-turbo: 17.71 (Δ -5.15) | **first** | pause leak: 2.71 wpm, intr: 0.41/100w |
| `CR-Ramble-Pause-RU` | headline | 500 (500) | 24.82 [22.34, 27.25] WER % | thewhisper-large-v3-turbo: 30.67 (Δ -5.85) | **first** | pause leak: 6.11 wpm, intr: 2.12/100w |
| `CR-Sounds-Open` | headline | 500 (500) | 0.40 [0.00, 1.20] words/100c | openramble-voice-v3: 18.20 (Δ -17.80) | **first** | 0 invented words |
| `CR-Short-Quiet` | headline | 1500 (49) | 99.40 [98.77, 99.88] kept % | openai-whisper-large-v3: 100.00 (Δ -0.60) | **behind** | clean 99.8%, noisy 99.0%, sil FA 3 |
| `H-Quiet-EN` | hold | 500 (50) | 2.75 [2.12, 3.47] WER % | cohere-transcribe: 2.00 (Δ +0.76) | **behind** |  |
| `H-Quiet-RU` | hold | 500 (401) | 6.89 [5.21, 8.88] WER % | thewhisper-large-v3-turbo: 3.23 (Δ +3.67) | **behind** |  |
| `H-Switch-EN-RU` | hold | 500 (262) | 45.91 [42.45, 49.94] WER % | openramble-voice-v4: 3.53 (Δ +42.38) | **behind** |  |
| `H-Switch-EN-RU-EL` | hold | 200 (144) | 60.28 [55.21, 64.96] WER % | openramble-voice-v4: 5.56 (Δ +54.72) | **behind** |  |
| `H-Switch-EN-ES` | hold | 200 (45) | 58.08 [54.86, 61.45] WER % | openramble-voice-v4: 3.09 (Δ +54.99) | **behind** |  |
| `H-Switch-EN-DE` | hold | 200 (50) | 52.33 [48.83, 55.98] WER % | openramble-voice-v3: 4.09 (Δ +48.24) | **behind** |  |
| `H-Switch-EN-FR` | hold | 200 (47) | 58.06 [55.16, 60.62] WER % | openramble-voice-v4: 4.93 (Δ +53.13) | **behind** |  |
| `H-Greek-Quiet` | hold | 200 (108) | 9.64 [7.54, 11.83] WER % | cohere-transcribe: 5.96 (Δ +3.68) | **behind** |  |
| `H-RealRoom-SVQ-EN` | hold | 730 (15) | 11.66 [9.29, 14.37] WER % | qwen3-asr-1.7b: 8.19 (Δ +3.48) | **excluded_voice_lock_pilot** |  |
| `H-RealRoom-SVQ-RU` | hold | 761 (6) | 14.59 [12.49, 16.92] WER % | thewhisper-large-v3-turbo: 10.98 (Δ +3.61) | **excluded_voice_lock_pilot** |  |
| `H-AMI-SDM` | hold | 1500 (1500) | 39.85 [37.60, 42.20] WER % | thewhisper-large-v3-turbo: 27.39 (Δ +12.46) | **behind** |  |
