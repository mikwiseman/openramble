# Where OpenRamble can win

[Open the interactive voice plan](voice-plan.html) · 1 December 2026

Start with people who dictate in Russian and use English names or technical terms in the same sentence. One wrong name can spoil an otherwise correct message. Measure English drafts and noisy rooms on the first build so we can choose the next investment from actual failures.

| Category | Evidence we have | Proposed win |
|---|---|---|
| Russian with English intact | On four plain-Russian sets, 600 clips each, Ultra scored 9.28% word error versus 5.32% for GigaAM v3 RNN-T, averaged equally by set. The newer bilingual v4 and Multilingual-v2 still need a matched run. | At least 10% fewer word errors than the strongest rival on plain Russian and on mixed Russian separately. At least 95% of annotated English terms exact and within one point of the best rival or better. |
| English you can send untouched | On 151 public clips with one judge, the original pipeline had 76 sendable drafts. Substituting Qwen3-ASR with the same text rules produced 94. The later written-form rules with Ultra produced 81. On Voice Arena’s separate 759-clip, five-judge test the leader scored 82.7%. | At least five more sendable drafts per 100 than the strongest app on the same test. Changed intent, names, numbers or negations fail a draft. An overall Voice Arena claim requires its full protocol. |
| Only your voice in a noisy room | On 300 simulated English interruptions the shipped gain rules failed 215 takes, Fluid Mini 16 and Fluid Pro 31. On 1,500 recorded Google background-speech clips, Pro had fewer word errors than Mini. | At most 3% of real-room takes above 25% word error and fewer failed takes than the best rival in English and Russian separately. Under one false word per minute during bystander-only speech. Target-word deletions can rise by at most one point versus the shipped build. |

## Execution

1. **Record a fair baseline.** Replay identical takes through released OpenRamble 0.45.0, FluidVoice and Handy, with defaults and their strongest eligible presets. Pin versions and choose presets on development audio. Add direct GigaAM v4 RNN-T and Multilingual-v2 on the same Russian references. Compare raw recognizers separately from the text a person actually receives. Include the strongest eligible cloud rivals for a market claim.
2. **Run the smallest experiment that can change the decision.** Pilot 120 natural mixed-language takes from at least 20 bilingual speakers. Keep separate training audio. Combine human-checked mixed labels with plain-Russian replay. For English, try teaching the student the words a stronger recognizer gets right, then evaluate spoken corrections separately. For crowds, isolate the gain rule first, then try a clean teacher with a noisy student and bystander-only examples. Drop an idea if it cannot beat the unchanged build on development data.
3. **Prove the win in the app.** Use the pilot to size the final test. Freeze settings, new speakers and new recordings before tuning. Blind reviewers to the system, retain failed and empty takes, and resample by speaker 2,000 times. The point target must be met and the paired 95% interval must favor OpenRamble against every relevant challenger. A tie or missing rival leaves the claim open. State the language, test and machines with each result.

The 4-bit build runs locally. Target 300 ms or less from key release to final text on 95% of takes on each named reference machine. Report warm and after-idle runs for 2–60 second takes, clipped starts and memory alongside accuracy. A Handy file benchmark and a recognition-only timer cannot establish the product’s insertion latency.

## Evidence and continuity

The primary sources, comparison settings and category-specific scoring rules are in the [interactive plan](voice-plan.html). The [crowd measurements](CROWD.md), [draft measurements](NEXT.md), [Handy comparison](../product-benchmark-2026-10/README.md), [evaluation methods](EVAL.md), [engine work](ENGINE.md) and [training runbook](RUNBOOK.md) carry the underlying work. The [previous brief](https://github.com/mikwiseman/openramble/blob/86f111aa/research/voice-2026-11/BRIEF.md) preserves the earlier cost estimates, Hebrew track and review decisions. These targets are proposals. No category has a demonstrated market win yet.
