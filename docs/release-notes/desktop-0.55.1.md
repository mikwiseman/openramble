# OpenRamble for Windows and Linux 0.55.1

- Clear speech no longer comes back as "nothing was recognized". Saying the same sentence twice in one take could make the speech model return nothing, or drop the repeated part of a longer take. When a recording holds your voice but returns no words, the engine now splits it at the quietest pause and recognizes each part. When a longer take leaves a gap of more than two seconds where your voice is still active, the engine recognizes that stretch and puts the words in order.
- Short and soft starts are kept. Brief dictations and phrases that begin quietly no longer return empty when you speak close to the microphone. Silence, steady room noise, clicks and distant chatter stay ignored.
- The first word of a longer take is no longer skipped.

The packaged app has not been run by hand on a Windows or Linux machine; it is built and tested on GitHub's machines.
