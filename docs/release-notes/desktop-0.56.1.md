# OpenRamble for Windows and Linux 0.56.1

OpenRamble now ships with a retrained OpenRamble Voice v4 model (486 MB across 25 European languages), built fresh from Moondream Parakeet Ultra using only permissively licensed public audio corpora. Compared with Voice v3, Voice v4 writes fewer stray words during pauses in noisy rooms and blocks more speech from distant voices. Voice v4 also cuts Greek and trilingual switching errors and picks up quiet short replies without inventing words in pure noise. Existing Voice v3 installs keep working while Voice v4 downloads and verifies in the background.

OpenRamble 0.56.1 also improves offline Voice Profile ("hear only me") filtering in rooms with echo, so nearby speakers stay blocked during your pauses. It also simplifies the `ore` speech engine by removing biased recovery rules that could write stray words from background noise.
