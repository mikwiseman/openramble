// Only generated JSON here. Never print a receipt or a failed comparison's contents.
"use strict";
const { test } = require("node:test");
const assert = require("node:assert/strict");
const { createHash } = require("node:crypto");
const fs = require("node:fs");
const path = require("node:path");
const { spawnSync } = require("node:child_process");
const { audit, predict } = require("./margin.cjs");
const { contrast } = require("./paired.cjs");

const aware = { enrollmentAware: true };
const modes = ["whole", "phrase", "section", "margin", "union", "abstain"];
const fallback = { reason: "profileNotReady", keep: true, ms: 1, voiced: 1 };
const match = { reason: "speakerMatched", keep: true, ms: 1, voiced: 1, whole: .4, best: .5 };
const digest = value => createHash("sha256").update(value).digest("hex");

function fixture(arm = "clean", full = false) {
    const plan = { enroll: {}, takes: [] }, truth = {}, hashes = {}, observations = [];
    for (let group = 0; group < (full ? 6 : 1); group++) {
        const names = ["a", "b", "c"].map(s => "g" + group + s);
        const [a, b] = names;
        const speakers = Object.fromEntries(names.map(p => [p, "s" + p]));
        for (const p of names) {
            plan.enroll[p] = [p + "-0"];
            hashes[p + "-0"] = digest(p + (arm === "noisy" ? "noise" : "clean"));
        }
        function take(kind, voices, seconds = null, db = 0) {
            const id = "take-" + String(plan.takes.length).padStart(3, "0");
            const profiles = kind === "switch" ? names : [a];
            plan.takes.push({ id, profiles });
            hashes[id] = digest(id + (arm === "quiet" ? "quiet" : "mixed"));
            const gap = kind === "no-gap" ? 0 : ["thinking", "wide-gap"].includes(kind) ? 4 : .6;
            let end = 0;
            const turns = voices.map((voice, i) => {
                const start = i ? end + gap : 0;
                end = start + (voice === b && seconds || 1);
                return { voice, start, end, reference: "x", source: voice + (kind === "repeat" ? 0 : i) };
            });
            truth[id] = { group, kind, owner: a, speakers, turns, seconds, db };
            const fields = fn => Object.fromEntries(profiles.map(p => [p, fn()]));
            const words = turns.map(t => ({ text: "x", start: t.start, end: t.start + .25 }));
            const sections = turns.map((t, i) => [i ? Math.round(turns[i-1].end * 16000) : 0,
                Math.round(t.end * 16000)]);
            observations.push({ id, words, text: words.map(w => w.text).join(" "), sections,
                enrolled: fields(() => 12), whole: fields(() => ({ ...match })),
                phrase: fields(() => turns.map(() => ({ ...match }))), phraseMS: fields(() => 1),
                kept: fields(() => words.map((_, i) => i)) });
        }
        take("switch", [a,b,a]);
        if (!full) continue;
        take("no-gap", [a,b,a]);
        take("after", [a,b]);
        take("absent", [b]);
        take("owner", [a,a]);
        take("repeat", [a,a]);
        take("quiet-start", [a,b,a]);
        take("thinking", [a,b,a], null, -12);
        take("wide-gap", [a,b,a]);
        for (const seconds of [.5, 1, 2, 4, 8]) {
            for (const db of [0, -6, -12, -20]) take("pause", [a,b,a], seconds, db);
        }
    }
    return { plan, truth, hashes, observations };
}

function markUnready(input, profile = "g0a", duration = 9) {
    for (const row of input.observations) {
        if (!Object.hasOwn(row.enrolled, profile)) continue;
        row.enrolled[profile] = duration;
        row.whole[profile] = { ...fallback };
        row.phrase[profile] = row.sections.map(() => ({ ...fallback }));
    }
    return input;
}

