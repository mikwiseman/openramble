// Read-only Stage 1 diagnostic. No dependencies, audio access, fitting or transcript output.
"use strict";
const { createHash } = require("node:crypto");
const { isDeepStrictEqual: same } = require("node:util");
const fs = require("node:fs"), path = require("node:path");
const RATE = 16000;
const THETA = 0.20; // VoiceLockGate.defaultTheta, also DEFAULT_THETA in Rust.
const READY_SECONDS = 12; // VoiceLockGate.defaultRequiredEnrolledSeconds
const MODES = ["off", "whole", "phrase", "section", "margin", "union", "abstain"];
const EVIDENCE_MODES = MODES.slice(1);

// Only fixed validation messages may reach stderr.
class EvidenceError extends Error {}

function check(ok, message) {
    if (!ok) throw new EvidenceError(message);
}

const nonnegative = v => Number.isFinite(v) && v >= 0;
const record = v => v !== null && typeof v === "object" && !Array.isArray(v);
const keysMatch = (obj, keys) => record(obj) && same(Object.keys(obj).sort(), [...keys].sort());
const validKey = s => typeof s === "string" && /^[A-Za-z0-9-]+$/.test(s);
const tokens = s => s.normalize("NFKC").toLowerCase().match(/[\p{L}\p{N}]+/gu) || [];
const total = a => a.reduce((x, y) => x + y, 0);

// One profile on one take. No names, words, other profiles, turn order or gold joins.
// best already includes whole. A null score is an existing precheck abstention.
function select(times, ranges, scores, mode) {
    check(MODES.slice(2).includes(mode), "unknown policy");
    check(Array.isArray(ranges) && scores.length && scores.length === ranges.length && ranges.every((r, j) =>
        Array.isArray(r) && r.length === 2 && Number.isSafeInteger(r[1]) && r[1] > r[0] &&
        r[0] === (j ? ranges[j-1][1] : 0)), "invalid cuts");
    for (const pair of scores) {
        check(pair === null || (pair.length === 2 && pair.every(Number.isFinite) &&
            pair[0] <= pair[1] && pair[0] >= -1.00001 && pair[1] <= 1.00001), "invalid scores");
    }
    const anchor = Math.max(...scores.map(v => v?.[0] ?? -Infinity));
    // Abstention control: only delete when both absolute and relative rules agree.
    const limit = mode === "abstain" ? Math.min(THETA, anchor - THETA) :
        mode === "margin" || mode === "union" ? Math.max(THETA, anchor - THETA) : THETA;
    const reject = scores.map(v => v !== null && v[mode === "section" ? 0 : 1] < limit);
    let last = 0;
    return times.flatMap(([start, end], i) => {
        if (!Number.isFinite(start) || !Number.isFinite(end) || start < last || end <= start) return [i];
        last = start;
        if (end > ranges.at(-1)[1] / RATE) return [i];
        const touched = ranges.flatMap(([a, b], j) => start < b / RATE && end > a / RATE ? [j] : []);
        if (touched.length > 1 && mode !== "union") return [i];
        return touched.length && touched.every(j => reject[j]) ? [] : [i];
    });
}

// Swift checks readiness before the acoustic prechecks. A missing verdict, a failed
// similarity call or a partial pass-through cannot stand in for that observation.
function scorePair(v, ready) {
    check(record(v) && nonnegative(v.voiced) && nonnegative(v.ms), "missing or invalid verdict");
    const fields = ["keep", "reason", "voiced", "ms"];
    if (Object.hasOwn(v, "whole") || Object.hasOwn(v, "best")) fields.push("whole", "best");
    check(keysMatch(v, fields), "unexpected or partial verdict");
    if (!ready || ["tooShort", "tooQuiet", "whisperProfile"].includes(v.reason)) {
        check((ready || v.reason === "profileNotReady") && v.keep === true &&
            v.whole == null && v.best == null, "invalid pass-through");
        return null;
    }
    const keep = v.best >= THETA;
    check(Number.isFinite(v.whole) && Number.isFinite(v.best) && v.whole >= -1.00001 &&
        v.best <= 1.00001 && v.best >= v.whole && v.keep === keep &&
        v.reason === (keep ? "speakerMatched" : "suppressStranger"), "missing or inconsistent score");
    return [v.whole, v.best];
}

