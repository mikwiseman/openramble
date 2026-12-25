# Lips-and-Voice Linear Matcher Weights Attribution

`lips-voice-final.bin` holds the linear lip-to-voice matcher (8,400 parameters:
24×252 mouth PCA matrix `V`, 234×8 lip projection `A`, 60×8 audio projection
`B`) and the two logistic evidence heads (`voice` 15 features + intercept,
`both` 50 features + intercept), written by
`scripts/generate_lips_voice_fixtures.py`. The mouths were found with Apple's
Vision on macOS 27.

## Training Data License

- **AMI Meeting Corpus** — Creative Commons Attribution 4.0 International
  (CC BY 4.0), https://groups.inf.ed.ac.uk/ami/corpus/

No non-commercial clips (CMU-MOSI, Wikitongues, or private recordings) were
used to train these weights.
