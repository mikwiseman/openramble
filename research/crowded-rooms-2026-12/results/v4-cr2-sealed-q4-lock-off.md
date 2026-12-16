# Crowded-Rooms Benchmark — openramble-voice-v4-cr2-Q4_K_M (`sealed`, Voice Lock `off`)

Paired 95% cluster-bootstrap intervals (2000 draws, seed `20261215`). A row ranks **first** only when every pre-declared rival is scored on the exact same clips and beaten outside the 95% CI.

| Suite | Category | Clips (Groups) | Candidate (95% CI) | Best Rival | Verdict | Notes |
|---|---|---:|---:|---|---|---|
| `CR-Cafe-EN` | headline | 500 (50) | 14.34 [11.61, 17.12] WER % | cohere-transcribe: 7.64 (Δ +6.71) | **behind** |  |
| `CR-Cafe-RU` | headline | 500 (401) | 28.01 [25.21, 30.88] WER % | thewhisper-large-v3-turbo: 20.74 (Δ +7.27) | **behind** |  |
| `CR-TalkOver-EN` | headline | 500 (50) | 76.86 [70.38, 82.74] WER % | openai-whisper-large-v3-turbo: 53.69 (Δ +23.17) | **behind** |  |
| `CR-TalkOver-RU` | headline | 500 (377) | 75.76 [71.73, 79.92] WER % | parakeet-tdt-0.6b-v3: 70.73 (Δ +5.03) | **behind** |  |
| `CR-Pause-EN` | headline | 500 (50) | 3.48 [1.76, 5.41] words/min | openramble-voice-v3: 3.00 (Δ +0.48) | **level** | < 1.0 wpm |
| `CR-Pause-RU` | headline | 500 (401) | 3.96 [1.96, 6.26] words/min | openramble-voice-v3: 3.20 (Δ +0.76) | **level** | < 1.0 wpm |
| `CR-Bystander-EN` | headline | 500 (7) | 141.87 [124.32, 159.65] words/min | openramble-voice-v3: 152.91 (Δ -11.03) | **first** | < 1.0 wpm with Voice Lock ON |
| `CR-Bystander-RU` | headline | 500 (96) | 80.92 [77.80, 84.02] words/min | openramble-voice-v3: 84.94 (Δ -4.02) | **first** | < 1.0 wpm with Voice Lock ON |
| `CR-Ramble-Pause-EN` | headline | 500 (50) | 19.93 [17.87, 21.97] WER % | openai-whisper-large-v3-turbo: 17.71 (Δ +2.22) | **behind** | pause leak: 36.54 wpm, intr: 5.53/100w |
| `CR-Ramble-Pause-RU` | headline | 500 (500) | 32.77 [30.41, 35.34] WER % | thewhisper-large-v3-turbo: 30.67 (Δ +2.10) | **behind** | pause leak: 21.57 wpm, intr: 7.50/100w |
| `CR-Sounds-Open` | headline | 500 (500) | 10.20 [0.60, 27.00] words/100c | openramble-voice-v3: 18.20 (Δ -8.00) | **level** | 0 invented words |
| `CR-Short-Quiet` | headline | 1500 (49) | 99.80 [99.48, 100.00] kept % | openai-whisper-large-v3: 100.00 (Δ -0.20) | **level** | clean 100.0%, noisy 99.6%, sil FA 75 |
| `H-Quiet-EN` | hold | 500 (50) | 2.71 [2.05, 3.44] WER % | cohere-transcribe: 2.00 (Δ +0.71) | **behind** |  |
| `H-Quiet-RU` | hold | 500 (401) | 4.85 [4.04, 5.72] WER % | thewhisper-large-v3-turbo: 3.23 (Δ +1.62) | **behind** |  |
| `H-Switch-EN-RU` | hold | 500 (262) | 3.58 [3.18, 4.01] WER % | openramble-voice-v4: 3.53 (Δ +0.05) | **level** |  |
| `H-Switch-EN-RU-EL` | hold | 200 (144) | 5.75 [4.96, 6.62] WER % | openramble-voice-v4: 5.56 (Δ +0.19) | **level** |  |
| `H-Switch-EN-ES` | hold | 200 (45) | 3.31 [2.77, 3.85] WER % | openramble-voice-v4: 3.09 (Δ +0.21) | **level** |  |
| `H-Switch-EN-DE` | hold | 200 (50) | 4.29 [3.56, 4.99] WER % | openramble-voice-v3: 4.09 (Δ +0.19) | **level** |  |
| `H-Switch-EN-FR` | hold | 200 (47) | 6.10 [5.27, 7.00] WER % | openramble-voice-v4: 4.93 (Δ +1.17) | **behind** |  |
| `H-Greek-Quiet` | hold | 200 (108) | 9.88 [7.83, 12.03] WER % | cohere-transcribe: 5.96 (Δ +3.92) | **behind** |  |
| `H-RealRoom-SVQ-EN` | hold | 730 (15) | 11.72 [9.43, 14.41] WER % | qwen3-asr-1.7b: 8.19 (Δ +3.53) | **behind** |  |
| `H-RealRoom-SVQ-RU` | hold | 761 (6) | 15.58 [13.54, 17.82] WER % | thewhisper-large-v3-turbo: 10.98 (Δ +4.60) | **behind** |  |
| `H-AMI-SDM` | hold | 1500 (1500) | 40.40 [38.12, 42.74] WER % | thewhisper-large-v3-turbo: 27.39 (Δ +13.01) | **behind** |  |