function predict(row, profile, { enrollmentAware = false } = {}) {
    const times = row.words.map(w => [w.start, w.end]);
    const sections = row.phrase[profile];
    const seconds = row.enrolled[profile], ready = seconds >= READY_SECONDS;
    check(nonnegative(seconds) && (ready || enrollmentAware === true), "missing or unready enrollment");
    check(Array.isArray(sections) && sections.length > 0 && sections.length === row.sections.length,
        "missing sections");
    scorePair(row.whole[profile], ready);
    check(sections.length !== 1 || same(sections[0], row.whole[profile]), "single section differs from whole");
    const scores = sections.map(v => scorePair(v, ready));
    const off = times.map((_, i) => i);
    const out = { off, whole: row.whole[profile].keep ? off : [] };
    for (const mode of MODES.slice(2)) out[mode] = select(times, row.sections, scores, mode);
    check(same(out.phrase, row.kept[profile]), "recorded Swift phrase mask mismatch");
    return out;
}

// Validate the manifest separately. No reference data enters predict or select.
function validate(plan, truth, hashes, ids) {
    check(ids.length && ids.every(validKey) && new Set(ids).size === ids.length &&
        same(ids, plan.takes.map(t => t.id)) && keysMatch(truth, ids),
        "incomplete, duplicated or reordered takes");
    const files = Object.values(plan.enroll).flat();
    const all = [...files, ...ids];
    check(record(plan.enroll) && Object.keys(plan.enroll).every(validKey) &&
        files.length && Object.values(plan.enroll).every(a => Array.isArray(a) && a.length) &&
        files.every(validKey) && keysMatch(hashes, all) &&
        Object.values(hashes).every(h => typeof h === "string" && /^[a-f0-9]{64}$/.test(h)) &&
        new Set(Object.values(hashes)).size === all.length, "invalid or overlapping audio inventory");
    const person = new Map(), group = new Map(), switches = new Set(), sources = new Map();
    for (const { id, profiles } of plan.takes) {
        const t = truth[id];
        check(Number.isSafeInteger(t.group) && t.group >= 0 && Array.isArray(profiles) &&
            profiles.length === (t.kind === "switch" ? 3 : 1) && profiles[0] === t.owner &&
            new Set(profiles).size === profiles.length && record(t.speakers) && Object.keys(t.speakers).length === 3 &&
            profiles.every(p => validKey(p) && Object.hasOwn(t.speakers, p) && Object.hasOwn(plan.enroll, p)),
            "bad profile plan");
        check(["switch", "no-gap", "after", "absent", "owner", "repeat", "quiet-start", "thinking",
            "wide-gap", "pause"].includes(t.kind) && Array.isArray(t.turns) && t.turns.length &&
            t.turns[0].start === 0 && (t.kind !== "pause" || (Number.isFinite(t.seconds) && t.seconds > 0)),
            "bad trial");
        if (t.kind === "switch") {
            check(!switches.has(t.group) && profiles.length === 3 &&
                same(t.turns.map(x => x.voice), [profiles[0], profiles[1], profiles[0]]),
                "bad switch coverage");
            switches.add(t.group);
        }
        for (const [p, who] of Object.entries(t.speakers)) {
            check((typeof who === "string" && who.length || Number.isSafeInteger(who)) &&
                (!person.has(p) || person.get(p) === who) && (!group.has(p) || group.get(p) === t.group),
                "speaker changed groups");
            person.set(p, who);
            group.set(p, t.group);
        }
        let end = 0;
        for (const x of t.turns) {
            check(nonnegative(x.start) && x.start >= end && Number.isFinite(x.end) && x.end > x.start &&
                Object.hasOwn(t.speakers, x.voice), "invalid reference");
            end = x.end;
            if (x.source == null) continue;
            check(!sources.has(x.source) || sources.get(x.source) === t.group, "source shared across groups");
            sources.set(x.source, t.group);
        }
    }
    check(person.size === new Set(person.values()).size && person.size === switches.size * 3 &&
        same([...person.keys()].sort(), Object.keys(plan.enroll).sort()), "missing or reused speaker");
}

function matches(ref, hyp) {
    let dp = Array(hyp.length + 1).fill(0);
    for (const token of ref) {
        const row = [0];
        hyp.forEach((v, i) => row.push(v === token ? dp[i] + 1 : Math.max(dp[i+1], row[i])));
        dp = row;
    }
    return dp.at(-1);
}

function locations(turns, words, fraction) {
    const cuts = turns.slice(1).map((t, i) => turns[i].end + (t.start - turns[i].end) * fraction);
    return words.map(w => cuts.filter(cut => (w.start + w.end) / 2 >= cut).length);
}

