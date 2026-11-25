# Block's Dessa: what we can reuse

Read on 25 November 2026. Primary source: https://block.xyz/dessa.

- **What it is.** Dessa is a voice model that takes speech in and gives speech
  back, with no text in between. Block says it was trained from scratch on
  human conversation only, with no text and no pretrained models. It runs
  faster than real time on an M4 Max MacBook Pro.
- **Compute.** Block says one NVIDIA GB200 NVL72 rack, which holds 72 Blackwell
  GPUs. One day of that rack is about 1,700 GPU-hours, so "few GPUs" is true by
  count and not by compute. Our whole budget buys one to two hours of such a
  rack.
- **What is published.** No parameter count, data, hours, training time,
  method, benchmark, weights, code or paper. Access is a waitlist.
- **What transfers to us.** Nothing technical, because nothing technical is
  published. Its idea of learning without text is the opposite of what a
  speech recognition model needs, since our model learns to write text.

The full report, with every source, is in the session record of 25 November.
