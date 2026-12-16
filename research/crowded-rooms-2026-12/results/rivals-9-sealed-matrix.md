# Crowded-Rooms Sealed Benchmark — Full 9-Rival Matrix (`12,491` Open Clips, Voice Lock `off`)

> Note: In this 9-rival baseline matrix, the `OR-v4` column is the earlier pre-retrain `v4-final-C` baseline included in the declared rival roster. The final clean-license `openramble-voice-v4-cr2` model (`3240900a` Q4 / `171f2b0d` Q8) is scored against all 9 rivals in `v4-cr2-sealed-*.md`.

| Suite | Unit | OR-v4 | OR-v3 | PK-Ultra | PK-v3 | Wh-v3 | Wh-Turb | TheWh | Qwen3 | Cohere2 | Best |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| `CR-Cafe-EN` | WER % | 14.10 | 14.62 | 14.79 | 18.46 | 17.50 | 36.37 | 12.83 | 11.28 | **7.64** | Cohere2 |
| `CR-Cafe-RU` | WER % | 27.12 | 29.36 | 29.62 | 36.05 | 41.11 | 40.25 | **20.74** | 37.67 | 147.74 | TheWh |
| `CR-TalkOver-EN` | WER % | 82.37 | 83.66 | 82.74 | 80.58 | 58.35 | **53.69** | 54.08 | 65.34 | 71.76 | Wh-Turb |
| `CR-TalkOver-RU` | WER % | 83.52 | 86.15 | 79.48 | **70.73** | 71.51 | 72.98 | 71.75 | 77.70 | 117.15 | PK-v3 |
| `CR-Pause-EN` | words/min | 4.45 | **3.00** | 89.83 | 84.03 | 104.09 | 186.16 | 179.63 | 101.93 | 164.11 | OR-v3 |
| `CR-Pause-RU` | words/min | 3.80 | **3.20** | 88.12 | 79.82 | 36.20 | 103.33 | 96.74 | 102.93 | 129.02 | OR-v3 |
| `CR-Bystander-EN` | words/min | 153.62 | **152.91** | 153.66 | 153.34 | 153.56 | 154.41 | 153.95 | 153.44 | 154.11 | OR-v3 |
| `CR-Bystander-RU` | words/min | 85.02 | **84.94** | 86.33 | 86.01 | 86.48 | 97.63 | 87.09 | 86.62 | 97.25 | OR-v3 |
| `CR-Ramble-Pause-EN` | WER % | 25.42 | 22.79 | 23.75 | 20.26 | 22.05 | **17.71** | 24.16 | 20.84 | 17.84 | Wh-Turb |
| `CR-Ramble-Pause-RU` | WER % | 39.09 | 37.35 | 38.23 | 32.44 | 34.59 | 37.54 | **30.67** | 38.98 | 114.33 | TheWh |
| `CR-Sounds-Open` | words/100c | 19.20 | **18.20** | 97.20 | 94.60 | 807.80 | 399.20 | 382.20 | 173.20 | 91.80 | OR-v3 |
| `CR-Short-Quiet` | kept % | 99.90 | 99.20 | 100.00 | 99.30 | **100.00** | 100.00 | 100.00 | 100.00 | 100.00 | Wh-v3 |
| `H-Quiet-EN` | WER % | 2.66 | 2.78 | 2.75 | 2.79 | 2.94 | 3.28 | 2.90 | 2.47 | **2.00** | Cohere2 |
| `H-Quiet-RU` | WER % | 4.55 | 5.52 | 5.34 | 5.38 | 5.01 | 5.41 | **3.23** | 8.15 | 120.26 | TheWh |
| `H-Switch-EN-RU` | WER % | **3.53** | 3.93 | 15.64 | 19.11 | 53.03 | 52.28 | 61.37 | 22.87 | 36.13 | OR-v4 |
| `H-Switch-EN-RU-EL` | WER % | **5.56** | 11.36 | 33.25 | 43.27 | 72.99 | 68.59 | 61.59 | 48.48 | 48.78 | OR-v4 |
| `H-Switch-EN-ES` | WER % | **3.09** | 3.26 | 14.79 | 23.69 | 48.14 | 49.09 | 36.98 | 12.91 | 22.47 | OR-v4 |
| `H-Switch-EN-DE` | WER % | 4.17 | **4.09** | 10.51 | 18.53 | 47.48 | 39.83 | 42.13 | 15.84 | 29.65 | OR-v3 |
| `H-Switch-EN-FR` | WER % | **4.93** | 5.33 | 9.23 | 21.42 | 51.98 | 44.95 | 42.23 | 16.57 | 23.09 | OR-v4 |
| `H-Greek-Quiet` | WER % | 8.46 | 20.06 | 18.02 | 17.16 | 14.03 | 19.12 | 8.31 | 33.86 | **5.96** | Cohere2 |
| `H-RealRoom-SVQ-EN` | WER % | 11.23 | 11.96 | 12.71 | 38.51 | 13.27 | 15.66 | 11.29 | **8.19** | 8.80 | Qwen3 |
| `H-RealRoom-SVQ-RU` | WER % | 13.29 | 13.90 | 19.16 | 24.48 | 12.09 | 13.12 | **10.98** | 13.54 | 108.63 | TheWh |
| `H-AMI-SDM` | WER % | 39.83 | 48.92 | 34.75 | 34.04 | 42.51 | 42.81 | **27.39** | 37.23 | 31.35 | TheWh |

## Secondary Diagnostics (Pause Leak WPM & Short-Quiet Breakdown)

- **`CR-Ramble-Pause-EN` (`OR-v4`):** `{"pause_leak_wpm": 52.34, "pause_leak_ci95": [48.965, 55.612], "pause_leak_words": 1524, "pause_seconds": 1747.04, "pause_leak_mode": ["bystander_match"], "bystander_intrusion_per_100w": 7.923, "bystander_intrusion_ci95": [7.145, 8.741]}`
- **`CR-Ramble-Pause-RU` (`OR-v4`):** `{"pause_leak_wpm": 26.52, "pause_leak_ci95": [23.927, 28.941], "pause_leak_words": 777, "pause_seconds": 1757.91, "pause_leak_mode": ["bystander_match"], "bystander_intrusion_per_100w": 9.223, "bystander_intrusion_ci95": [8.318, 10.142]}`
- **`CR-Short-Quiet` (`OR-v4`):** `{"clean_reply": {"clips": 500, "groups": 46, "kept": 500, "kept_pct": 100.0, "ci95": [100.0, 100.0]}, "noisy_reply": {"clips": 500, "groups": 46, "kept": 499, "kept_pct": 99.8, "ci95": [99.38, 100.0]}, "silence": {"clips": 500, "groups": 481, "false_accepts": 50, "false_accept_pct": 10.0, "ci95": [7.43, 12.576]}}`
