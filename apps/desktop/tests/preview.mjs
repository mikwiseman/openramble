// The app's pages in a browser, without the app.
//
//   node apps/desktop/tests/preview.mjs [port]      (8377 unless given)
//
// Serves ui/ on localhost, under the same content policy the app sends, with a
// stand-in for the app's own side: the real language tables, and made-up
// answers for everything else. It is for looking at a page in every language
// and state; it ships with nothing and records nothing.
//
// What a page shows is chosen in its address:
//
//   /index.html?language=ru          the person's choice (none: the system's)
//             &system=he-IL,en-US    the system's languages, first first
//             &model=ready           missing (default), ready, previous, damaged
//             &first=1               a first run: the welcome
//             &started=1             a first run that got past its welcome
//             &microphone=off        ready (default), off (Windows' switch),
//                                    missing; Open Settings turns it on
//             &notices=notice.clipboardOnly,notice.slowProcessor
//             &nokey=1               a session that cannot watch a key
//                                    (Wayland: notice.noKey comes with it)
//             &stall=1               a download that stops arriving halfway
//             &refuse=1              a system that refuses start at sign-in
//             &empty=1               no history yet
//             &window=20             Continue's window closes in 20 seconds
//             &never=1               a History that keeps nothing
//             &othervoice=1          Voice Lock holds a take recorded here
//             &emptied=1             clean-up takes back all of a take
//                                    recorded here
//             &othermic=1            another microphone since the pause
//             &vaultmissed=1         the last note did not reach the vault
//             &noplayerctl=1         a Linux that cannot pause its players
//             &key=rightAlt          the dictation key: rightControl (default),
//                                    rightAlt, rightShift, leftControl
//   /take.html?block=recording       starting, recording, closed, working,
//                                    pasted, copied, kept, voiceLocked,
//                                    failed, nothingToInsert, truncated,
//                                    vaultMissed, noMicrophone,
//                                    microphonePermission, waiting,
//                                    waitingCopied, waitingUnkept
//
// In the page, `__preview.emit(event, payload)` sends what the app would, as
// in `__preview.emit("take-phase", "listening")`.

import { createHash } from "node:crypto";
import { readFileSync, readdirSync } from "node:fs";
import { createServer } from "node:http";
import { extname, join, normalize } from "node:path";
import { fileURLToPath } from "node:url";

const here = fileURLToPath(new URL(".", import.meta.url));
const ui = join(here, "../ui");
const tauri = join(here, "../src-tauri");
const port = Number(process.argv[2]) || 8377;

// The languages, in the order and under the names the app lists them.
const languages = [...readFileSync(join(tauri, "src/l10n.rs"), "utf8").matchAll(/language!\("([a-z]+)", "([^"]+)"\)/g)].map(
  ([, code, name]) => ({ code, name }),
);
const tables = Object.fromEntries(
  readdirSync(join(tauri, "l10n"))
    .filter((name) => name.endsWith(".json") && name !== "notes.json")
    .map((name) => [name.slice(0, -5), JSON.parse(readFileSync(join(tauri, "l10n", name), "utf8"))]),
);
const speechManifest = JSON.parse(readFileSync(join(tauri, "model-manifest.json"), "utf8"));
const speakerManifest = JSON.parse(readFileSync(join(tauri, "speaker-model-manifest.json"), "utf8"));
const manifestTotalBytes =
  speechManifest.files.reduce((sum, file) => sum + file.byteCount, 0) +
  speakerManifest.files.reduce((sum, file) => sum + file.byteCount, 0);
const policy = JSON.parse(readFileSync(join(tauri, "tauri.conf.json"), "utf8")).app.security.csp;

const TYPES = {
  ".html": "text/html; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".mjs": "text/javascript; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".svg": "image/svg+xml",
  ".woff2": "font/woff2",
  ".ttf": "font/ttf",
  ".otf": "font/otf",
  ".png": "image/png",
};

