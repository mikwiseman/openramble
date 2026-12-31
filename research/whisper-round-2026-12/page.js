"use strict";
// One sitting: for each take the person starts the app, the page plays, the
// person stops the app, and what it typed is written down as it stands.

const $ = id => document.getElementById(id);
const wait = ms => new Promise(done => setTimeout(done, ms));
const LEAD = 0.3, TAIL = 0.5;      // seconds of silence around a take
const STILL = 700;                 // ms without a change, then Return may say that the text is complete
const NOTHING = 10_000;            // ms without a text, then Return may say that nothing came
const CHANGED = 1.5;               // dB: the app changed the sound while it listened
const RATE = 48_000, PIECE = RATE / 10;   // a tenth of a second is looked at alone
const CHANGED_IT = "the app changed the sound", A_HOLE = "a part of the sound was missing";
const TWO_TEXTS = "a second text came", NO_ANSWER = "it broke off, and nothing may be played once more";
const HANDS = 6;                   // seconds a take costs besides its sound, an estimate
const PEOPLE = 5;                  // so many people, then a pause
const dB = ratio => 20 * Math.log10(ratio);

let app, round, sound, tap, heard = [], queue = [], now = null, last = null, through = 0, source, slow;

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
  // Each line is ticked by whoever looked, at every sitting, and what was ticked is what is written down.
  $("before").replaceChildren(...one.before.map(text => {
    const line = document.createElement("label");
    line.append(Object.assign(document.createElement("input"), { type: "checkbox", name: "before", value: text, required: true }), text);
    return line;
  }));
  $("who").elements.version.value = one.version;
  $("who").elements.more.value = one.setup.split(" | ").filter(part => !one.before.includes(part)).join(" | ");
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
  for (let lag = 0; lag < room; lag++) { const one = at(lag, 8); if (one.r > rough.r) rough = one; }
  for (let lag = Math.max(0, (rough.lag ?? 0) - 3); lag <= Math.min(room - 1, (rough.lag ?? 0) + 3); lag++) {
    const one = at(lag, 1); if (one.r > best.r) best = one;
  }
  return best;
}

/** How much louder or quieter the microphone heard a take than it was played, and what is wrong with that. */
function compare(take) {
  const sent = take.sound.getChannelData(0), back = allHeard();
  const power = (list, from, to) => { let sum = 1e-12; for (let i = Math.max(0, from); i < Math.min(list.length, to); i++) sum += list[i] * list[i]; return sum; };
  // Its loudest second says where the sound begins in what came back.
  let from = 0;
  for (let at = 0; at + RATE <= sent.length; at += PIECE) if (power(sent, at, at + RATE) > power(sent, from, from + RATE)) from = at;
  const { lag = 0 } = likeness(sent.subarray(from, from + RATE), back.subarray(from, from + 1.5 * RATE));
  // A piece is gone if less than a quarter of it came back, also when the neighbours lend it a hundredth of a second.
  let pieces = 0, gone = 0;
  for (let at = 0; at < sent.length; at += PIECE) {
    const own = power(sent, at, at + PIECE);
    if (own < 1e-8 * PIECE) continue;
    pieces++;
    if (power(back, at + lag - RATE / 100, at + lag + PIECE + RATE / 100) < own / 4) gone++;
  }
  const level = Math.round(10 * dB(Math.sqrt(power(back, 0, back.length) / power(sent, 0, sent.length)))) / 10;
  return { level, fault: gone && gone < pieces ? A_HOLE : Math.abs(level) > CHANGED ? CHANGED_IT : "" };
}