function measure(turns, words, kept, owner, fraction = 0.5) {
    const where = locations(turns, words, fraction);
    const byTurn = turns.map(() => []);
    for (const i of kept) byTurn[where[i]].push(...tokens(words[i].text));
    const sides = [];
    let other = 0, seconds = 0, reference = 0;
    turns.forEach((t, i) => {
        if (t.voice === owner) {
            const ref = tokens(t.reference);
            check(ref.length, "empty owner reference");
            sides.push(ref.length - matches(ref, byTurn[i]));
            reference += ref.length;
        } else {
            other += byTurn[i].length;
            seconds += t.end - t.start;
        }
    });
    return { lost: total(sides), sides, reference, other, seconds };
}

// Exact paired group bootstrap. Six groups have only 462 distinct count vectors.
const weights = new Map();
function draws(n) {
    if (weights.has(n)) return weights.get(n);
    check(n >= 1 && n <= 6, "expected up to six independent triples");
    const out = [];
    function fill(a, remaining, weight) {
        if (a.length + 1 === n) {
            out.push([[...a, remaining], weight]);
            return;
        }
        for (let k = 0; k <= remaining; k++) {
            fill([...a, k], remaining - k, weight);
            weight = weight * (remaining - k) / (k + 1);
        }
    }
    fill([], n, 1);
    weights.set(n, out);
    return out;
}
const round = x => Math.round(x * 10000) / 10000;
function summarize(rows) {
    const groups = [...new Set(rows.map(r => r.group))];
    const byGroup = groups.map(g => rows.filter(r => r.group === g));
    const sums = key => byGroup.map(a => total(a.map(r => r[key])));
    function ratio(num, den, scale) {
        const x = sums(num), y = sums(den);
        if (!total(y)) return null;
        const value = round(scale * total(x) / total(y));
        if (groups.length === 1 || y.some(v => v <= 0)) return [value, null, null];
        const dot = (a, b) => total(a.map((v, i) => v * b[i]));
        const samples = draws(groups.length).map(([a, weight]) => [scale * dot(x, a) / dot(y, a), weight]);
        samples.sort((a, b) => a[0] - b[0]);
        function percentile(p) {
            let count = 0;
            return round(samples.find(([, w]) => (count += w) >= p * groups.length ** groups.length)[0]);
        }
        return [value, percentile(0.025), percentile(0.975)];
    }
    return { n: rows.length, groups: groups.length, lost: total(sums("lost")), reference: total(sums("reference")),
        other: total(sums("other")), seconds: round(total(sums("seconds"))),
        leaky: rows.filter(r => r.other > 0).length,
        wpm: ratio("other", "seconds", 60), vsPhrase: ratio("delta", "seconds", 60),
        lostPct: ratio("lost", "reference", 100), extraPP: ratio("extra", "reference", 100) };
}

function wilson(n, trials) {
    const z = 1.95996398454, p = n / trials;
    const c = p + z*z / (2*trials), d = 1 + z*z / trials;
    const r = z * Math.sqrt((p*(1-p)+z*z/(4*trials)) / trials);
    return [n, round(100 * Math.max(0, (c-r)/d)), round(100 * Math.min(1, (c+r)/d))];
}

function switchCounts(rows) {
    const count = key => wilson(rows.filter(r => r[key]).length, rows.length);
    return { n: rows.length, separated: count("pair"), strict: count("strict"), absent: count("absent") };
}

// Counterexamples, never classifier inputs. Remove a single section's contained words
// at a time, so that a crossing or ambiguous word cannot supply the lower bound.
function diagnostics(row, trial) {
    const { owner, turns, kind } = trial;
    const all = row.words.map((_, i) => i);
    const score = kept => measure(turns, row.words, kept, owner);
    const off = score(all);
    const effects = row.sections.map(([l, r], j) => {
        const m = score(all.filter(i => {
            const w = row.words[i];
            return w.start < l / RATE || w.end > r / RATE || w.end <= w.start;
        }));
        const { whole, best } = row.phrase[owner][j];
        // Swift omits both scores for prechecks. Keep the same shape after a JSON round trip.
        const scores = whole === undefined && best === undefined ? {} : { whole, best };
        return { j, ...scores, other: off.other - m.other, owner: m.lost - off.lost };
    });
    const conflicts = [];
    for (const x of effects) for (const y of effects) {
        if (x.j !== y.j && x.other && y.owner && [x.whole, y.whole, x.best, y.best].every(Number.isFinite)
            && x.whole >= y.whole && x.best >= y.best) {
            conflicts.push({ bystanderSection: x.j, ownerSection: y.j, other: x.other, owner: y.owner });
        }
    }
    const result = { id: row.id, kind, group: trial.group, effects, conflicts };
    if (kind === "repeat") {
        const which = locations(turns, row.words, 0.5);
        const copies = turns.map((_, j) => row.words.flatMap((w,i) => which[i] === j ? tokens(w.text) : []));
        result.sameSource = turns[0].source === turns[1].source;
        result.sameDecode = same(...copies);
        result.offSides = off.sides;
    }
    return result;
}

