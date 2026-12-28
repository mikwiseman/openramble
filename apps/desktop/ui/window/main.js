// The start of the window: it asks the app for what the first picture needs,
// and gives every page its file.

import { app, begin, complain, invoke, listen, on, setVoiceLock } from "./app.js";
import { theWindow } from "./frame.js";
import { recorder, followTheTray } from "./recorder.js";
import { chosenPage } from "./chosen.js";
import { coveredPage, unlessCovered } from "./covered.js";
import { dictationPage } from "./dictation.js";
import { dictionaryPage } from "./dictionary.js";
import { gamePage } from "./game.js";
import { guidePage } from "./guide.js";
import { homePage } from "./home.js";
import { livePage } from "./live.js";
import { recordingPage } from "./recording.js";
import { hasSetting, settingsPage } from "./settings.js";
import { voicePage } from "./voice.js";
import { beginsWithWelcome, welcomePage } from "./welcome.js";
import { yearPage } from "./year.js";

/** Whether the ground lets the material of Windows 11 through. Linux and Windows 10 have none. */
function paintSurface() {
  const { os, win11, transparencyEnabled } = app.platform;
  const root = document.documentElement.classList;
  root.toggle("is-linux", os === "linux");
  root.toggle("is-win11", os === "windows" && win11);
  const isForced = new URLSearchParams(location.search).get("solid") === "1";
  root.toggle("solid", isForced || os !== "windows" || !win11 || !transparencyEnabled || app.preferences.solidSurfaces || !app.isFocused);
}

await begin();
paintSurface();
on((changed) => ["platform", "preferences", "focus"].some((one) => changed.has(one)) && paintSurface());

const { frame, focus } = theWindow({
  home: homePage,
  dictionary: dictionaryPage,
  settings: settingsPage,
  dictation: dictationPage,
  recording: unlessCovered(recordingPage),
  chosen: chosenPage,
  covered: coveredPage,
  live: livePage,
  voice: voicePage,
  game: gamePage,
  year: yearPage,
  guide: guidePage,
  welcome: welcomePage,
});
frame.hasSetting = hasSetting;
document.body.append(frame.host);

// The title bar belongs to the system and follows the choice of light and dark.
const tellAppearance = () => {
  let appearance = null;
  try {
    appearance = localStorage.getItem("rambleAppearance");
  } catch {}
  invoke("set_appearance", { appearance: ["light", "dark"].includes(appearance) ? appearance : "system" }).catch(() => {});
};
tellAppearance();
on((changed) => changed.has("appearance") && tellAppearance());

// The tray opened the window for something it cannot do by itself.
listen("tray-asks", (what) => {
  if (frame.place.page.name === "welcome") return;
  if (what === "record") {
    if (recorder.isRunning) frame.go({ name: "live" });
    else recorder.start();
  } else if (what === "settings") frame.openSettings();
  else if (what === "voice") app.voiceLock.profileReady ? setVoiceLock(true) : frame.go({ name: "voice" });
});
// Or it could not do what was asked of it.
listen("tray-problem", (problem) => {
  if (frame.place.page.name === "welcome") return;
  // Home shows how to get the model.
  if (["voice.missing", "voice.damaged"].includes(problem.id)) return frame.go({ name: "home" });
  complain(problem);
});

if (beginsWithWelcome()) frame.go({ name: "welcome" });
else focus();
followTheTray();
