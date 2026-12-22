# The OpenRamble transcription server

`openramble serve` turns audio files into text for other applications on a Linux server with no graphics card. It speaks the same request and response shape as ElevenLabs Scribe, so a caller written for Scribe needs a new address and key and little else. It runs an OpenRamble Voice model on Ramble's own engine, one engine per core, keeps nothing, and makes no outbound connections.

This page describes the API and how to install and run the server.

## How it works

1. A caller uploads one file per request.
2. ffmpeg decodes it to 16 kHz mono in a temporary file that has no name on disk.
3. Silence is left out. A per-participant meeting track is mostly other people talking, which reaches that track as silence, so this removes most of the work.
4. What is left is cut at pauses into pieces of at most 20 seconds.
5. One engine per core recognizes pieces in parallel. Each engine is a separate copy of the model on one thread, because one loaded model runs one piece at a time.
6. A request whose caller waits at most 10 minutes, such as a voice note, is interactive: it goes ahead of every meeting track at the next piece boundary, so it never waits behind a long job for more than the pieces already running. The class comes from how long the caller waits, never from how much speech the file has, so a quiet participant's meeting track still queues as a meeting track.
7. The response carries the text and, if asked, every word with its time in the file.

## API

### Routes

- `POST /v1/speech-to-text`, with the key in the `xi-api-key` header. The body is either `multipart/form-data` with the audio in the field `file` (its file name and content type are ignored), or the raw audio with the parameters in the query string.
- `GET /v1/realtime`, only when the server was started with `--realtime`: a WebSocket for live speech, [described below](#live-speech).
- `GET /health` needs no key and returns `{"draining":false,"engines":4,"jobs":0,"queued_seconds":0.0}`. `jobs` counts requests in progress, uploads included. `queued_seconds` is the speech still waiting or being recognized. While the engines load it answers 503 `starting`.
- Any other path gets 404 `not_found`, and a wrong method gets 405 `method_not_allowed`.

Every response closes its connection.

### Request fields

| Field | Handling |
|---|---|
| `file` | The audio: any format ffmpeg reads from mp4/m4a/mov, Ogg (Opus, Vorbis), Matroska/WebM, WAV, MP3, FLAC, AAC, CAF, AIFF, ASF/WMA or AMR, video included. Up to 2 GiB and 12 hours. |
| `model_id` | Any value or none; ignored. |
| `timestamps_granularity` | `word` (the default) or `none`. `character` gets 400 `unsupported_parameter`. |
| `diarize` | `true` gets 400 `diarization_unsupported`: the server cannot separate speakers. Send one file per speaker with `diarize=false`. |
| `no_verbatim` | `true` removes hesitations and stutters with the Mac app's Clean Verbatim. Words that remain keep their times. |
| `tag_audio_events`, `num_speakers`, `language_code`, `keyterms` | Accepted and ignored. Key terms are never logged. |
| `cloud_storage_url`, `webhook=true`, `use_multi_channel=true`, `file_format` other than `other` | 400 `unsupported_parameter`. |
| `output_format` | `openramble` returns the command-line tool's JSON instead of Scribe's shape. |
| `deadline_s` | How long the caller waits in all, upload included, at most 86400. Without it, the wait set for the caller's key applies, and without that, 1620. At most 600 makes the request interactive. A request that cannot finish in time is refused at once rather than timing out. |
| Anything else | Ignored. |

Booleans accept `true`, `false`, `1`, `0`, `yes` and `no` in any case. Anything else gets 400.

### The response

```json
{"language_code":null,"language_probability":null,"text":"Привет, мир.","transcription_id":"or_…","words":[
 {"end":0.48,"speaker_id":null,"start":0.12,"text":"Привет,","type":"word"},
 {"end":0.52,"speaker_id":null,"start":0.48,"text":" ","type":"spacing"},
 {"end":0.9,"speaker_id":null,"start":0.52,"text":"мир.","type":"word"}]}
```

- Times are seconds from the start of the file, with at most three decimals, and they never go backwards.
- Words alternate with spacing entries, so joining the `text` of every entry gives `text` exactly.
- `language_code`, `language_probability` and `speaker_id` are null, because the server does not report the language or the speaker. There is no `logprob`.
- With `timestamps_granularity=none`, `words` is empty and `text` is the same.
- Silence gives `"text":""` and `"words":[]`.
- The `request-id` response header equals `transcription_id`.

With `output_format=openramble`:

```json
{"duration":61.2,"elapsed":7.9,"model":"openramble-voice-v5-Q8_0","segments":[{"end":14.1,"label":null,"start":0.0,"text":"…"}],"text":"…"}
```

### Live speech

`GET /v1/realtime` opens a WebSocket that follows the event names of the OpenAI Realtime API. The key goes in `xi-api-key`, in `Authorization: Bearer`, or in the `api_key` parameter of the address.

1. Send `input_audio_buffer.append` with 16-bit mono PCM as base64 in `audio`. The rate is 24 kHz. `session.update` with `sample_rate` 16000 changes it.
2. Send `input_audio_buffer.commit` when the person has finished. There is no turn detection.
3. The server answers with `conversation.item.input_audio_transcription.delta` for each word and then `.completed`.

A turn holds up to 5 minutes of speech. `input_audio_buffer.clear` drops what was sent. A turn counts as interactive, so it does not wait behind files.

### Errors

Every error body is `{"detail":{"status":"…","code":"…","message":"…"}}`. The message is fixed English and never repeats a file name or anything the audio said. A 200 response never contains `detail` or `error`.

| Status | `detail.status` | Meaning |
|---|---|---|
| 400 | `invalid_parameters`, `unsupported_parameter`, `diarization_unsupported` | The request asks for something the server does not do. Do not retry. |
| 401 | `invalid_api_key` | The key is missing or wrong. |
| 413 | `file_too_large` | The upload is over 2 GiB. |
| 422 | `invalid_audio`, `audio_too_long`, `audio_too_long_for_deadline` | No audio in the file, more than 12 hours, or too long to finish within `deadline_s` even on an idle server. |
| 429 | `system_busy`, `starting`, `shutting_down` | Retry after the `Retry-After` seconds. |
| 500 | `internal_error` | The recognizer, ffmpeg or the disk failed. |

The server keeps nothing, so after a 5xx, a 502 from the proxy or a dropped connection the same request can be sent again.

The answer comes when the whole transcript is ready, which can take minutes. Give the caller a timeout as long as `deadline_s`. Some HTTP clients stop earlier by themselves: `fetch` in Node waits 300 seconds for the first byte unless its `Agent` has a longer `headersTimeout` and `bodyTimeout`.

The port answers from the moment the process starts until it exits: 429 `starting` while the engines load, and 429 `shutting_down` while it stops. Between the old process and the new one during a restart the port is closed for well under a second, and Caddy retries the connection meanwhile instead of answering 502 ([`Caddyfile`](../apps/cli/deploy/Caddyfile)).

A wrong key and a declared upload over 2 GiB are answered before the body is read. A 429 for a full server comes after the body has been read, so a caller always sees it, unless the caller sent `Expect: 100-continue`.

### Admission

The server counts the speech ahead of a job in its class and its measured speed, and promises only what it can keep:

```
cost  = running average of engine seconds per audio second (starts at 0.45)
class = interactive if deadline ≤ 600, otherwise batch
ahead = speech of the jobs of the same class already queued or running
        (batch work is never ahead of an interactive job)
elapsed + 1.15 × mine × cost / engines > deadline → 422 audio_too_long_for_deadline
elapsed + 1.15 × (ahead + mine) × cost / engines > deadline → 429, Retry-After = 1.15 × ahead × cost / engines
otherwise                                         → accepted
```

At most 8 requests are in progress at once; the 9th gets 429. A client that disconnects cancels its job: pieces not yet started are dropped, and the one running finishes and is discarded.

## Keys

`/etc/openramble/keys` holds one line per caller: a label and the SHA-256 of its key. The server never stores a key itself.

```bash
key=$(openssl rand -hex 32)
printf 'voice-notes %s\n' "$(printf %s "$key" | sha256sum | cut -d' ' -f1)" >> /etc/openramble/keys
echo "$key"   # give this to the caller, once
```

Use one label per caller. The label appears in the log, so you can tell the callers apart. A third column sets how long that caller waits in all, in seconds, for requests that send no `deadline_s`. For a chat bot that gives up after 180 seconds, write a little less, and its voice notes are interactive without any change on its side:

```
voice-notes 5f0c…e1 170
```

After editing the file, restart the service. The key for [ssh](#without-https-through-ssh) goes into a file of its own as well.

`--vocabulary FILE` gives the server a list of names to favour, one per line, for every caller.

## Install

On the server, as root, with Rust, ffmpeg, curl and Python 3 installed. The model is one `.gguf` file in `/opt/openramble/models/parakeet-ultra-gguf/`. The folder kept its old name; [any of our models](guide.md#speech-models) can be in it.

```bash
git clone https://github.com/mikwiseman/openramble.git && cd openramble
apps/cli/deploy/install.sh
```

`install.sh` builds on the machine itself, checks the model's size and SHA-256 with the new binary before replacing the old one, keeps the previous binary as `.prev`, installs and enables `openramble.service`, restarts it only once no job is running, and waits for `/health`.

The server is the only process on the machine that keeps engines loaded. A second set would compete with it for the same cores and slow every job. So while the server runs, the command-line tool refuses to load engines beside it, and a server that starts during a command-line run waits for it to finish, answering 429 `starting` meanwhile. On that machine, send files to the server.

The service ([`apps/cli/deploy/openramble.service`](../apps/cli/deploy/openramble.service)) runs as a dynamic user with a read-only system, no home, no devices and `IPAddressDeny=any` except localhost, so neither the server nor ffmpeg can reach another machine. It reads the keys through `LoadCredential`, keeps its temporary files in a private `/var/tmp`, and is limited to 7 GB of memory. On a stop, new jobs get 429 `shutting_down` and jobs in flight get up to 25 minutes.

### Without HTTPS, through ssh

[`transcribe-stdin`](../apps/cli/deploy/transcribe-stdin) sends one file from standard input to the server on the same machine and prints the JSON of `output_format=openramble`. As the forced command of an ssh key it lets another machine use the server without an open port:

```bash
ssh -i transcribe_key user@server < recording.m4a
```

Make a key as above, put the line `xi-api-key: <key>` into `/etc/openramble/ssh.header`, name the ssh user in `SSH_USER`, and run `install.sh`. It gives that user the file to read, tries the script, and installs it. If the session ends, the job is cancelled. The exit status is 0 done, 64 bad arguments, 65 no audio, 75 busy, starting or stopping, 129 the session ended, and 1 for anything else.

### HTTPS and the firewall

Caddy terminates HTTPS and forwards to `127.0.0.1:8080` ([`apps/cli/deploy/Caddyfile`](../apps/cli/deploy/Caddyfile)). Replace the example name, install Caddy, and copy the file to `/etc/caddy/Caddyfile`. Caddy obtains its certificate itself.

Allow ssh, and HTTPS only from the callers:

```bash
ufw default deny incoming
ufw allow 22/tcp
ufw allow from <address of a caller> to any port 443 proto tcp
ufw enable
```

Caddy needs port 80 or 443 reachable once from Let's Encrypt to get its certificate; open port 80 for that moment, or use the DNS challenge. If the callers share a private network with this machine, WireGuard is the simpler alternative to HTTPS.

## Capacity

Defaults for a 4-core, 8 GB machine: 4 engines with Q4_K_M, pieces of up to 20 seconds, callers who wait up to 600 s treated as interactive, 8 jobs, 32 connections, uploads up to 2 GiB and audio up to 12 hours. The engine maps the model file into memory, so the engines share its 464 MB. The memory and time below were measured on transcribe.cpp, the engine before Ramble's own, and have not been measured again: each engine added about 390 MB of its own, so four took about 1.6 GB after loading and 2 GB at a job's peak, plus the shared file (an arm64 container of this size, `research/model-upgrade-2026-10/h16-server`). Resident set size counts the shared file once per engine, so read the anonymous memory instead. Disk use per job is the upload until it is decoded, plus 230 MB per hour of audio.

These estimates are from October 2026, with the engine before this one (0.44 engine seconds per second of audio on 4 engines). The server measures its own speed while it works and uses that for its promises:

| Work | About |
|---|---|
| 30 s or 60 s voice note | 7 s; at most 16 s while a meeting runs |
| 4-minute voice note | 28 s |
| Three 4-minute notes at once | the last done at 85 s |
| 20.8-minute track, all speech | 137 s |
| 1-hour participant track | 3.3 min |
| 9.2-hour track, the speaker talking a third of the time | 24 min |

Meeting time and long notes scale with 1/engines; a single piece still takes about 7 seconds, so a short note does not get faster. Use one engine per core.
