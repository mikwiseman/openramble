# What we adapt, what we build

**Answer:** build voice marks on our own recognizer; borrow Apple's tools for smiles and laughter. Safe: a note only when nearly sure. Bold: **the camera teaches the ear**.

## 1. Adapt or build

| | Adapt | Build | Choice and reason |
|---|---|---|---|
| Voice | our recognizer's inner layers | small heads, 23 numbers, C whisper | **Build:** ready emotion models failed on new microphones |
| Smile | [Apple Vision lip points](https://developer.apple.com/documentation/vision/detectfacelandmarksrequest); for Windows and Linux [MediaPipe](https://storage.googleapis.com/mediapipe-assets/Model%20Card%20Blendshape%20V2.pdf) (Apache 2.0) | score against own usual | **Apple:** nothing to ship |
| Laugh | Apple's [SoundAnalysis](https://developer.apple.com/documentation/soundanalysis): laughter, giggling, chuckle among 303 labels (checked on this Mac) | nothing yet | **Test Apple's:** free, on device |

Unconfirmed: our weights are CC BY-SA, outside the list; a head reading them may be too.

## 2. Safe and bold

**Safe, now:** whisper, raised voice, camera smile, each shown so the person can strike it.

**Bold:** while the camera is on, lip points say "smile" or "no smile". A tiny private head learns from the recognizer's layers how *this* person's smile sounds, then hears it with the camera off. No labels; only running sums kept. I found no product doing this (short search).

Why it could work:
- Smiling changes the voice; listeners caught computer-added smiles [63% of the time](https://eprints.gla.ac.uk/166418/1/166418.pdf) (chance about 50).
- Faces have [taught a voice model without voice labels](https://arxiv.org/abs/1808.05561) (feelings, not smiles; scores unread).
- Our layers pick the clearly stressed word 79 times in 100, words alone 38 (our count).

Against: voice alone finds smiles and laughs poorly, [F1 .48, and .40 elsewhere](https://arxiv.org/html/2403.02112).

**One-day kill test:** CREMA-D's 91 actors (test only, throwaway heads). Camera labels teach one head per actor; judge on unseen sentences. Acted, studio sound: the easiest case.

**Drop it if,** with at most 1 false mark in 100 non-smiling clips (angry ones too), it finds under 40 of 100 smiles, or does no better than a head taught on other people.

Not chosen: learning from corrections (my guess: mostly misheard words), live typography (less bold), tone tokens (AI apps cannot read them).

## 3. Copy, and avoid

Copy:
1. Name only what shows. [Recital 18](https://artificialintelligenceact.eu/recital/18/) leaves a smile, raised voice or whisper outside "emotion recognition", unless used to infer feelings.
2. Read middle layers: recognizers [lose tone in deeper ones](https://arxiv.org/html/2605.27772v1).

Traps:
1. A wrong label wins: 12 audio models [matched a false written tone 64% of the time, the real sound 15%](https://arxiv.org/html/2605.27772v1). Our AI gets no sound at all.
2. Sliding into feelings: Google added [[joyful] and [sad] tags](https://blog.google/products-and-platforms/platforms/android/new-android-features-december-2025/).

## Where WORLD.md is wrong

- "Nobody offers this on the device": Google's [Expressive Captions](https://blog.google/products-and-platforms/platforms/android/google-android-expressive-captions/) does: capitals for loudness, sighs, gasps, for a reader. I found none handing this to an AI with dictation.
- Apple's laughter labels are missing there (untested on laughing speech).
