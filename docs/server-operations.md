# How our own transcription server is run

For the person who runs it. The API, the keys and the installation are in [server.md](server.md).

## The ssh path

WaiWeb reaches the server with ssh and the forced command `/opt/openramble/bin/transcribe-stdin`: one audio file on standard input, OpenRamble JSON on standard output. That script is now a client of the local server ([`apps/cli/deploy/transcribe-stdin`](../apps/cli/deploy/transcribe-stdin), Python 3 and curl), so the ssh path shares the server's engines instead of loading its own copies next to them. Nothing changes for WaiWeb.

When an ssh session without a terminal ends, sshd closes its pipes and sends the command no signal, so `transcribe-stdin` watches for that itself, as the school's `stt-ssh` does. It reads the whole upload into a file with no name before it sends anything, so a session that ends mid-upload sends nothing. While the server works, it notices within a fifth of a second that sshd has closed its end of the output, or that its parent has gone, and stops curl; the connection closes and the server cancels the job. Its exit status follows `stt-ssh`'s: 0 done, 64 bad arguments, 65 no audio, 75 busy, starting or stopping (try again later), 129 the session ended, 1 anything else.

The school reaches the same machine through its own forced command, `stt-ssh` (waiwai `deploy/openramble-stt`), which takes `/var/lib/stt/engine.lock` around each job and ran the command-line tool with three engines of its own. `transcribe-stdin` also accepts the command-line tool's arguments (`--output-dir DIR FILE`, the rest ignored), so `stt-ssh` can run it in place of the tool: `install.sh` sets `BIN=/opt/openramble/bin/transcribe-stdin` in `/etc/openramble-stt.env` (the old file is kept as `.prev`; a `BIN` it does not recognise is left alone). `stt-ssh` keeps its lock, limits, exit codes and clean-up, and its jobs run on the server's engines.

`install.sh` holds `/var/lib/stt/engine.lock` from before the restart until the ssh path is switched, so an ssh job that is running finishes first and none starts in between. Before it replaces `transcribe-stdin`, it sends a second of silence through the new script as the ssh user and expects JSON back, which proves the key, its permissions, curl and the server together; if that fails, nothing on the ssh path changes. An ssh job that was already waiting for the lock with the old command runs afterwards, finds the server holding the engines, and fails with a message instead of loading engines next to them; its caller sends it again.

## What the callers change

**Meetings (waiwai `meeting-stt-scribe.service.ts`). Required before switching.**

- Read the URL and the timeout from the environment: `SCRIBE_URL`, and a timeout of 4 hours.
- Node's fetch gives up after 300 seconds without response headers, and the server answers only when the transcript is ready. Pass an undici `Agent` with `headersTimeout` and `bodyTimeout` equal to that timeout. Without it, any track with more than about 45 minutes of speech fails on the client and locks the meeting for 24 hours.
- Send `deadline_s` equal to the timeout in seconds.
- Label the model `openramble-parakeet-ultra`.
- Stop sending `diarize=true` for single mixed files: it now gets 400.
- Clear the pending receipt after any response from this server, 5xx included, and after a dropped connection. Today only some 4xx and 429 clear it, and anything else locks the track for 24 hours as an outcome that cannot be confirmed. This server never bills, so there is nothing to confirm: a 500 or a crash would otherwise lock the track for a day for no reason.

**OpenStrudel.** Point speech-to-text at the server with its own key, which carries the 170-second wait (see [Keys](server.md#keys)), and keep text-to-speech and key checks on ElevenLabs. A note that the queue of other notes would make late gets 429 at once instead of a timeout. Telegram voice notes (Ogg Opus), m4a and mp4 video notes work as they are. A 30-second note takes about 7 seconds on 4 engines.

## Deploy-day checks

These are for the operator after review, on the real server:

1. With the service stopped (file mode refuses to run next to it), `/usr/bin/time -v openramble --workers 3` and `--workers 4` on the 20.8-minute track, with Q4_K_M and with Q8_0. Choose the engine count and quantization from the wall time and the anonymous memory (`/proc/<pid>/smaps_rollup`).
2. Compare the server with today's command-line run on that track: word differences and wall time.
3. Three real Zoom tracks with `--no-gate` and without it: the gate must keep at least 99% of the words.
4. 30-second, 60-second and 4-minute Opus notes, on an idle server and with a 9-hour job running.
5. A client that disconnects through Caddy cancels its job, and so does an ssh client killed during a job (`kill -9` on WaiWeb's side): the server logs `client_left` within a second.
6. A school lesson through `stt-ssh` after the switch: the server logs it under the `ssh` label, and `ps` shows no `openramble --workers` process.
7. `kill -9` during a job: the service is back within 10 seconds and no disk space is left behind.
8. `systemctl show -p IPAddressDeny,IPAddressAllow openramble`, and an outbound `curl` from inside the sandbox that must fail: `systemd-run -p IPAddressDeny=any -p IPAddressAllow=localhost --wait --pty curl -sS https://example.com`.
9. `systemctl restart openramble` during a job: the job finishes, then the service restarts.