test("Swift's observed profileNotReady preserves the direction and every mode", () => {
    const input = markUnready(fixture());
    const row = input.observations[0];
    assert.throws(() => audit(input));
    const masks = predict(row, "g0a", aware);
    for (const mode of modes) assert.deepEqual(masks[mode], masks.off);
    const result = audit(input, aware);
    assert.equal(result.evidence.length, 12);
    assert.equal(result.readiness.ready, 2);
    assert.equal(result.readiness.notReady, 1);
    assert.equal(result.readiness.passThrough, 1);
    assert.equal(result.report.switch.phrase.other, result.report.switch.off.other);
    assert.equal(result.report.switch.phrase.lost, result.report.switch.off.lost);
});

test("count profiles once and retain the absent control and reverse direction", () => {
    const input = markUnready(markUnready(markUnready(fixture("noisy", true)), "g0b"), "g0c", 0);
    const pause = input.observations[9];
    pause.words[1].start = pause.words[0].end + .5;
    const { readiness, report, leaks } = audit(input, aware);
    assert.equal(readiness.profiles, 18);
    assert.equal(readiness.ready, 15);
    assert.equal(readiness.queries, 186);
    assert.equal(readiness.passThrough, 31);
    assert.equal(report.reverse.phrase.other, report.reverse.off.other);
    assert.equal(report.switch.phrase.absent[0], 6);
    assert.equal(leaks.filter(l => l.reason === "profileNotReady").length, 20);
});

test("no missing, partial, scored, inconsistent or suppressed fallback", () => {
    for (const change of [
        r => delete r.enrolled.g0a, r => delete r.whole.g0a, r => delete r.kept.g0a,
        r => delete r.phrase.g0a, r => r.phrase.g0a.pop(), r => r.phrase.g0a[0] = match,
        r => r.whole.g0a.keep = false, r => r.phrase.g0a[0].keep = false,
        r => r.phrase.g0a[0].reason = "tooShort", r => r.whole.g0a.reason = "similarityUnavailable",
        r => r.whole.g0a.best = 0, r => r.phrase.g0a[1].whole = .4, r => r.whole.g0a.score = .5,
        r => r.enrolled.g0a = 12, r => r.enrolled.g0a = -1, r => r.enrolled.g0a = null,
        r => r.kept.g0a.pop(), r => r.kept.g0a.reverse(), r => r.kept.g0a[0] = 1,
        r => r.sections.length = 0, r => r.sections[0][0]++, r => r.sections.at(-1)[1]--,
    ]) {
        const input = markUnready(fixture());
        change(input.observations[0]);
        assert.throws(() => audit(input, aware));
    }
});

test("reject bad receipts for ready speakers too, including the absent speaker", () => {
    for (const change of [
        r => r.enrolled.g0a = "12", r => r.enrolled.g0c = Infinity, r => r.enrolled.g0a = 11,
        r => r.kept.extra = [], r => r.enrolled.extra = 12, r => delete r.phraseMS.g0c,
        r => r.phraseMS.g0b = -1, r => r.whole.g0c.keep = 1, r => r.whole.g0c.reason = "profileNotReady",
        r => r.whole.g0a.best = NaN, r => delete r.whole.g0a.whole, r => r.phrase.g0b[0].keep = false,
        r => r.phrase.g0c[1].reason = "similarityUnavailable", r => r.phrase.g0b[0].ms = -1,
        r => r.sections[1][0]++, r => r.sections[0].push(0), r => r.sections.at(-1)[1]--,
        r => r.words[0].start = null, r => r.words[0].end = -1, r => r.words[0].text = "",
        r => r.words.at(-1).end = 100,
        r => r.text = "", r => r.words = [], r => r.decodeOK = false,
    ]) {
        const input = fixture();
        change(input.observations[0]);
        assert.throws(() => audit(input, aware));
    }
});

test("an empty decode needs positive success and earns full owner loss", () => {
    const input = markUnready(fixture());
    const row = input.observations[0];
    row.text = "";
    row.words = [];
    for (const p in row.kept) row.kept[p] = [];
    assert.throws(() => audit(input, aware));
    for (const marker of [false, 1, "true", null]) {
        row.decodeOK = marker;
        assert.throws(() => audit(input, aware));
    }
    row.decodeOK = true;
    const { report } = audit(input, aware);
    assert.equal(report.switch.off.lost, 2);
    assert.equal(report.reverse.whole.lost, 1);
    assert.equal(report.switch.phrase.strict[0], 0);
    row.error = "failed";
    assert.throws(() => audit(input, aware));
    delete row.error;
    row.kept.g0a = [0];
    assert.throws(() => audit(input, aware));
    row.kept.g0a = [];
    row.text = "x";
    assert.throws(() => audit(input, aware));
});

