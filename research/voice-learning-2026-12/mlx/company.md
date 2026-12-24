# The other people a lesson is held to

`company.safetensors` is the one file "Learn my voice" downloads beside the teacher: 76 MB, 163 clips of 22 minutes for lessons and 118 clips of
17 minutes for the test of Voice Lock, 49 readers in six languages. Nobody is in both parts. SHA-256
`91a5a247eadba5fe4dc24fc86598286a4cf109c912e15a31a5e6630fcfd68c55`.

The recipe below makes such a file again, not the same bytes: another ffmpeg gave 156 and 121 clips from the same sources, again 22 and 17
minutes. So the app downloads one file, known by its sum, and nobody's Mac makes its own.

| What | Licence | Taken |
|---|---|---|
| [LibriSpeech](https://www.openslr.org/12/) dev-clean | CC BY 4.0 | all |
| [Russian LibriSpeech](https://www.openslr.org/96/) | public domain in the USA | the first 500 MB |
| [Multilingual LibriSpeech](https://www.openslr.org/94/), opus: Polish, Spanish, German, French | CC BY 4.0 | the first 120 MB of each |
| [DEMAND](https://zenodo.org/records/1227121), 16 kHz: OOFFICE, PCAFETER, PRESTO, STRAFFIC, TCAR | CC BY 4.0 | a minute of channel 1 |

    mkdir -p dl noise raw
    curl -Lo dl/dev-clean.tar.gz https://www.openslr.org/resources/12/dev-clean.tar.gz
    curl -Lr 0-500000000 -o dl/ruls.part https://www.openslr.org/resources/96/ruls_data.tar.gz
    for l in polish spanish german french; do curl -Lr 0-120000000 -o dl/$l.part https://dl.fbaipublicfiles.com/mls/mls_${l}_opus.tar.gz; done
    for n in OOFFICE PCAFETER PRESTO STRAFFIC TCAR; do
      curl -Lo dl/$n.zip https://zenodo.org/records/1227121/files/${n}_16k.zip && unzip -qd raw dl/$n.zip &&
        ffmpeg -v error -t 60 -i raw/$n/ch01.wav noise/$n.wav
    done
    python3 collect.py
    python3 crowd.py a 22 people/lessons VOICES SPEAKER --noise noise --seed 1
    python3 crowd.py b 34 people/tests VOICES SPEAKER --noise noise --seed 2
    python3 pack.py company.safetensors a b

VOICES and SPEAKER are what `crowd.py` says they are. In the clips are also the 256 numbers of the voice that Voice Lock listens to and, for each
80 ms, how much it sounds like it. No text is in the file: what the model has to write is what it wrote before the lesson.