async function check(problem = "") {
  $("begin").hidden = true;
  show("check");
  $("check-again").focus();
  $("heard").textContent = problem || "Three short sounds are played and listened to.";
  if (problem) return;
  if (!round.takes.some(take => take.kind === "practice")) {
    $("heard").textContent = "There is no practice sound, so nobody can see whether the app hears anything. prepare.py says what to do.";
    return;
  }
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
  $("box").value = "";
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
  // It was played, broke off, and the ten times are used up: by the rule what didn't come is not written.
  if (app.played.includes(take.take) && app.again >= round.again) {
    await write(take, "empty", { why: NO_ANSWER });
    app.heard.push(take.take);
    queue.shift();
    return ready();
  }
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
  take.state = "starting";
  $("leave").disabled = true;
  await late();
  if (now !== take) return;
  take.state = "playing";
  await write(take.take, "played");
  if (app.played.includes(take.take.take)) app.again++;
  else if (take.take.kind !== "practice") app.played.push(take.take.take);
  $("box").value = "";
  $("do").textContent = "Let it listen.";
  $("tell").textContent = "";
  label("");
  heard = [];
  await play(take.sound, part => { $("bar").firstElementChild.style.width = `${part * 100}%`; });
  await wait(150);
  if (now !== take || take.state !== "playing") return;
  // Whether an app writes while it listens is seen in the practice take. If it doesn't,
  // what came meanwhile was meant for the take before, and this one begins with an empty field.
  if (take.take.kind === "practice") app.live = $("box").value !== "";
  else if (!app.live) { await late(); $("box").value = ""; }
  Object.assign(take, compare(take), { state: "stopping", changed: performance.now() });
  document.body.classList.add("stops");
  $("do").textContent = `Stop ${app.name}.`;
  // The field stays as it is until the person says that the app is done, and is read once.
  let seen = $("box").value, told;
  while (now === take && take.state === "stopping") {
    if ($("box").value !== seen) { seen = $("box").value; take.changed = performance.now(); }
    const still = performance.now() - take.changed, hasText = seen.trim() !== "";
    const button = still < (hasText ? STILL : NOTHING) ? "" : hasText ? "Its text is complete" : "Nothing came";
    if (button !== told) {
      told = button;
      $("tell").textContent = hasText ? "When nothing more comes, press Return." : button ? "Nothing yet. If the app has stopped and nothing comes, press Return." : "Its text comes by itself.";
      label(button);
    }
    await wait(100);
  }
}

async function write({ take, kind }, status, { text = "", why = "", late = false, heardDb = null } = {}) {
  if (kind === "practice") return;
  const row = { app: app.app, version: app.version, setup: app.setup, take, text, status, why, late, heard_db: heardDb };
  const reply = await fetch("answer", { method: "POST", body: JSON.stringify(row) });
  if (!reply.ok) throw new Error(`The answer could not be written: ${await reply.text()}`);
}

async function keep(status, why = "") {
  const take = now, isPractice = take.take.kind === "practice", heardDb = take.level ?? null;
  const text = status === "ok" ? $("box").value.trim() : "", fault = status === "broken" ? "" : take.fault;
  const again = isPractice || app.again < round.again;
  take.state = "kept";
  $("box").value = "";
  source.stop();
  // Where nothing may be played once more the text stays, and its line says what was wrong.
  if (fault) [status, why] = [again ? "broken" : status, fault];
  await write(take.take, status, { text, why, heardDb });
  // What still comes from a take that is played once more, or from practice, belongs to no other.
  last = status === "broken" || isPractice ? null : { take: take.take, text, heardDb };
  if (status !== "broken") {
    queue.shift();
    app.heard.push(take.take.take);
  }
  if (fault) {
    now = null;
    const what = fault === A_HOLE ? `A part of the sound was missing while ${app.name} listened.` : `${app.name} made the sound ${Math.abs(heardDb).toFixed(0)} dB ${heardDb < 0 ? "quieter" : "louder"} while it listened.`;
    return check(`${what} Look for “mute” or “pause other sound” in its settings and switch it off. Then check again: ${again ? "this take is played once more" : "this take stays as it is, because nothing may be played once more"}.`);
  }
  await ready();
}

/** Text that comes after the person went on belongs to the take before: nothing else was dictated. */
async function late() {
  const before = last, text = $("box").value.trim(), waits = now.state !== "playing";
  if (!before || !text || text === before.text) return;
  if (!before.text || before.late && waits) {
    Object.assign(before, { text, late: true });
    return write(before.take, "ok", { text, late: true, heardDb: before.heardDb });
  }
  // It had a text already. Nobody can say whether this one takes its place or goes on after it.
  last = null;
  if (app.again >= round.again) return;
  await write(before.take, "broken", { why: TWO_TEXTS, heardDb: before.heardDb });
  app.heard.splice(app.heard.indexOf(before.take.take), 1);
  queue.splice(waits ? 0 : 1, 0, before.take);
  if (waits) { $("box").value = ""; await ready(); }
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
  else if (now?.state === "stopping" && !$("go").hidden) keep($("box").value.trim() ? "ok" : "empty");
}

$("who").onsubmit = event => {
  event.preventDefault();
  const said = new FormData(event.target);
  app.version = said.get("version").trim();
  app.setup = [...said.getAll("before"), said.get("more").trim()].filter(Boolean).join(" | ");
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
$("box").oninput = () => { clearTimeout(slow); slow = setTimeout(() => { if (now?.state === "ready") late(); }, STILL); };
$("box").onblur = () => setTimeout(() => { if (now && document.hasFocus()) $("box").focus(); });
for (const button of document.querySelectorAll("#sitting button")) button.onmousedown = event => event.preventDefault();
document.addEventListener("keydown", event => {
  if (event.key !== "Enter" || $("sitting").hidden) return;
  event.preventDefault();
  if (!event.repeat) go();
});
home();