test("duplicate keys and malformed JSON fail without logging any input", () => {
    const root = fs.mkdtempSync("/tmp/app-synthetic-");
    try {
        const { plan, hashes, truth, observations } = fixture();
        for (const [k,v] of Object.entries({ plan, hashes, truth })) {
            fs.writeFileSync(path.join(root, k + ".json"), JSON.stringify(v));
        }
        const raw = JSON.stringify(observations[0]);
        for (const malformed of [raw.replace('"keep":true', '"keep":false,"keep":true'), '["private-test-value"']) {
            fs.writeFileSync(path.join(root, "observations.jsonl"), malformed);
            const result = command("margin.cjs", root, "--enrollment-aware");
            assert.equal(result.status, 1);
            assert.equal(result.stdout.length, 0);
            assert.doesNotMatch(result.stderr.toString(), /private-test-value|take-|g0a/);
        }
        const row = observations[0];
        row.words = [];
        row.text = "";
        for (const p in row.kept) row.kept[p] = [];
        fs.writeFileSync(path.join(root, "observations.jsonl"), JSON.stringify(row));
        const empty = command("margin.cjs", root, "--enrollment-aware");
        assert.equal(empty.status, 1);
        assert.match(empty.stderr.toString(), /empty decode without positive receipt/);
    } finally {
        fs.rmSync(root, { recursive: true, force: true });
    }
});

test("plan, duration, profile coverage and SHA-256 inventory must agree", () => {
    for (const change of [
        x => x.hashes.extra = digest("extra"), x => delete x.hashes["g0a-0"],
        x => x.hashes["g0a-0"] = "bad", x => x.hashes["g0a-0"] = x.hashes["g0b-0"],
        x => x.plan.enroll.g0a.push("g0a-0"), x => x.observations.reverse(),
        x => x.observations[1] = x.observations[0], x => x.observations.pop(),
        x => x.observations[1].enrolled.g0a++, x => x.plan.takes[1].profiles.push("g0c"),
        x => x.truth["take-000"].turns[1].start = 0, x => x.truth["take-000"].group = "0",
    ]) {
        const input = fixture("clean", true);
        change(input);
        assert.throws(() => audit(input, aware));
    }
});

const arm = input => ({ ...input, saved: audit(input, aware) });

test("evidence must match the plan and the current audit even with identical corruption on both sides", () => {
    for (const change of [
        rows => rows.pop(), rows => rows.reverse(), rows => rows[1] = rows[0], rows => rows[0].mode = "off",
        rows => rows[1].profile = "g0c", rows => rows[0].kind = "reverse", rows => rows[0].id = "stale",
        rows => rows[0].other++, rows => rows[0].selected.pop(), rows => rows[0].reference++,
    ]) {
        const left = arm(fixture()), right = arm(fixture("noisy"));
        change(left.saved.evidence);
        change(right.saved.evidence);
        assert.throws(() => contrast(left, right, true, aware));
    }
    const left = arm(fixture()), right = arm(fixture("noisy"));
    right.observations[0].whole.g0c.ms++;
    assert.throws(() => contrast(left, right, true, aware));
});

test("paired gaps use signed differences, shared decoded inputs and the correct arm hashes", () => {
    const clean = fixture(), noisy = markUnready(fixture("noisy"));
    const row = clean.observations[0];
    row.phrase.g0a[1] = { ...match, whole: .1, best: .1, keep: false, reason: "suppressStranger" };
    row.kept.g0a = [0,2];
    row.whole.g0a = { ...row.phrase.g0a[1] };
    const left = arm(clean), right = arm(noisy);
    const delta = contrast(left, right, true, aware);
    assert.deepEqual(delta.switch.phrase.wpm, [-60,null,null]);
    assert.deepEqual(delta.switch.whole.lossPP, [100,null,null]);
    assert.throws(() => contrast(left, right, false, aware));
    for (const change of [
        x => x.hashes["take-000"] = digest("other"), x => x.hashes["g0a-0"] = clean.hashes["g0a-0"],
        x => x.observations[0].words[1].end -= .1, x => x.truth["take-000"].turns[1].reference = "y",
    ]) {
        const altered = structuredClone(noisy);
        change(altered);
        assert.throws(() => contrast(left, arm(altered), true, aware));
    }
    assert.throws(() => contrast(left, arm(markUnready(fixture("quiet"))), false, aware));
});