function validateDecode(row) {
    // The existing Swift receipt has no success bit. Never infer success from an
    // empty string, a kept mask, or the exit status of the entire replay.
    const { text, words } = row;
    const fields = ["id", "text", "words", "enrolled", "whole", "sections", "phrase", "kept", "phraseMS"];
    if (row.decodeOK === true) fields.push("decodeOK");
    check(keysMatch(row, fields) && typeof text === "string" && Array.isArray(words), "invalid or failed decode");
    if (!words.length) {
        check(row.decodeOK === true && !text.trim(), "empty decode without positive receipt");
        return;
    }
    const duration = row.sections.at(-1)?.[1] / RATE;
    check(tokens(text).length && words.every((w, i) => typeof w.text === "string" && w.text.trim() &&
        nonnegative(w.start) && Number.isFinite(w.end) && w.end > w.start && w.end <= duration &&
        (!i || w.start >= words[i-1].start)) &&
        same(tokens(text), words.flatMap(w => tokens(w.text))), "incomplete timed decode");
}

function audit({ plan, observations, hashes, truth }, { enrollmentAware = false } = {}) {
    validate(plan, truth, hashes, observations.map(r => r.id));
    const durations = new Map();
    let queries = 0, passThrough = 0;
    const masks = observations.map((row, i) => {
        const { profiles } = plan.takes[i];
        validateDecode(row);
        check(["enrolled", "whole", "phrase", "kept", "phraseMS"].every(k => keysMatch(row[k], profiles)) &&
            Object.values(row.phraseMS).every(nonnegative), "incomplete profile observations");
        check(Array.isArray(row.sections) && row.sections.at(-1)?.[1] ===
            Math.round(truth[row.id].turns.at(-1).end * RATE), "incomplete section coverage");
        return Object.fromEntries(profiles.map(p => {
            const seconds = row.enrolled[p];
            check(!durations.has(p) || durations.get(p) === seconds, "enrollment changed during replay");
            durations.set(p, seconds);
            queries++;
            if (seconds < READY_SECONDS) passThrough++;
            return [p, predict(row, p, { enrollmentAware })];
        }));
    });
    const data = [], evidence = [], leaks = [];
    observations.forEach((row, i) => {
        const { profiles } = plan.takes[i], { turns, group, kind, seconds } = truth[row.id];
        const [a, b, c] = profiles, words = row.words, selections = masks[i];
        const where = locations(turns, words, 0.5);
        const isSwitch = kind === "switch";
        const speakers = isSwitch ? [a, b] : [a];
        for (const profile of speakers) {
            const out = selections[profile];
            const score = (mode, f) => measure(turns, words, out[mode], profile, f);
            const baseline = score("off"), previous = score("phrase");
            for (const mode of MODES) {
                const m = score(mode);
                const rowData = { mode, group, kind: profile === a ? kind : "reverse", length: seconds, ...m,
                    extra: m.lost - baseline.lost, delta: m.other - previous.other };
                if (isSwitch && profile === a) {
                    const expected = p => where.flatMap((j,k) => turns[j].voice === p ? [k] : []);
                    rowData.pair = new Set(where.filter((_,k) => tokens(words[k].text).length)).size === turns.length
                        && speakers.every(p => same(expected(p), selections[p][mode]))
                        && !same(...speakers.map(p => selections[p][mode].flatMap(k => tokens(words[k].text))));
                    rowData.absent = selections[c][mode].length > 0;
                    rowData.strict = rowData.pair && !rowData.absent;
                }
                data.push(rowData);
                if (kind === "pause" && ["off","phrase","margin","union"].includes(mode)) {
                    for (const f of [0, 1]) {
                        const shifted = score(mode, f);
                        data.push({ mode, group, kind: f ? "rightEdge" : "leftEdge", ...shifted,
                            extra: shifted.lost - score("off", f).lost, delta: shifted.other - score("phrase", f).other });
                    }
                }
                if (mode !== "off") {
                    evidence.push({ id: row.id, profile, mode, group, kind: rowData.kind,
                        seconds: m.seconds, reference: m.reference, other: m.other, lost: m.lost, extra: rowData.extra,
                        sides: m.sides, offSides: baseline.sides, selected: out[mode] });
                }
            }
        }
        if (kind !== "pause") return;
        for (const k of selections[a].phrase) {
            if (turns[where[k]].voice === a) continue;
            const {start, end, text} = words[k];
            const parts = row.sections.flatMap(([l, r], j) => start < r/RATE && end > l/RATE ? [j] : []);
            const v = row.phrase[a][parts[0]];
            const reason = row.whole[a].reason === "profileNotReady" ? "profileNotReady" :
                parts.length !== 1 ? "crossing" : !Number.isFinite(v.whole) ? v.reason :
                v.whole < THETA ? "peakOnly" : "sectionMatch";
            leaks.push({ id: row.id, group, index: k, tokens: tokens(text).length, reason,
                before: parts.map(j => row.phrase[a][j].reason),
                after: MODES.slice(3).filter(m => selections[a][m].includes(k)) });
        }
    });
    const report = {};
    for (const key of new Set(data.map(r => r.kind))) {
        const subset = data.filter(r => r.kind === key);
        report[key] = {};
        for (const mode of new Set(subset.map(d => d.mode))) {
            const sample = subset.filter(r => r.mode === mode);
            report[key][mode] = summarize(sample);
            if (key === "switch") Object.assign(report[key][mode], switchCounts(sample));
        }
    }
    const pauses = data.filter(r => r.kind === "pause");
    const lengths = {}, groups = {};
    for (const [field, dest] of [["length", lengths], ["group", groups]]) {
        for (const k of new Set(pauses.map(r => r[field]))) {
            dest[k] = Object.fromEntries(MODES.map(m =>
                [m, summarize(pauses.filter(r => r[field] === k && r.mode === m))]));
        }
    }
    const checks = observations.map(r => diagnostics(r, truth[r.id]));
    const result = { report, groups, lengths, leaks, evidence, checks };
    if (enrollmentAware) {
        const ready = [...durations.values()].filter(s => s >= READY_SECONDS).length;
        result.readiness = { profiles: durations.size, ready, notReady: durations.size - ready, queries, passThrough };
        // Bind the private audit even to changes that happen to leave every mask unchanged.
        result.inputSHA256 = createHash("sha256").update(JSON.stringify([plan, truth, hashes, observations])).digest("hex");
    }
    return result;
}

