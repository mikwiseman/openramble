// What needs the person on Home, the most urgent first. Home asks for one thing
// at a time. No page and no words, as `HomeNeed` in HomeRules.swift on the Mac.
//
//   microphone   `state` is off (a switch of Windows) or missing
//   model        nothing can be recognized: `state` is missing, damaged or coming
//   ask          the desktop has to ask the person for the key, or whether Ramble
//                may type: `notice`
//   keyStopped   the dictation key fell silent, until Ramble is opened again
//   voiceModel   only the own voice is to be heard, and what tells voices apart
//                is not here. `isComing`: it is on its way
//   voice        the same, and the voice cannot be read
//   notPasted    words that did not land, in `waiting`
//   file         a file that was damaged or cannot be opened: `notice`
//   noKey        this session cannot watch a key, and what to do about it
//   newerModel   dictation works, and a newer model is missing, damaged or coming

import { asked } from "./welcome-rules.mjs";

/** What is said about a file belongs beside what is in it. These are about Home and the list next to it. */
const FILES = ["notice.filesClosed", "notice.historyDamaged", "notice.numbersDamaged"];

export function needs({ microphone, model, isDownloading, notices, hasKey, voiceLock, isVoiceLockComing, waiting = null, isNewerPutAway = false }) {
  const all = [];
  const state = isDownloading ? "coming" : model.problem ? "damaged" : model.ready ? null : "missing";
  const hears = model.ready || model.previousReady;
  // Nothing can be said without these.
  if (microphone === "off" || microphone === "missing") all.push({ kind: "microphone", state: microphone });
  if (state && !hears) all.push({ kind: "model", state });
  if (asked(notices)) all.push({ kind: "ask", notice: asked(notices) });
  if (notices.includes("notice.keyStopped")) all.push({ kind: "keyStopped" });
  // Somebody asked to be heard alone, and everybody is.
  if (voiceLock.enabled && !voiceLock.modelReady) all.push({ kind: "voiceModel", isComing: isVoiceLockComing });
  else if (voiceLock.enabled && voiceLock.unreadable) all.push({ kind: "voice" });
  // Something was said and is not where it belongs.
  if (waiting) all.push({ kind: "notPasted" });
  for (const notice of FILES) if (notices.includes(notice)) all.push({ kind: "file", notice });
  if (state && hears && !(isNewerPutAway && state !== "coming")) all.push({ kind: "newerModel", state });
  // It stays for as long as the session does, so it hides nothing else.
  if (notices.includes("notice.noKey") || (!hasKey && !asked(notices))) all.push({ kind: "noKey" });
  return all;
}
