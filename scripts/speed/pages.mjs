// One walk through the window of the Windows and Linux app, for the page it had
// until 0.67 and for the window it has now, so that two revisions can be timed
// by the same steps. windows.mjs takes it through the real app, window.mjs
// through the page alone.

/** What each of the two calls its places. A step that a window does not need has none. */
export const PAGES = {
  // Three views. What was said has one of its own, and it is written out whole there.
  "the old page": {
    answers: "#stage-voice-lock-label:not(:empty)",
    list: "#nav-history",
    first: "#nav-stage",
    settings: "#nav-settings",
    scroller: "#content-scroll",
    rows: ".history > li",
    search: "#history-search",
    dictation: null,
    hour: "#history .meeting-head",
    closesHour: "#history .meeting-head",
    commands: [],
  },
  // One window: what was said always stands at its left, and opens on the sheet.
  "the one window": {
    answers: ".record-word:not(:empty)",
    list: null,
    first: '[data-does="place-home"]',
    settings: '[data-does="place-settings"]',
    scroller: ".list",
    rows: ".row[data-id]",
    search: "#search",
    // The names that library.py and preview.mjs give their recordings: the first lasts an hour.
    dictation: '.row[data-id]:not([data-id^="00000000-"]):not([data-id="hour"])',
    hour: '.row[data-id="hour"], .row[data-id="00000000-0000-4000-8000-000000000001"]',
    closesHour: '[data-does="place-home"]',
    commands: [["microphones"]],
  },
};

/** Waits until the page has words on it. Gives back its name in `PAGES`. */
export async function whichPage(page, timeout = 60_000) {
  const answers = Object.entries(PAGES).map(([name, { answers }]) => [name, answers]);
  const found = await page.waitForFunction((all) => all.find(([, selector]) => document.querySelector(selector))?.[0], answers, { polling: 20, timeout });
  if (await page.$('.sheet[data-page="welcome"]')) throw new Error("the window shows its welcome, and behind it there is nothing to time");
  return found.jsonValue();
}

/** Puts `timed`, `pictures` and `asked` into the page. */
export const watch = (page) =>
  page.evaluate(() => {
    const blocks = [];
    new PerformanceObserver((list) => blocks.push(...list.getEntries())).observe({ entryTypes: ["longtask"] });
    let changedAt = 0;
    new MutationObserver(() => (changedAt = performance.now())).observe(document.body, { childList: true, characterData: true, subtree: true });
    const { invoke } = window.__TAURI__.core;

    /**
     * What `deed` costs: the time to the next picture, the time until nothing on the page changes any more, and
     * the longest stretch in which the page answers nobody.
     */
    window.timed = async (deed) => {
      blocks.length = 0;
      const from = performance.now();
      deed();
      const picture = await new Promise((done) => requestAnimationFrame(() => setTimeout(() => done(performance.now() - from))));
      for (let quietAt = performance.now(); performance.now() - quietAt < 600;) {
        await new Promise((done) => setTimeout(done, 100));
        const last = blocks.at(-1);
        if (last) quietAt = Math.max(quietAt, last.startTime + last.duration);
        // A clock or a sound that plays changes the page for ever.
        if (performance.now() - from < 5000) quietAt = Math.max(quietAt, changedAt);
      }
      return { picture, stands: Math.max(picture, changedAt - from), longest: Math.max(0, ...blocks.map((one) => one.duration)), blocked: blocks.reduce((sum, one) => sum + one.duration, 0) };
    };

    window.pictures = (ms, each) => new Promise((done) => {
      const at = [];
      const turn = (now) => {
        at.push(now);
        each?.(now - at[0]);
        if (now - at[0] < ms) return requestAnimationFrame(turn);
        const gaps = at.slice(1).map((one, before) => one - at[before]).sort((a, b) => a - b);
        done({ perSecond: (gaps.length * 1000) / (now - at[0]), p95: gaps[Math.floor(gaps.length * 0.95)], worst: gaps.at(-1) });
      };
      requestAnimationFrame(turn);
    });

    /** How long the app's own side takes, and how long the thread of its windows is silent meanwhile. */
    window.asked = async (command, values) => {
      let isDone = false, silent = 0;
      const pulse = (async () => {
        while (!isDone) {
          const from = performance.now();
          await invoke("app_version");
          silent = Math.max(silent, performance.now() - from);
        }
      })();
      const from = performance.now();
      const answer = await invoke(command, values).catch(() => null); // a hosted machine has no microphone
      const ms = performance.now() - from;
      isDone = true;
      await pulse;
      return { ms, silent, kilobytes: JSON.stringify(answer ?? null).length / 1000 };
    };
  });

/** What it costs to click there, or to type `text` there. */
export const click = (page, selector) =>
  page.evaluate((selector) => {
    const there = document.querySelector(selector);
    if (!there) throw new Error(`nothing on the page is ${selector}`);
    return window.timed(() => there.click());
  }, selector);
export const type = (page, selector, text) =>
  page.evaluate(([selector, text]) => window.timed(() => {
    const field = document.querySelector(selector);
    field.value = text;
    field.dispatchEvent(new Event("input", { bubbles: true }));
  }), [selector, text]);

/** The whole walk. `say(name, numbers)` gets every step, and nothing for a step this window does not need. */
export async function walk(page, name, say) {
  const at = PAGES[name];
  const step = async (says, selector) => say(says, selector ? await click(page, selector) : null);
  await step("see what was said", at.list);
  say("scroll it", await page.evaluate((selector) => {
    const box = document.querySelector(selector);
    return window.pictures(3000, (ms) => (box.scrollTop = ms * 6));
  }, at.scroller));
  await page.evaluate((selector) => (document.querySelector(selector).scrollTop = 0), at.scroller);
  await step("open Settings", at.settings);
  await step("back to the first page", at.first);
  await step("see what was said again", at.list);
  for (const [says, text] of [["search, a common word", "ka"], ["search, two words", "karan ter"], ["end the search", ""]]) say(says, await type(page, at.search, text));
  await step("open a dictation", at.dictation);
  await step("open an hour's transcript", at.hour);
  await step("close it", at.closesHour);
  for (const [command, values] of [["dictation_history"], ["list_meetings"], ["search_everything", { query: "karan" }], ["numbers"], ["microphone_name"], ...at.commands]) {
    const ask = () => page.evaluate(([command, values]) => window.asked(command, values), [command, values]);
    await ask();
    say(`the app's side: ${command}`, await ask());
  }
}
