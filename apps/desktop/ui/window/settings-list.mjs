// Every setting there is, by the name it has on the page. The page draws them
// from this list and the search looks through it, so what can be found is
// there. As in Setting.swift on the Mac.
//
// `id` is also the id of the row on the page, `name` the id of its words, and
// `former` what it was called before the one window.

export const GROUPS = [
  { id: "dictation", name: "dictating.title" },
  { id: "recordings", name: "meetings.title" },
  { id: "privacy", name: "settings.privacy" },
  { id: "general", name: "settings.general" },
];

export const SETTINGS = [
  { id: "key", group: "dictation", name: "settings.key", former: ["dictating.key"] },
  { id: "microphone", group: "dictation", name: "settings.microphone" },
  { id: "whoIsHeard", group: "dictation", name: "settings.hears", former: ["voiceLock.toggle"] },
  { id: "voice", group: "dictation", name: "settings.voice", former: ["voiceLock.toggle", "voiceLock.reset"] },
  { id: "style", group: "dictation", name: "tone.title" },
  { id: "hebrew", group: "dictation", name: "settings.hebrew" },
  { id: "windowSize", group: "dictation", name: "settings.windowSize" },
  { id: "quieterSound", group: "dictation", name: "settings.quieterSound" },
  { id: "checksWordsTwice", group: "dictation", name: "settings.checksWordsTwice" },
  { id: "cleansOtherVoices", group: "dictation", name: "settings.cleansOtherVoices" },
  { id: "secondEarRu", group: "dictation", name: "settings.secondEarRu" },
  { id: "secondEarEn", group: "dictation", name: "settings.secondEarEn" },
  { id: "pauseMusic", group: "dictation", name: "settings.pauseMusic", former: ["dictating.mediaAutoPause"] },
  { id: "folder", group: "recordings", name: "settings.folder" },
  { id: "keep", group: "privacy", name: "settings.keep", former: ["history.title", "privacy.keepDictations"] },
  { id: "cover", group: "privacy", name: "settings.cover", former: ["privacy.coverHistory"] },
  { id: "everything", group: "privacy", name: "settings.everything", former: ["history.deleteAll", "history.title"] },
  { id: "devices", group: "privacy", name: "settings.devices", former: ["devices.add"] },
  { id: "appearance", group: "general", name: "appearance.title" },
  { id: "solid", group: "general", name: "privacy.solidSurfaces" },
  { id: "language", group: "general", name: "settings.language", former: ["language.title"] },
  { id: "login", group: "general", name: "startup.windows" },
  { id: "speechModel", group: "general", name: "voice.title" },
  { id: "limits", group: "general", name: "computer.title" },
  { id: "howItWorks", group: "general", name: "settings.howItWorks", former: ["guide"] },
  { id: "firstSteps", group: "general", name: "settings.firstSteps" },
  { id: "version", group: "general", name: "settings.version", former: ["about.title", "about.newVersions"] },
  { id: "quit", group: "general", name: "tray.quit" },
];

/** Letters as they are looked for: no capitals and no accents. */
export const plain = (text) => text.normalize("NFD").replace(/\p{Mn}/gu, "").toLocaleLowerCase();

/** The settings that a search finds, in the order of the page. `isHere` says whether this computer has one. */
export function matching(query, label, isHere = () => true) {
  const wanted = plain(query.trim());
  if (!wanted) return [];
  return SETTINGS.filter((setting) => isHere(setting.id) && [setting.name, ...(setting.former ?? [])].some((id) => plain(label(id)).includes(wanted)));
}
