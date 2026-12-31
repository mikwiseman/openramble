"use strict";
// One sitting: for each take the person starts the app, the page plays, the
// person stops the app, and what it typed is written down as it stands.

const $ = id => document.getElementById(id);
const wait = ms => new Promise(done => setTimeout(done, ms));
const LEAD = 0.3, TAIL = 0.5;      // seconds of silence around a take
const STILL = 1500;                // ms without a change, then the text is final
const NOTHING = 3000;              // ms without a text, then Return says that nothing came
const CHANGED = 1.5;               // dB: the app changed the sound while it listened
const CHANGED_IT = "the app changed the sound";
const HANDS = 6;                   // seconds a take costs besides its sound, an estimate
const PEOPLE = 5;                  // so many people, then a pause
const dB = ratio => 20 * Math.log10(ratio);

let app, round, sound, tap, heard = [], queue = [], now = null, last = null, through = 0, source;

function show(id) {
  for (const part of document.querySelectorAll("section")) part.hidden = part.id !== id;
  $("leave").hidden = id !== "sitting";
  document.body.className = "";
  if (id !== "sitting") $("count").textContent = "";
  $(id).querySelector(".is-ink:not([hidden])")?.focus();
}
const counted = () => round.takes.filter(take => take.kind !== "practice");
const leftOf = one => counted().filter(({ take }) => !one.heard.includes(take));
const minutes = takes => Math.max(1, Math.round(takes.reduce((sum, { seconds }) => sum + seconds + HANDS, 0) / 60));
const peopleOf = takes => new Set(takes.map(({ person }) => person)).size;

// ---- Which app

async function home() {
  now = null;
  round = await (await fetch("round")).json();
  $("rehearsal").hidden = !round.rehearsal;
  $("apps").replaceChildren(...round.apps.map(one => {
    const left = leftOf(one), all = peopleOf(counted()), done = all - peopleOf(left);
    const card = document.createElement("button");
    card.append(Object.assign(document.createElement("b"), { textContent: one.name }), document.createElement("span"), document.createElement("i"));
    card.children[1].textContent = one.out ? "Left out" : left.length ? `${done} of ${all} people, ${minutes(left)} minutes left` : "Done";
    card.children[2].style.setProperty("--part", `${100 * done / all}%`);
    card.disabled = Boolean(one.out) || !left.length;
    card.onclick = () => setup(one);
    return card;
  }));
  show("start");
}

function setup(one) {
  app = one;
  $("setup").querySelector("h1").textContent = one.name;
  $("before").replaceChildren(...one.before.map(text => Object.assign(document.createElement("li"), { textContent: text })));
  $("who").elements.version.value = one.version;
  $("who").elements.setup.value = one.setup || "as installed, English, storing and training off";
  $("out").hidden = one.heard.length > 0;
  show("setup");
}

// ---- The sound

async function openSound() {
  if (sound) return;
  sound = new AudioContext({ sampleRate: 48000, latencyHint: "playback" });
  await sound.audioWorklet.addModule("tap.js");
  const microphone = await navigator.mediaDevices.getUserMedia({
    audio: { echoCancellation: false, noiseSuppression: false, autoGainControl: false, channelCount: 1 },
  });
  tap = new AudioWorkletNode(sound, "tap", { numberOfInputs: 1, numberOfOutputs: 0, channelCount: 1 });
  tap.port.onmessage = ({ data }) => heard.push(data);
  sound.createMediaStreamSource(microphone).connect(tap);
}

function allHeard() {
  const all = new Float32Array(heard.reduce((sum, part) => sum + part.length, 0));
  let at = 0;
  for (const part of heard) { all.set(part, at); at += part.length; }
  heard = [];
  return all;
}

/** Plays a buffer to the system's output and says when it is over. */
function play(buffer, onTime = () => {}) {
  return new Promise(done => {
    source = new AudioBufferSourceNode(sound, { buffer });
    const start = sound.currentTime + 0.05;
    source.connect(sound.destination);
    source.start(start);
    const tick = setInterval(() => onTime(Math.min(1, (sound.currentTime - start) / buffer.duration)), 50);
    source.onended = () => { clearInterval(tick); done(); };
  });
}

/** Three rising tones. They have to come back unchanged and as loud. */
function tones() {
  const rate = 48000, buffer = new AudioBuffer({ length: rate * 1.5, sampleRate: rate }), out = buffer.getChannelData(0);
  for (let tone = 0; tone < 3; tone++) {
    for (let i = 0; i < 0.3 * rate; i++) {
      const t = i / rate, edge = Math.min(1, t / 0.02, (0.3 - t) / 0.02);
      out[(tone * 0.5 + 0.1) * rate + i | 0] = 0.25 * edge * Math.sin(2 * Math.PI * (300 * t + 4000 * t * t));
    }
  }
  return buffer;
}

