# Ramble for Windows and Linux 0.57.3

Ramble can sometimes add words after you finish speaking. This update checks a specific case where the recognizer writes several words at the same instant near the end of a recording.

- Ramble listens again with a short silence after the recording to check the last phrase.
- The original recording stays intact. No new voice model download is needed.
