# OpenRamble for Windows and Linux 0.56.0

OpenRamble now ships with OpenRamble Voice v4, a single 486 MB offline model across all 25 European languages. Compared with Voice v3, Voice v4 cuts Greek word errors nearly in half, improves trilingual switching and noisy Russian recognition, recovers quiet short replies, and lowers Dictation Bench edits while running faster on CPU than the previous 740 MB download. Existing Voice v3 installs keep working while Voice v4 downloads and verifies in the background.

This release also adds offline Voice Profile ("hear only me") filtering to block nearby speakers during your pauses, and simplifies the `ore` speech engine to remove biased recovery rules that could invent words from background noise.