function likeness(played, back) {
  let best = { r: 0, gain: 0 };
  const energy = played.reduce((sum, x) => sum + x * x, 0);
  // Every 8th sample finds the place, every sample measures it.
  const at = (lag, step) => {
    let cross = 0, own = 0;
    for (let i = 0; i < played.length; i += step) { const x = back[i + lag]; cross += played[i] * x; own += x * x; }
    return { r: cross / (Math.sqrt((energy / step) * own) + 1e-9), gain: (cross * step) / energy, lag };
  };
  const room = back.length - played.length;
  let rough = best;
  for (let lag = 0; lag < room; lag += 2) { const one = at(lag, 8); if (one.r > rough.r) rough = one; }
  for (let lag = Math.max(0, (rough.lag ?? 0) - 3); lag <= Math.min(room - 1, (rough.lag ?? 0) + 3); lag++) {
    const one = at(lag, 1); if (one.r > best.r) best = one;
  }
  return best;
}

async function check(problem = "") {
  $("begin").hidden = true;
  show("check");
  $("check-again").focus();
  $("heard").textContent = problem || "Three short sounds are played and listened to.";
  if (problem) return;
  try { await openSound(); } catch (error) {
    $("heard").textContent = `The browser may not use the microphone (${error.name}). Allow it for this page, then check again.`;
    return;
  }
  await sound.resume();
  heard = [];
  const test = tones();
  await wait(200);
  await play(test);
  await wait(600);
  const back = allHeard();
  const { r, gain } = back.length > test.length ? likeness(test.getChannelData(0), back) : { r: 0, gain: 0 };
  const loud = dB(Math.max(gain, 1e-6));
  if (r < 0.5) $("heard").textContent = "Nothing came back. Output and Input have to be ZoomAudioDevice, both of them.";
  else if (r < 0.97) $("heard").textContent = "Something else is in the sound. Close other apps that play or change it, then check again.";
  else if (Math.abs(loud) > 1) $("heard").textContent = `It comes back ${Math.abs(loud).toFixed(0)} dB too ${loud < 0 ? "quiet" : "loud"}. Turn the Mac’s volume all the way up, and Input volume too, then check again.`;
  else {
    $("heard").textContent = "Yes. They arrive unchanged and just as loud.";
    $("begin").hidden = false;
    $("begin").focus();
  }
}

// ---- The takes

async function begin() {
  queue = [...round.takes.filter(take => take.kind === "practice"), ...leftOf(app)];
  through = 0;
  last = null;
  show("sitting");
  await ready();
}

async function ready() {
  const take = queue[0];
  now = null;
  if (!take) return finish();
  if (last && last.take.person !== take.person && last.take.kind !== "practice" && ++through % PEOPLE === 0) return pause();
  const file = await (await fetch(take.sound)).arrayBuffer();
  const decoded = await sound.decodeAudioData(file);
  const around = new AudioBuffer({ length: Math.ceil(decoded.length + (LEAD + TAIL) * 48000), sampleRate: 48000 });
  around.copyToChannel(decoded.getChannelData(0), 0, LEAD * 48000);
  now = { take, state: "ready", sound: around };
  document.body.className = take.kind === "practice" ? "is-practice" : "";
  const all = counted(), place = all.findIndex(one => one.take === take.take);
  $("count").textContent = place < 0 ? `${app.name}, practice` : `${app.name}, person ${peopleOf(all.slice(0, place + 1))} of ${peopleOf(all)}, take ${all.slice(0, place + 1).filter(({ person }) => person === take.person).length} of ${all.filter(({ person }) => person === take.person).length}, ${minutes(queue)} minutes left`;
  $("do").textContent = `Start ${app.name}.`;
  $("tell").textContent = take.kind === "practice" ? "When it listens, press Return. This one is practice and doesn’t count: its text has to begin with “The kettle is on”. If it doesn’t, the app listens to another microphone." : take.kind === "silent" ? "When it listens, press Return. Half a minute comes in which nobody dictates." : "When it listens, press Return.";
  $("bar").firstElementChild.style.width = "0";
  label("It listens, play");
  $("leave").disabled = false;
  $("box").value = "";
  $("box").focus();
}

/** What Return does now, and whether something may be played once more. */
function label(text) {
  const left = round.again - app.again;
  $("go").textContent = text;
  $("go").hidden = !text;
  $("left").textContent = left > 0 ? `for a technical reason only, ${left} left for this app` : "used up for this app";
  for (const button of $("more").querySelectorAll("button")) button.disabled = now.state === "ready" || left <= 0;
}