// Runs in the page, before the page's own script.
function standIn(languages, tables, manifestTotalBytes) {
  const asked = new URLSearchParams(location.search);
  const system = (asked.get("system") || "en-US").split(",");
  const spoken = (tag) => {
    const primary = tag.split(/[-_.@]/)[0].toLowerCase();
    return languages.find((language) => language.code === (primary === "iw" ? "he" : primary));
  };
  let chosen = asked.get("language");
  const page = () => {
    const language = languages.find((one) => one.code === chosen) ?? system.map(spoken).find(Boolean) ?? spoken("en");
    const own = system.map(spoken).filter(Boolean);
    const listed = [...new Set([...own, ...languages])];
    return {
      language: language.code,
      locale: system.find((tag) => spoken(tag) === language) ?? language.code,
      direction: language.code === "he" ? "rtl" : "ltr",
      strings: { ...tables.en, ...tables[language.code] },
      languages: listed,
    };
  };

  const heard = {};
  const emit = (event, payload) => (heard[event] ?? []).forEach((handler) => handler({ event, payload }));

  const sizes = { missing: manifestTotalBytes, ready: 0, previous: manifestTotalBytes, damaged: manifestTotalBytes };
  let model = asked.get("model") || "missing";
  const report = () => ({
    ready: model === "ready",
    previousReady: model === "previous",
    detail:
      model === "ready"
        ? null
        : { id: model === "previous" ? "voice.previousReady" : model === "damaged" ? "voice.damaged" : "voice.missing", with: { reason: "model.onnx is 0 bytes" } },
    problem: model === "damaged",
    downloadBytes: sizes[model] ?? 0,
  });

  let terms = [
    { spoken: "century", written: "Sentry" },
    { spoken: "сентри", written: "Sentry" },
    { spoken: "אופן רמבל", written: "OpenRamble" },
  ];
  const nowUnix = Math.floor(Date.now() / 1000);
  let history = [
    { id: "take-3", at: nowUnix - 120, text: "Let’s meet on Wednesday at ten, and bring the printed contract.", voiceLockSuppressed: false, flags: [{ id: "f1", offset_ms: 8000, label: "Contract", created_at_ms: 1 }] },
    { id: "take-2", at: nowUnix - 1400, text: "Поезд уходит в шесть. Встретимся у третьего вагона.", voiceLockSuppressed: false, flags: [] },
    { id: "take-1", at: nowUnix - 90_000, text: "נפגש ביום רביעי בעשר, ליד Sentry.", voiceLockSuppressed: false, flags: [] },
  ];
  if (asked.has("empty")) history = [];
  // `&window=20` closes the Continue window that many seconds from now.
  const continueUntil = (row) => (asked.has("window") ? nowUnix + Number(asked.get("window")) : row.at + 45 * 60);
  let vaultProblem = asked.has("vaultmissed") ? { id: "error.vault", with: { detail: "No space left on device" } } : null;
  let prefs = {
    coverHistory: false,
    keepDictations: asked.has("never") ? "never" : "forever",
    showWordsWhileTalking: false,
    notifyWhenVoiceLeftOut: true,
    toneProfile: "auto",
    whisperMode: false,
    ghostMode: false,
    vaultDir: null,
    vaultMode: "oneFilePerTake",
    rollingWindowMinutes: 45,
    mediaAutoPause: false,
  };

  // The dictation key: its code in the app, and what a key event calls it.
  const KEYS = { rightControl: "ControlRight", rightAlt: "AltRight", rightShift: "ShiftRight", leftControl: "ControlLeft" };
  let key = asked.get("key") in KEYS ? asked.get("key") : "rightControl";

  const waiting = (more) => ({
    kind: "waiting",
    words: "Let’s meet on Wednesday at ten, and bring the printed contract.",
    copied: false,
    job: "paste",
    keptNowhereElse: false,
    key,
    keyDown: false,
    ...more,
  });
  const blocks = {
    starting: { kind: "take", mark: "starting", elapsedMs: 0 },
    recording: { kind: "take", mark: "recording", elapsedMs: 7250 },
    closed: { kind: "take", mark: "closed", elapsedMs: 7250 },
    working: { kind: "take", mark: "working", elapsedMs: 7250 },
    waiting: waiting(),
    waitingLong: waiting({
      words:
        "Let’s meet on Wednesday at ten, and bring the printed contract along with the updated schedule for next quarter, the vendor notes from Tuesday’s review, and the signed appendix for the Madrid office so everyone can verify the numbers in one pass.",
    }),
    waitingCopied: waiting({ copied: true, job: "copy" }),
    waitingUnkept: waiting({ job: "copy", keptNowhereElse: true }),
  };
  const block = () => {
    const name = asked.get("block") || "recording";
    return blocks[name] ?? { kind: "ending", ending: name };
  };

  let atLogin = false;
  let microphone = asked.get("microphone") || "ready";
  let download;
  let voiceLock = {
    enabled: asked.get("voicelock") === "on",
    modelReady: asked.get("voicelock") !== "missing",
    profileReady: asked.get("voicelock") === "on",
    hasProfile: asked.get("voicelock") === "on" || asked.get("voicelock") === "newmic",
    hasOtherMicProfile: asked.get("voicelock") === "newmic",
    enrolledSeconds: asked.get("voicelock") === "on" ? 12 : 0,
    requiredSeconds: 12,
    microphoneName: "USB-C Microphone",
  };
  let teachTimer = null;
  let meetingRec = { state: "idle", activeId: null, elapsedSeconds: 0, systemAudioActive: false, transcribingCount: 0 };
  let meetings = asked.has("empty")
    ? []
    : [
        {
          id: "6F9619FF-8B86-4011-B42D-00C04FC964FF",
          title: null,
          startedAt: "2026-12-10T17:30:00Z",
          startedAtUnix: 1796923800,
          duration: 184,
          transcriptionState: "complete",
          endReason: "stoppedByUser",
          isMeeting: true,
          utteranceCount: 2,
          preview: "Let’s ship offline meetings for Windows and Linux today.",
          utterances: [
            { id: "11111111-2222-4333-8444-555555555555", channel: "microphone", start: 4, end: 11, text: "Let’s ship offline meetings for Windows and Linux today.", isFailed: false },
            { id: "66666666-7777-4888-8999-AAAAAAAAAAAA", channel: "system", start: 12, end: 21, text: "Sounds great, both tracks stay local on disk.", isFailed: false },
          ],
        },
      ];
  const answers = {
    l10n: page,
    set_language: ({ code }) => {
      if (!languages.some((language) => language.code === code)) throw { id: "error.language", with: { detail: `no language "${code}"` } };
      chosen = code;
      emit("language", page());
    },
    dictation_hotkey: () => (asked.has("nokey") ? null : { id: key, code: KEYS[key] }),
    set_dictation_hotkey: ({ key: next }) => {
      if (!(next in KEYS)) throw { id: "error.hotkey", with: { detail: `unknown key "${next}"` } };
      key = next;
      const updated = { id: key, code: KEYS[key] };
      emit("hotkey-changed", updated);
      return updated;
    },
    start_at_login: () => atLogin,
    set_start_at_login: ({ enabled }) => {
      if (asked.has("refuse")) throw { id: "error.startAtLogin", with: { detail: "Access is denied. (os error 5)" } };
      atLogin = enabled;
    },
    voice_lock_status: () => voiceLock,
    set_voice_lock_enabled: ({ enabled }) => {
      voiceLock = { ...voiceLock, enabled };
      return voiceLock;
    },
    reset_voice_lock: () => {
      voiceLock = { ...voiceLock, profileReady: false, hasProfile: false, hasOtherMicProfile: false, enrolledSeconds: 0 };
      return voiceLock;
    },
    start_voice_lock_teaching: ({ fresh } = {}) => {
      if (fresh) {
        voiceLock = { ...voiceLock, profileReady: false, enrolledSeconds: 0 };
      }
      clearInterval(teachTimer);
      let tick = 0;
      teachTimer = setInterval(() => {
        tick++;
        const level = 0.25 + 0.55 * Math.abs(Math.sin(tick * 0.45));
        const accept = tick % 25 === 0;
        if (accept) {
          voiceLock = { ...voiceLock, enrolledSeconds: Math.min(12, voiceLock.enrolledSeconds + 4) };
        }
        const done = voiceLock.enrolledSeconds >= 12;
        if (done) {
          clearInterval(teachTimer);
          voiceLock = { ...voiceLock, enabled: true, profileReady: true, hasProfile: true, hasOtherMicProfile: false, enrolledSeconds: 12 };
        }
        emit("voice-lock-teaching", {
          level,
          enrolledSeconds: voiceLock.enrolledSeconds,
          requiredSeconds: 12,
          accepted: accept,
          rejection: null,
          done,
          status: accept || done ? voiceLock : null,
        });
      }, 60);
      return voiceLock;
    },
    stop_voice_lock_teaching: () => {
      clearInterval(teachTimer);
      teachTimer = null;
    },
    meeting_status: () => meetingRec,
    start_meeting: () => {
      meetingRec = { state: "recording", activeId: "AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE", elapsedSeconds: 0, systemAudioActive: true, transcribingCount: 0 };
      emit("meetings-changed", null);
      return meetingRec;
    },
    stop_meeting: () => {
      const id = meetingRec.activeId || "AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE";
      meetingRec = { state: "idle", activeId: null, elapsedSeconds: 0, systemAudioActive: false, transcribingCount: 0 };
      const created = {
        id,
        title: null,
        startedAt: new Date().toISOString().replace(/\.\d+Z$/, "Z"),
        startedAtUnix: Math.floor(Date.now() / 1000),
        duration: 14,
        transcriptionState: "complete",
        endReason: "stoppedByUser",
        isMeeting: true,
        utteranceCount: 1,
        preview: "Quick local test recording.",
        utterances: [{ id: "99999999-8888-4777-8666-555555555555", channel: "microphone", start: 0, end: 4, text: "Quick local test recording.", isFailed: false }],
      };
      meetings = [created, ...meetings];
      emit("meetings-changed", null);
      return created;
    },
    list_meetings: () => meetings,
    get_meeting_transcript: ({ id }) => {
      const m = meetings.find((row) => row.id === id);
      if (!m) throw { id: "error.meeting", with: { detail: "Recording not found." } };
      return { ...m, systemAudio: { wasRequested: true, everDeliveredBuffers: true, everDeliveredAudio: true }, gaps: [], plainText: "" };
    },
    delete_meeting: ({ id }) => {
      meetings = meetings.filter((row) => row.id !== id);
      emit("meetings-changed", null);
    },
    meetings_folder: () => (asked.get("platform") === "win11" || asked.get("platform") === "win10"
      ? "C:\\Users\\mik\\AppData\\Roaming\\OpenRamble\\Recordings"
      : "~/.local/share/OpenRamble/Recordings"),
    open_meetings_folder: () => {},
    app_version: () => "0.56.1",
    session_notices: () => [...(asked.has("nokey") ? ["notice.noKey"] : []), ...(asked.get("notices") || "").split(",").filter(Boolean)],
    microphone: () => microphone,
    microphone_name: () => "USB-C Microphone",
    preferences: () => ({ ...prefs }),
    set_cover_history: ({ enabled }) => {
      prefs = { ...prefs, coverHistory: Boolean(enabled) };
      return { ...prefs };
    },
    set_keep_dictations: ({ retention }) => {
      prefs = { ...prefs, keepDictations: retention };
      if (retention === "never") history = [];
      return { ...prefs };
    },
    set_show_words_while_talking: ({ enabled }) => {
      prefs = { ...prefs, showWordsWhileTalking: Boolean(enabled) };
      return { ...prefs };
    },
    set_notify_when_voice_left_out: ({ enabled }) => {
      prefs = { ...prefs, notifyWhenVoiceLeftOut: Boolean(enabled) };
      return { ...prefs };
    },
    platform_surface: () => {
      const forced = asked.get("platform");
      const os = forced === "win11" || forced === "win10" ? "windows" : (forced === "macos" ? "macos" : "linux");
      return {
        os,
        win11: forced === "win11",
        transparencyEnabled: forced === "win11" && asked.get("solid") !== "1",
        solidSurfaces: Boolean(prefs.solidSurfaces),
        canPauseMedia: os === "linux" && !asked.has("noplayerctl"),
      };
    },
    set_solid_surfaces: ({ enabled }) => {
      prefs = { ...prefs, solidSurfaces: Boolean(enabled) };
      return { ...prefs };
    },
    copy_last_dictation: () => history.length > 0,
    // Turning the switch on in Settings, which the page notices on coming back.
    open_microphone_settings: () => void (microphone = "ready"),
    model_report: report,
    install_model: () => {
      const total = manifestTotalBytes;
      let received = 0;
      download = setInterval(() => {
        // A network that goes quiet: past the middle, no more bytes arrive.
        if (asked.has("stall") && received > total / 2) return;
        received = Math.min(total, received + Math.ceil(total / 30));
        emit("model-progress", { received, total });
        if (received < total) return;
        clearInterval(download);
        model = "ready";
        emit("model-finished", null);
      }, 120);
    },
    install_speaker_model: () => {
      voiceLock = { ...voiceLock, modelReady: true };
      emit("voice-lock-changed", voiceLock);
    },
    cancel_install: () => {
      clearInterval(download);
      emit("model-finished", null);
    },
    dictionary: () => terms.map((row) => ({ ...row })),
    set_dictionary: ({ rows }) => void (terms = rows),
    library_record: ({ action }) => {
      if (action === "start" && asked.has("othermic")) throw { id: "record.otherMicrophone" };
      const kept = !prefs.ghostMode && prefs.keepDictations !== "never";
      const nothingToInsert = action === "finish" && asked.has("emptied");
      const words = action === "finish" && !kept && !nothingToInsert;
      return {
        unkept: words ? "Let’s meet on Wednesday at ten." : null,
        voiceLocked: words && asked.has("othervoice"),
        vaultMissed: false,
        nothingToInsert,
      };
    },
    library_level: () => 0.45,
    dictation_history: () => history.map((row) => ({ ...row, continueUntil: continueUntil(row) })),
    copy_history_text: () => {},
    delete_history_entry: ({ id }) => void (history = history.filter((row) => row.id !== id)),
    clear_history: () => void (history = []),
    take_block: block,
    take_block_fits: (size) => void (window.__preview.fits = size),
    take_block_act: () => emit("take-block", { kind: "ending", ending: "pasted" }),
    take_block_later: () => emit("take-block", { kind: "hidden" }),
    take_block_type_anyway: () => emit("take-block", { kind: "ending", ending: "pasted" }),
    set_ghost_mode: ({ enabled }) => {
      prefs = { ...prefs, ghostMode: Boolean(enabled) };
      return { ...prefs };
    },
    set_whisper_mode: ({ enabled }) => {
      prefs = { ...prefs, whisperMode: Boolean(enabled) };
      return { ...prefs };
    },
    set_tone_profile: ({ profile }) => {
      prefs = { ...prefs, toneProfile: profile };
      return { ...prefs };
    },
    vault_problem: () => vaultProblem,
    set_vault_settings: ({ vaultDir, vaultMode }) => {
      if (vaultDir && !/^(~|\/|[A-Z]:)/.test(vaultDir)) throw { id: "vault.fullPath", with: { example: "/home/anna/Notes" } };
      vaultProblem = null;
      prefs = { ...prefs, vaultDir: vaultDir || null, vaultMode: vaultMode || "oneFilePerTake" };
      return { ...prefs };
    },
    set_media_auto_pause: ({ enabled }) => {
      prefs = { ...prefs, mediaAutoPause: Boolean(enabled) };
      return { ...prefs };
    },
    set_rolling_window_minutes: ({ minutes }) => {
      prefs = { ...prefs, rollingWindowMinutes: Number(minutes) || 45 };
      return { ...prefs };
    },
    ask_my_rambles: ({ query }) => {
      const q = (query || "").toLowerCase();
      const hits = history
        .filter((h) => h.text.toLowerCase().includes(q) || q.split(/\s+/).some((w) => w.length > 2 && h.text.toLowerCase().includes(w)))
        .map((h) => ({
          document_id: h.id,
          document_title: h.text.slice(0, 32),
          t0_ms: 8000,
          t1_ms: 14000,
          timestamp_label: "[00:08]",
          snippet: h.text,
          score: 0.9,
          lexical_score: 0.8,
          semantic_score: 0.7,
        }));
      return {
        query,
        answer: hits.length ? `${hits[0].snippet} ${hits[0].timestamp_label}` : "",
        citations: hits,
        matched_documents: hits.length,
      };
    },
    get_ramble_stats: () => ({
      totalWords: 1240,
      totalSpeakingSeconds: 480,
      totalTakes: 18,
      averageWpm: 155,
      speedMultiplier: 2.9,
      minutesReclaimed: 15.4,
      hoursReclaimed: 0.26,
      longestUnbrokenSeconds: 95,
      longestUnbrokenWords: 230,
      noisyRescues: 4,
      voiceLockRescues: 3,
      currentStreakDays: 5,
      longestStreakDays: 12,
    }),
    export_bauspiel_stats_svg: ({ title, rows }) =>
      `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 640 360" width="640" height="360"><rect width="640" height="360" rx="16" fill="#F7F4EC"/><rect x="10" y="10" width="620" height="340" rx="10" fill="none" stroke="#141414" stroke-width="2"/><rect x="40" y="120" width="44" height="160" fill="#E03C28"/><rect x="96" y="80" width="44" height="200" fill="#1F56B8"/><rect x="152" y="150" width="44" height="130" fill="#F0B429"/><g font-family="system-ui" font-weight="700" fill="#141414"><text x="28" y="46" font-size="13" letter-spacing="2">${title}</text>${rows.map(([label, value], row) => `<text x="406" y="${69 + row * 52}" font-size="10" letter-spacing="1.5">${label}</text><text x="406" y="${88 + row * 52}" font-size="18">${value}</text>`).join("")}</g></svg>`,
    add_moment_flag: ({ entryId, offsetMs, label }) => {
      const flag = { id: `flag-${Date.now()}`, offset_ms: offsetMs || 0, label: label || null, created_at_ms: Date.now() };
      const row = history.find((h) => h.id === entryId);
      if (row) row.flags = [...(row.flags || []), flag];
      return flag;
    },
    get_moment_flags: ({ entryId }) => (history.find((h) => h.id === entryId)?.flags || []),
    continue_rolling_ramble: ({ entryId, segmentText }) => {
      const row = history.find((h) => h.id === entryId);
      if (row && continueUntil(row) < Date.now() / 1000) throw { id: "history.continueLate", with: {} };
      if (row && segmentText) row.text = `${row.text}\n\n${segmentText}`;
      return { ramble_id: entryId, segments: [] };
    },
    shape_ramble: ({ text, recipe }) => ({
      original: text,
      shaped: recipe === "bullets" ? `- ${text}` : recipe === "action_items" ? `- [ ] ${text}` : text,
      recipe,
    }),
    export_continuity_pack: ({ path }) => ({ path, takesCount: history.length, flagsCount: 1, wordbookCount: terms.length, payloadSha256: "0".repeat(64) }),
    import_continuity_pack: () => ({ addedTakes: 0, addedWordbook: 0, addedFlags: 0, totalTakes: history.length }),
    export_markdown_vault_entry: ({ entryId }) => {
      if (vaultProblem) throw vaultProblem;
      return `/vault/${entryId}.md`;
    },
  };

  try {
    if (asked.has("first")) localStorage.removeItem("openramble.onboardingDone");
    else localStorage.setItem("openramble.onboardingDone", "1");
    if (asked.has("started")) localStorage.setItem("openramble.onboardingStarted", "1");
    else localStorage.removeItem("openramble.onboardingStarted");
    if (asked.get("step")) localStorage.setItem("openramble.onboardingStep", asked.get("step"));
    else localStorage.removeItem("openramble.onboardingStep");
  } catch {}

  window.__preview = { emit, fits: null };
  window.__TAURI__ = {
    core: {
      invoke: async (command, values = {}) => {
        if (!(command in answers)) throw new Error(`the stand-in has no answer for ${command}`);
        return answers[command](values);
      },
    },
    event: {
      listen: async (event, handler) => {
        (heard[event] ??= []).push(handler);
        return () => (heard[event] = heard[event].filter((one) => one !== handler));
      },
    },
  };
}

