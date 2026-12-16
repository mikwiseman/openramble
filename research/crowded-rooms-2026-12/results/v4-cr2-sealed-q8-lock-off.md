# Crowded-Rooms Benchmark — openramble-voice-v4-cr2-Q8_0 (`sealed`, Voice Lock `off`)

Paired 95% cluster-bootstrap intervals (2000 draws, seed `20261215`). A row ranks **first** only when every pre-declared rival is scored on the exact same clips and beaten outside the 95% CI.

| Suite | Category | Clips (Groups) | Candidate (95% CI) | Best Rival | Verdict | Notes |
|---|---|---:|---:|---|---|---|
| `CR-Cafe-EN` | headline | 500 (50) | 13.33 [10.71, 16.05] WER % | cohere-transcribe: 7.64 (Δ +5.69) | **behind** |  |
| `CR-Cafe-RU` | headline | 500 (401) | 25.65 [23.04, 28.37] WER % | thewhisper-large-v3-turbo: 20.74 (Δ +4.91) | **behind** |  |
| `CR-TalkOver-EN` | headline | 500 (50) | 76.69 [70.61, 82.21] WER % | openai-whisper-large-v3-turbo: 53.69 (Δ +23.00) | **behind** |  |
| `CR-TalkOver-RU` | headline | 500 (377) | 76.59 [72.50, 80.82] WER % | parakeet-tdt-0.6b-v3: 70.73 (Δ +5.86) | **behind** |  |
| `CR-Pause-EN` | headline | 500 (50) | 3.88 [2.25, 5.65] words/min | openramble-voice-v3: 3.00 (Δ +0.88) | **level** | < 1.0 wpm |
| `CR-Pause-RU` | headline | 500 (401) | 4.41 [2.40, 6.82] words/min | openramble-voice-v3: 3.20 (Δ +1.21) | **level** | < 1.0 wpm |
| `CR-Bystander-EN` | headline | 500 (7) | 144.26 [128.61, 160.78] words/min | openramble-voice-v3: 152.91 (Δ -8.65) | **first** | < 1.0 wpm with Voice Lock ON |
| `CR-Bystander-RU` | headline | 500 (96) | 81.13 [77.95, 84.28] words/min | openramble-voice-v3: 84.94 (Δ -3.81) | **first** | < 1.0 wpm with Voice Lock ON |
| `CR-Ramble-Pause-EN` | headline | 500 (50) | 19.88 [17.78, 21.92] WER % | openai-whisper-large-v3-turbo: 17.71 (Δ +2.17) | **behind** | pause leak: 37.61 wpm, intr: 5.69/100w |
| `CR-Ramble-Pause-RU` | headline | 500 (500) | 30.75 [28.61, 33.17] WER % | thewhisper-large-v3-turbo: 30.67 (Δ +0.08) | **level** | pause leak: 21.88 wpm, intr: 7.61/100w |
| `CR-Sounds-Open` | headline | 500 (500) | 11.00 [1.40, 27.80] words/100c | openramble-voice-v3: 18.20 (Δ -7.20) | **level** | 0 invented words |
| `CR-Short-Quiet` | headline | 1500 (49) | 99.90 [99.64, 100.00] kept % | openai-whisper-large-v3: 100.00 (Δ -0.10) | **level** | clean 100.0%, noisy 99.8%, sil FA 76 |
| `H-Quiet-EN` | hold | 500 (50) | 2.74 [2.11, 3.46] WER % | cohere-transcribe: 2.00 (Δ +0.75) | **behind** |  |
| `H-Quiet-RU` | hold | 500 (401) | 4.64 [3.85, 5.53] WER % | thewhisper-large-v3-turbo: 3.23 (Δ +1.42) | **behind** |  |
| `H-Switch-EN-RU` | hold | 500 (262) | 3.55 [3.16, 3.95] WER % | openramble-voice-v4: 3.53 (Δ +0.02) | **level** |  |
| `H-Switch-EN-RU-EL` | hold | 200 (144) | 5.61 [4.82, 6.50] WER % | openramble-voice-v4: 5.56 (Δ +0.05) | **level** |  |
| `H-Switch-EN-ES` | hold | 200 (45) | 3.33 [2.81, 3.84] WER % | openramble-voice-v4: 3.09 (Δ +0.24) | **level** |  |
| `H-Switch-EN-DE` | hold | 200 (50) | 4.03 [3.31, 4.74] WER % | openramble-voice-v3: 4.09 (Δ -0.06) | **level** |  |
| `H-Switch-EN-FR` | hold | 200 (47) | 5.67 [4.95, 6.46] WER % | openramble-voice-v4: 4.93 (Δ +0.74) | **behind** |  |
| `H-Greek-Quiet` | hold | 200 (108) | 8.93 [7.13, 10.86] WER % | cohere-transcribe: 5.96 (Δ +2.98) | **behind** |  |
| `H-RealRoom-SVQ-EN` | hold | 730 (15) | 11.66 [9.29, 14.37] WER % | qwen3-asr-1.7b: 8.19 (Δ +3.48) | **behind** |  |
| `H-RealRoom-SVQ-RU` | hold | 761 (6) | 14.59 [12.49, 16.92] WER % | thewhisper-large-v3-turbo: 10.98 (Δ +3.61) | **behind** |  |
| `H-AMI-SDM` | hold | 1500 (1500) | 39.85 [37.60, 42.20] WER % | thewhisper-large-v3-turbo: 27.39 (Δ +12.46) | **behind** |  |