async function start() {
  const take = now;
  take.state = "playing";
  $("leave").disabled = true;
  await late();
  await write(take.take, "played");
  if (app.played.includes(take.take.take)) app.again++;
  else if (take.take.kind !== "practice") app.played.push(take.take.take);
  $("box").value = "";
  $("do").textContent = "Let it listen.";
  $("tell").textContent = "";
  label("");
  heard = [];
  await play(take.sound, part => { $("bar").firstElementChild.style.width = `${part * 100}%`; });
  if (now !== take) return;
  await wait(150);
  take.heard = loudness(take);
  take.state = "stopping";
  take.changed = performance.now();
  // An app that types while it listens can still change its mind, so its text
  // is final only when the person says that the app has stopped.
  take.live = $("box").value !== "";
  document.body.classList.add("stops");
  $("do").textContent = `Stop ${app.name}.`;
  $("tell").textContent = take.live ? "When its text stands still, press Return." : "Its text comes by itself.";
  label(take.live ? "It stands still" : "");
  let seen = $("box").value;
  while (now === take && take.state === "stopping") {
    await wait(100);
    if ($("box").value !== seen) { seen = $("box").value; take.changed = performance.now(); }
    const still = performance.now() - take.changed;
    if (take.live) continue;
    if ($("box").value !== "" && still > STILL) await keep("ok");
    else if ($("box").value === "" && still > NOTHING && $("go").hidden) {
      $("tell").textContent = "Nothing yet. If the app has stopped and nothing comes, press Return.";
      label("Nothing came");
    }
  }
}

/** How much louder or quieter the microphone heard it than it was played. */
function loudness(take) {
  const power = list => list.reduce((sum, x) => sum + x * x, 0);
  const back = allHeard();
  if (!back.length) return null;
  return Math.round(10 * dB(Math.sqrt((power(back) + 1e-12) / (power(take.sound.getChannelData(0)) + 1e-12)))) / 10;
}

async function write({ take, kind }, status, { text = "", why = "", late = false, heardDb = null } = {}) {
  if (kind === "practice") return;
  const row = { app: app.app, version: app.version, setup: app.setup, take, text, status, why, late, heard_db: heardDb };
  const reply = await fetch("answer", { method: "POST", body: JSON.stringify(row) });
  if (!reply.ok) throw new Error(`The answer could not be written: ${await reply.text()}`);
}

async function keep(status, why = "") {
  const take = now, text = status === "ok" ? $("box").value : "", heardDb = take.heard ?? null;
  const isChanged = heardDb !== null && Math.abs(heardDb) > CHANGED && app.again < round.again;
  take.state = "kept";
  source.stop();
  if (isChanged && status !== "broken") [status, why] = ["broken", CHANGED_IT];
  await write(take.take, status, { text, why, heardDb });
  if (status !== "broken") {
    last = { take: take.take, text, status, heardDb };
    queue.shift();
    app.heard.push(take.take.take);
  // What still comes from a take that is played once more belongs to no other.
  } else last = null;
  if (why === CHANGED_IT) { now = null; return check(`${app.name} made the sound ${Math.abs(heardDb).toFixed(0)} dB ${heardDb < 0 ? "quieter" : "louder"} while it listened. Look for “mute” or “pause other sound” in its settings and switch it off. Then check again: this take is played once more.`); }
  await ready();
}

/** Text that comes when the next take already waits belongs to the one before. */
async function late() {
  if (!last || !$("box").value) return;
  const text = $("box").value, before = last;
  $("box").value = "";
  Object.assign(before, { text: before.text + text, status: "ok" });
  await write(before.take, "ok", { text: before.text, late: true, heardDb: before.heardDb });
}

function pause() {
  const all = peopleOf(counted()), left = leftOf(app);
  $("so-far").textContent = `${app.name} has heard ${all - peopleOf(left)} of ${all} people, about ${minutes(left)} minutes are left. Everything is kept, so you can also go on another day.`;
  show("pause");
}

function finish() {
  $("end").querySelector("h1").textContent = `${app.name} has heard everybody.`;
  show("end");
}

// ---- What the person does

function go() {
  if (now?.state === "ready") start();
  else if (now?.state === "stopping" && !$("go").hidden) keep($("box").value ? "ok" : "empty");
}

$("who").onsubmit = event => {
  event.preventDefault();
  for (const key of ["version", "setup"]) app[key] = event.target.elements[key].value.trim();
  check();
};
$("out").onclick = async () => {
  await write({ take: "" }, "out", { why: "storing or training can't be switched off" });
  home();
};
$("check-again").onclick = () => check();
$("begin").onclick = begin;
$("go").onclick = go;
for (const button of $("more").querySelectorAll("button")) button.onclick = () => { if (now) keep("broken", button.value); };
$("go-on").onclick = () => { last = null; show("sitting"); ready(); };
for (const id of ["leave", "enough", "next"]) $(id).onclick = home;
$("box").oninput = () => { if (now?.state === "ready") late(); };
$("box").onblur = () => setTimeout(() => { if (now && document.hasFocus()) $("box").focus(); });
for (const button of document.querySelectorAll("#sitting button")) button.onmousedown = event => event.preventDefault();
document.addEventListener("keydown", event => {
  if (event.key !== "Enter" || $("sitting").hidden) return;
  event.preventDefault();
  if (!event.repeat) go();
});
home();