function parseJSON(source) {
    // JSON.parse silently overwrites duplicate fields. Compare the number of
    // syntactic keys (skip quoted values, including escapes) with the surviving keys.
    let fields = 0;
    const value = JSON.parse(source, (_, v) => {
        if (record(v)) fields += Object.keys(v).length;
        return v;
    });
    for (const literal of source.matchAll(/"(?:\\.|[^"\\])*"\s*(:)?/g)) {
        if (literal[1]) fields--;
    }
    check(fields === 0, "duplicate JSON field");
    return value;
}

function readInput(root) {
    const read = name => fs.readFileSync(path.join(root, name), "utf8");
    return { truth: parseJSON(read("truth.json")), plan: parseJSON(read("plan.json")),
        hashes: parseJSON(read("hashes.json")),
        observations: read("observations.jsonl").trim().split(/\r?\n/).map(parseJSON) };
}

function cli(run) {
    const [root, flag, ...rest] = process.argv.slice(2);
    if (!root || rest.length || (flag !== undefined && flag !== "--enrollment-aware")) {
        console.error("Expected a saved run directory and optional --enrollment-aware.");
        process.exitCode = 1;
        return;
    }
    try {
        const result = run(root, { enrollmentAware: flag === "--enrollment-aware" });
        process.stdout.write(JSON.stringify(result, null, 2) + "\n");
    } catch (error) {
        // JSON parser and filesystem exceptions can contain private text and paths.
        const reason = error instanceof EvidenceError ? error.message : "incomplete, invalid or stale evidence";
        console.error("Cannot score " + reason + ".");
        process.exitCode = 1;
    }
}

module.exports = { select, measure, validate, summarize, audit, predict, diagnostics,
    parseJSON, readInput, cli, EVIDENCE_MODES };

if (require.main === module) {
    if (process.stdout.isTTY) {
        console.error("Redirect the private audit to a file.");
        process.exitCode = 1;
    } else {
        cli((root, options) => audit(readInput(root), options));
    }
}