const script = `(${standIn})(${JSON.stringify(languages)}, ${JSON.stringify(tables)}, ${manifestTotalBytes});\n`;

// The policy as the app completes it: every script and style sheet written
// into a page is let in by name (here by its hash), and nothing else that is
// inline may run or apply.
function policyFor(html) {
  const hashes = (tag) =>
    [...html.matchAll(new RegExp(`<${tag}(?![^>]*\\ssrc=)[^>]*>([\\s\\S]*?)</${tag}>`, "g"))]
      .filter(([, body]) => body.trim())
      .map(([, body]) => `'sha256-${createHash("sha256").update(body.replaceAll("\r\n", "\n")).digest("base64")}'`)
      .join(" ");
  const directives = policy.split(";").map((directive) => directive.trim());
  const styles = directives.findIndex((directive) => directive.startsWith("style-src"));
  directives[styles] += ` ${hashes("style")}`;
  directives.push(`script-src 'self' ${hashes("script")}`);
  return directives.join("; ");
}

createServer((request, response) => {
  const path = decodeURIComponent(new URL(request.url, "http://localhost").pathname);
  if (path === "/__preview.js") {
    response.writeHead(200, { "content-type": TYPES[".js"], "cache-control": "no-store" });
    response.end(script);
    return;
  }
  // A browser asks for this by itself; the app's own window never does.
  if (path === "/favicon.ico") {
    response.writeHead(204).end();
    return;
  }
  const file = join(ui, normalize(path === "/" ? "/index.html" : path));
  if (!file.startsWith(ui)) {
    response.writeHead(403).end();
    return;
  }
  let body;
  try {
    body = readFileSync(file);
  } catch {
    response.writeHead(404).end();
    return;
  }
  const headers = { "content-type": TYPES[extname(file)] ?? "application/octet-stream", "cache-control": "no-store" };
  if (extname(file) === ".html") {
    const html = body.toString("utf8");
    headers["content-security-policy"] = policyFor(html);
    body = html.replace("</head>", '  <script src="/__preview.js"></script>\n  </head>');
  }
  response.writeHead(200, headers);
  response.end(body);
}).listen(port, "127.0.0.1", () => console.log(`http://localhost:${port}/index.html`));