function savedArms(callback, prepare = () => {}) {
    const root = fs.mkdtempSync("/tmp/app-synthetic-");
    try {
        for (const name of ["quiet", "clean", "noisy"]) {
            const folder = path.join(root, name);
            fs.mkdirSync(folder);
            const input = fixture(name, true);
            prepare(input, name);
            const write = (file, value) => fs.writeFileSync(path.join(folder, file), value);
            for (const field of ["plan", "truth", "hashes"]) write(field + ".json", JSON.stringify(input[field]));
            write("observations.jsonl", input.observations.map(r => JSON.stringify(r)).join("\n") + "\n");
            const result = command("margin.cjs", folder, "--enrollment-aware");
            assert.equal(result.status, 0);
            assert.equal(JSON.parse(result.stdout).evidence.length, 1080);
            write("audit.json", result.stdout);
        }
        callback(root);
    } finally {
        fs.rmSync(root, { recursive: true, force: true });
    }
}

function command(script, ...args) {
    return spawnSync(process.execPath, [path.join(__dirname, script), ...args], { maxBuffer: 4 * 1024 * 1024 });
}

test("paired CLI accepts six non-off modes for each planned direction", () => {
    savedArms(root => {
        const run = command("paired.cjs", root, "--enrollment-aware");
        assert.equal(run.status, 0, "complete six-mode audits were rejected");
        const result = JSON.parse(run.stdout);
        for (const key of ["cleanMinusNoisyEnrollment", "continuousMinusQuiet"]) {
            for (const kind of ["switch", "reverse", "pause"]) assert.deepEqual(Object.keys(result[key][kind]), modes);
        }
        for (const name of ["quiet", "clean", "noisy"]) {
            const file = path.join(root, name, "audit.json");
            const saved = JSON.parse(fs.readFileSync(file, "utf8"));
            saved.evidence = saved.evidence.filter(r => r.mode !== "abstain");
            fs.writeFileSync(file, JSON.stringify(saved));
        }
        assert.equal(command("paired.cjs", root, "--enrollment-aware").status, 1);
    });
});

test("the two changed inventories may not share evaluation and enrollment audio across arms", () => {
    savedArms(root => {
        assert.equal(command("paired.cjs", root, "--enrollment-aware").status, 1);
    }, (input, name) => {
        if (name === "noisy") input.hashes["g0a-0"] = fixture("quiet").hashes["take-000"];
    });
});

test("disk round trip keeps unscored Swift prechecks and refuses a stale audit", () => {
    savedArms(root => {
        const run = command("paired.cjs", root, "--enrollment-aware");
        assert.equal(run.status, 0);
        const result = JSON.parse(run.stdout);
        assert.equal(result.readiness.noisy.notReady, 1);
        assert.equal(result.readiness.noisy.passThrough, 29);
        assert.equal(result.readiness.clean.ready, 18);
        assert.equal(command("margin.cjs", path.join(root, "noisy")).status, 1);
        const receipt = path.join(root, "noisy", "observations.jsonl");
        const raw = fs.readFileSync(receipt, "utf8");
        fs.writeFileSync(receipt, raw.replace('"ms":1', '"ms":2'));
        const stale = command("paired.cjs", root, "--enrollment-aware");
        assert.equal(stale.status, 1);
        assert.equal(stale.stdout.length, 0);
    }, (input, name) => {
        if (name === "noisy") markUnready(input);
        input.observations[29].phrase.g1a[0] = { ...fallback, reason: "tooShort" };
    });
});
