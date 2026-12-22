# The OpenRamble transcription server

`openramble serve` turns audio files into text for other applications on a Linux server with no graphics card. It speaks the same request and response shape as ElevenLabs Scribe, so a caller written for Scribe needs a new address and key and little else. It runs OpenRamble's own engine on every core, keeps nothing, and makes no outbound connections.

This page describes the API and how to install and run the server. [How our own server is run](server-operations.md) has the ssh path and the checks before a new version goes live.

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

The server never bills and keeps nothing, so no response is ever an outcome to reconcile: after a 5xx, a 502 from the proxy or a dropped connection, nothing happened and the same request can be sent again.

The port answers from the moment the process starts until it exits: 429 `starting` while the engines load, and 429 `shutting_down` while it stops. Between the old process and the new one during a restart the port is closed for well under a second, and Caddy retries the connection meanwhile instead of answering 502 ([`Caddyfile`](../apps/cli/deploy/Caddyfile)).

A wrong key and a declared upload over 2 GiB are answered before the body is read. A 429 for a full server comes after the body has been read, so a caller always sees it, unless the caller sent `Expect: 100-continue`.

### Admission

The server counts the speech ahead of a job in its class and its measured speed, and promises only what it can keep:

```
cost  = running average of engine seconds per audio second (starts at 0.45)
class = interactive if deadline ≤ 600, otherwise batch
ahead = speech of the jobs of the same class already queued or running
        (meeting work is never ahead of an interactive job)
elapsed + 1.15 × mine × cost / engines > deadline → 422 audio_too_long_for_deadline
elapsed + 1.15 × (ahead + mine) × cost / engines > deadline → 429, Retry-After = 1.15 × ahead × cost / engines
otherwise                                         → accepted
```

At most 8 requests are in progress at once; the 9th gets 429. A client that disconnects cancels its job: pieces not yet started are dropped, and the one running finishes and is discarded.

## Keys

`/etc/openramble/keys` holds one line per caller: a label and the SHA-256 of its key. The server never stores a key itself.

```bash
key=$(openssl rand -hex 32)
printf 'meetings %s\n' "$(printf %s "$key" | sha256sum | cut -d' ' -f1)" >> /etc/openramble/keys
echo "$key"   # give this to the caller, once
```

Use one label per caller: `meetings`, `openstrudel` and `ssh`. The label appears in the log, so you can tell the callers apart. A third column sets how long that caller waits in all, in seconds, for requests that send no `deadline_s`. Give OpenStrudel `170`, a little under its 180-second limit, so its voice notes are interactive without any change on its side:

```
openstrudel 5f0c…e1 170
```

After editing the file, restart the service.

`--vocabulary FILE` gives the server a list of names to favour, one per line, for every caller.

The `ssh` key goes in `/etc/openramble/ssh.header` as the line `xi-api-key: <key>`. The ssh forced commands run as their login user (`stt` on wai-stt) and curl reads the key file itself, so the file belongs to root and to that user's group, with mode 0640. `install.sh` sets this, for the user named by `SSH_USER` (default `stt`), and refuses to start if that user does not exist.

## Install

On the server, as root, with Rust, ffmpeg and curl installed. The model is one `.gguf` file in `/opt/openramble/models/parakeet-ultra-gguf/`. The folder kept its old name; [any of our models](guide.md#speech-models) can be in it.

```bash
git clone https://github.com/mikwiseman/openramble.git && cd openramble
apps/cli/deploy/install.sh
```

`install.sh` builds on the machine itself, checks the model's size and SHA-256 with the new binary before replacing the old one, keeps the previous binary as `.prev`, installs and enables `openramble.service`, restarts it only once no job is running, waits for `/health`, and only then switches the [ssh path](server-operations.md#the-ssh-path).

The server is the only process on the machine that keeps engines loaded. A second set, such as a command-line run with `--workers 3`, would compete with its four for the same cores and slow every job, voice notes past their callers' deadlines. `install.sh` creates `/var/lib/openramble/engines.lock` for that: the server holds it while its engines are loaded, a file-mode run of the command-line tool refuses to start while the server holds it, and a server that starts while a file-mode run is going waits for it to finish, answering 429 `starting` meanwhile. Send files to the server instead, as `transcribe-stdin` does.

The service ([`apps/cli/deploy/openramble.service`](../apps/cli/deploy/openramble.service)) runs as a dynamic user with a read-only system, no home, no devices and `IPAddressDeny=any` except localhost, so neither the server nor ffmpeg can reach another machine. It reads the keys through `LoadCredential`, keeps its temporary files in a private `/var/tmp`, and is limited to 7 GB of memory. On a stop, new jobs get 429 `shutting_down` and jobs in flight get up to 25 minutes.

### HTTPS and the firewall

Caddy terminates HTTPS and forwards to `127.0.0.1:8080` ([`apps/cli/deploy/Caddyfile`](../apps/cli/deploy/Caddyfile)). Replace the example name, install Caddy, and copy the file to `/etc/caddy/Caddyfile`. Caddy obtains its certificate itself.

Allow ssh, and HTTPS only from the callers:

```bash
ufw default deny incoming
ufw allow 22/tcp
ufw allow from <meetings-server-ip> to any port 443 proto tcp
ufw allow from <openstrudel-server-ip> to any port 443 proto tcp
ufw enable
```

Caddy needs port 80 or 443 reachable once from Let's Encrypt to get its certificate; open port 80 for that moment, or use the DNS challenge. If the callers share a private network with this machine, WireGuard is the simpler alternative to HTTPS.

## Capacity

Defaults for a 4-core, 8 GB machine (Hetzner CAX21): 4 engines with Q4_K_M, pieces of up to 20 seconds, callers who wait up to 600 s treated as interactive, 8 jobs, 32 connections, uploads up to 2 GiB and audio up to 12 hours. The engines share one copy of the model file. Resident set size counts that file once per engine, so read the anonymous memory instead. Disk use per job is the upload until it is decoded, plus 230 MB per hour of audio.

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
