# Names from the message you copied

Somebody copies a message and answers it by voice. Does Ramble hear the names in it better if it knows them from the clipboard? Counts only. No text of any person using Ramble is here: the recordings and the messages are public.

All counts are Voice 5.1 in our own engine with the app's own text steps, on Linux (`OreAdapter`, `TextPipeline`), today's app beside the same app with the names of the message.

## How a message is made for a recording

- **English:** [Earnings-21](https://huggingface.co/datasets/Revai/earnings21), 44 company calls. The recording is a piece of 5 to 14 seconds in which somebody says a name. The message is another place of the same call, up to 45 words by one speaker, that holds the same name.
- **Russian:** [RESON](https://huggingface.co/datasets/MTSAIR/mws-reson-asr-osd), telephone calls. The message is what another person says in another recording with the same name, as the set writes it.
- **Without a name:** the same sets, with any message, and with a made-up one that lists the 15 names of the set which sound most like the words that are said.

The app's own picker (`NamesInText`) then takes from the message what it would take in life. Most messages give it one to five names, and more than half give none, because the model knows "Craig" and "Билайн" already or the word is ordinary.

## The rule, written before any answer with names was read

Keep, only if in English and in Russian:

1. More names come right, the lower end of the 95% interval (2,000 draws by recording) above zero.
2. Wrong words of 100 are not higher.
3. Names nobody said: at most 3 for every 100 that come right anew, one is allowed in any case.
4. Sentences without a name, with a copied message: at most 1 of 100 comes out worse.

A name is right if it stands there letter for letter, with its capitals. For Russian the written and the spoken form of the set both count.

After a third of the first exam it was clear that most of its names are ones the model knows. So a second exam was added before any of its recordings was read: only recordings that the first did not hold, in which somebody says a name that the picker takes from the message.
