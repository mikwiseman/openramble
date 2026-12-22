// The page of a recording: the moving field, the sound, and the copy button.
// It stands after reeds.js and field.js in one module, and reaches no network.
{
  const find = (what) => document.querySelector(what);
  const main = find("main");
  const bar = find(".bar");
  const figure = find(".field");
  const said = [...document.querySelectorAll("article p")];
  const seconds = Number(figure?.dataset.seconds) || 0;
  const mirrored = document.documentElement.dir === "rtl";
  const calm = matchMedia("(prefers-reduced-motion: reduce)");

  const clock = (at) => {
    const all = Math.max(0, Math.floor(at));
    const [hours, minutes, rest] = [Math.floor(all / 3600), Math.floor(all / 60) % 60, String(all % 60).padStart(2, "0")];
    return hours ? `${hours}:${String(minutes).padStart(2, "0")}:${rest}` : `${minutes}:${rest}`;
  };
  /** What is being said at a time. */
  const lineAt = (at) => said.findLast((line) => Number(line.dataset.at) <= at + 0.05) ?? said[0];
  const show = (line) => line?.scrollIntoView({ block: "center", behavior: calm.matches ? "auto" : "smooth" });

  const sound = find("#sound") && listen();
  const field = figure && plantField();
  if (bar) bar.hidden = false;
  main.classList.toggle("sounds", Boolean(sound));

  /** The recording as reeds: the wind of the voice goes through them as it plays. */
  function plantField() {
    const loudness = figure.dataset.loudness.split(",").map(Number);
    const canvas = document.createElement("canvas");
    figure.querySelector("svg").style.display = "none";
    figure.prepend(canvas);
    const reeds = growDays(canvas, loudness);
    reeds.choose(-1);
    const here = document.createElement("span");
    here.className = "here";
    here.hidden = true;
    figure.append(here);
    let hand = null;
    let known = 0;

    const across = (event) => {
      const box = figure.getBoundingClientRect();
      const along = Math.min(1, Math.max(0, (event.clientX - box.left) / box.width));
      return mirrored ? 1 - along : along;
    };
    function read(part) {
      known = part;
      reeds.choose(Math.min(loudness.length - 1, Math.floor(part * loudness.length)));
      here.hidden = false;
      here.textContent = clock(part * seconds);
      const [room, wide] = [figure.clientWidth, here.offsetWidth];
      here.style.insetInlineStart = `${Math.min(room - wide, Math.max(0, part * room - wide / 2))}px`;
      figure.setAttribute("aria-valuenow", Math.min(loudness.length - 1, Math.floor(part * loudness.length)));
      figure.setAttribute("aria-valuetext", clock(part * seconds));
    }
    function leave() {
      hand = null;
      here.hidden = true;
      reeds.choose(-1);
    }
    const go = (part) => (sound ? sound.playFrom(part * seconds) : show(lineAt(part * seconds)));
    figure.addEventListener("pointermove", (event) => {
      const part = across(event);
      const x = part * figure.clientWidth;
      if (hand) reeds.brush(x, ((x - hand.x) * 1000) / Math.max(8, event.timeStamp - hand.time));
      hand = { x, time: event.timeStamp };
      read(part);
    });
    figure.addEventListener("pointerleave", leave);
    figure.addEventListener("blur", leave);
    figure.addEventListener("click", (event) => go(across(event)));
    figure.addEventListener("keydown", (event) => {
      const by = { ArrowRight: mirrored ? -1 : 1, ArrowLeft: mirrored ? 1 : -1, ArrowUp: 1, ArrowDown: -1, PageUp: 10, PageDown: -10 }[event.key];
      if (by) read(Math.min(1, Math.max(0, known + by / loudness.length)));
      else if (event.key === "Home") read(0);
      else if (event.key === "End") read(1);
      else if (event.key === "Enter") go(known);
      else return;
      event.preventDefault();
    });
    return {
      /** The sound has come to `at`, `loud` strong. */
      playing(at, loud) {
        const part = seconds ? at / seconds : 0;
        reeds.play(part);
        if (!calm.matches && loud > 0.02) reeds.brush(part * figure.clientWidth, loud * 0.2 * figure.clientWidth);
      },
    };
  }

  /** The sound that lies in the page. It is unpacked when it is first asked for. */
  function listen() {
    const button = find(".play");
    const time = find(".clock b");
    let audio = null;
    let ear = null;
    let wave = null;
    let now = null;

    function unpack() {
      const text = atob(find("#sound").textContent);
      const bytes = new Uint8Array(text.length);
      for (let at = 0; at < text.length; at += 1) bytes[at] = text.charCodeAt(at);
      audio = new Audio(URL.createObjectURL(new Blob([bytes], { type: find("#sound").dataset.kind })));
      for (const event of ["play", "pause", "ended"]) audio.addEventListener(event, turned);
      audio.addEventListener("seeked", moved);
      // One voice on the left and one on the right is how it was recorded, not
      // how anyone wants to hear it: both go to both ears.
      try {
        const context = new AudioContext();
        const both = new GainNode(context, { channelCount: 1, channelCountMode: "explicit" });
        ear = new AnalyserNode(context, { fftSize: 1024 });
        context.createMediaElementSource(audio).connect(both).connect(ear).connect(context.destination);
        wave = new Float32Array(ear.fftSize);
      } catch {
        ear = null;
      }
    }
    function loud() {
      if (!ear) return 0;
      ear.getFloatTimeDomainData(wave);
      return Math.min(1, Math.sqrt(wave.reduce((sum, one) => sum + one * one, 0) / wave.length) * 5);
    }
    function moved() {
      time.textContent = clock(audio.currentTime);
      field?.playing(audio.currentTime, audio.paused ? 0 : loud());
      const line = lineAt(audio.currentTime);
      if (line === now) return;
      // The page follows the voice only while the person reads along with it.
      const box = now?.getBoundingClientRect();
      const follows = box && box.bottom > 0 && box.top < innerHeight;
      now?.classList.remove("now");
      line?.classList.add("now");
      now = line;
      const place = line?.getBoundingClientRect();
      if (follows && (place.bottom > innerHeight * 0.8 || place.top < 0)) show(line);
    }
    function turn() {
      if (audio.paused) return;
      moved();
      requestAnimationFrame(turn);
    }
    function turned() {
      main.classList.toggle("playing", !audio.paused);
      button.setAttribute("aria-label", audio.paused ? button.dataset.play : button.dataset.pause);
      if (!audio.paused) turn();
    }
    async function start() {
      await ear?.context.resume();
      await audio.play().catch(() => {});
    }
    const toggle = () => {
      if (!audio) unpack();
      if (audio.paused) start();
      else audio.pause();
    };
    button.addEventListener("click", toggle);
    addEventListener("keydown", (event) => {
      if (event.key !== " " || event.target.closest("button, a")) return;
      event.preventDefault();
      toggle();
    });
    return {
      playFrom(at) {
        if (!audio) unpack();
        audio.currentTime = at;
        start();
      },
    };
  }

  document.addEventListener("click", (event) => {
    if (!sound) return;
    const time = event.target.closest(".at");
    const line = time ?? event.target.closest("article p");
    // Marking words to copy them is not a wish to hear them.
    if (!line || (!time && !getSelection().isCollapsed)) return;
    if (time?.closest("article")) event.preventDefault();
    sound.playFrom(Number(line.dataset.at));
  });

  const copy = find(".copy");
  copy.hidden = !said.length;
  copy.addEventListener("click", async () => {
    const parts = [find("h1").textContent, find(".when span").textContent, ""];
    const notes = find(".notes");
    if (notes) parts.push(notes.innerText.trim(), "");
    for (const turn of document.querySelectorAll("article")) {
      const [who, when] = [turn.querySelector("b")?.textContent, turn.querySelector(".at").textContent];
      parts.push([`[${when}]`, who && `${who}:`, [...turn.querySelectorAll("p")].map((line) => line.textContent).join(" ")].filter(Boolean).join(" "));
    }
    const text = parts.join("\n");
    try {
      await navigator.clipboard.writeText(text);
    } catch {
      // A page opened from a file may not have the newer clipboard.
      const box = Object.assign(document.createElement("textarea"), { value: text });
      document.body.append(box);
      box.select();
      const done = document.execCommand("copy");
      box.remove();
      if (!done) return;
    }
    const label = copy.textContent;
    if (label === copy.dataset.copied) return;
    copy.textContent = copy.dataset.copied;
    setTimeout(() => (copy.textContent = label), 1500);
  });
}
