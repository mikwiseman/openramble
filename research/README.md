# What we’ve learned building Ramble

Start with the decision you need to make. A result applies to the people, devices and conditions in its test. See the [current Mac release](https://github.com/mikwiseman/openramble/releases/latest) and [user guide](../docs/guide.md) for what people can actually use.

| Question | Where to look |
| --- | --- |
| How much space does screen video take? | [Small text, motion and hourly MP4 sizes](screen-video-size-2027-01/README.md) · software results, hardware check pending |
| Has anyone tried this before? | [Findings, failures and what would change the decision](learnings/results.md) · [40 earlier studies by problem](learnings/archive.md) |
| What should we try next? | [Ideas and the smallest useful test](learnings/ideas.md) |
| Someone sent a new model or a demo. Is it useful? | [Model notes](learnings/models.md) · [Other dictation apps](learnings/competitors.md) |
| How do I compare builds? | [Scorecard](scorecard/README.md) · [Reproducing the product benchmark](product-benchmark-2026-10/REPRODUCE.md) · [Benchmark index](../docs/benchmarks.md) |
| Can this go to users? | [Release checks](../docs/release.md) · [Mac release notes](../docs/release-notes/) · [Open feedback](https://github.com/mikwiseman/openramble/issues) |

## From the next release to the next test

[Share a result](https://github.com/mikwiseman/openramble/issues/new?template=dictation.yml) · [Read reports](https://github.com/mikwiseman/openramble/issues?q=is%3Aissue%20%22%5BDictation%5D%22%20in%3Atitle)

Link the report and version to the closest decision. Capture what the speaker wanted and what they got. Reproduce misses with an invented example, add a failing test, and link the repair and the first version that includes it. Check a positive report against the same conditions before generalizing. Reports tell us where to look. We need a measured sample to estimate how often a problem occurs.

## Leave the next person a decision

1. **Search first.** Try a model name, a symptom or a measurement. For example, `git grep -in -e 'whisper' -e 'quiet speech' -- research/learnings`. Follow the evidence back to its original test.
2. **Capture new leads.** Add a dated line in models, competitors or ideas. Include the primary link, the claim, what might transfer and one way to disprove it. Label secondhand claims until checked.
3. **After a test**, keep detailed work in its research folder. Link the result from [learnings](learnings/results.md), including failures. Give the revision, baseline, inputs, numbers, exceptions and decision. Say what would justify repeating it.
4. **When something ships**, link the public release or appcast entry, add a specific question for users and check their reports against the same scenario. Keep earlier findings dated when the decision changes.

### Example of a useful record

> **27 Dec 2026 · Mac · Voice Lock discovery · tested**
> Could someone find the setting using the words they saw in its menu? Two searches in each of 26 languages failed before the change. All 52 found the setting after it. [Test and patch](https://github.com/mikwiseman/openramble/pull/355). Next, find out whether a returning user can explain whom each choice includes without help.

Keep public notes safe to share. Use invented phrases and aggregate measurements. Leave personal audio, images, transcripts, names, speaker profiles, device paths, credentials and unreleased binaries out. Keep training, tuning and final evaluation sets separate.
