// Run with node test_margin.cjs. Synthetic scores only, no recordings.
"use strict";
const { select, measure, validate, summarize, predict, diagnostics } = require("./margin.cjs");

function equal(actual, expected) {
    if (JSON.stringify(actual) !== JSON.stringify(expected)) {
        throw Error("comparison failed");
    }
}

function rejects(check) {
    try { check(); } catch { return; }
    throw Error("invalid evidence accepted");
}

const ranges = [[0, 16000], [16000, 32000], [32000, 48000], [48000, 64000]];
const times = [[0, 0.4], [1, 1.4], [1.9, 2.1], [2, 2.3], [3, 3.4], [3.8, 4.1]];
const scores = [[0.75, 0.8], [0.26, 0.3], [0.1, 0.12], [0.65, 0.7]];
const run = (mode, values = scores) => select(times, ranges, values, mode);
equal(run("phrase"), [0, 1, 2, 4, 5]);
equal(run("margin"), [0, 2, 4, 5]);
equal(run("abstain"), [0, 1, 2, 4, 5]);
equal(run("abstain", scores.map(() => [0.09, 0.1])), [0, 1, 2, 3, 4, 5]);
equal(run("union"), [0, 4, 5]);
equal(run("union", [scores[0], null, scores[2], scores[3]]), [0, 1, 2, 4, 5]);
equal(run("union", [scores[0], [0.1, 0.6], scores[2], scores[3]]), [0, 1, 2, 4, 5]);
equal(run("section", [scores[0], [0.1, 0.6], scores[2], scores[3]]), [0, 2, 4, 5]);
equal(run("margin", scores.map(() => [0.09, 0.1])), [2, 5]);
equal(run("margin", scores.map(() => [0.2, 0.2])), [0, 1, 2, 3, 4, 5]);
equal(run("margin", scores.map(() => null)), [0, 1, 2, 3, 4, 5]);
rejects(() => run("margin", scores.slice(1)));
rejects(() => run("margin", [[0.9, 0.1], ...scores.slice(1)]));
rejects(() => run("margin", [[NaN, 0.1], ...scores.slice(1)]));
rejects(() => select(times, [[0, 1000], ...ranges.slice(1)], scores, "margin"));

const turns = [{ voice: "a", start: 0, end: 1, reference: "Go" },
               { voice: "b", start: 1, end: 3, reference: "Go go go" },
               { voice: "a", start: 3, end: 4, reference: "Go go" }];
const words = times.map(([start, end]) => ({ start, end, text: "go" }));
const result = measure(turns, words, run("union"), "a");
equal([result.lost, result.other, result.seconds, result.reference], [0, 0, 2, 3]);
equal(measure(turns, words, [0, 1, 2, 3], "a").lost, 2);
equal(measure(turns, words, run("union"), "c").other, 3);
const changed = turns.map(t => ({ ...t, voice: t.voice === "b" ? "a" : "b" }));
equal(measure(changed, words, run("union"), "a").other, 3);
equal(run("union"), [0, 4, 5]);

const rows = [{ group: 0, other: 1, seconds: 1, reference: 10, extra: 0, lost: 0, delta: -1 },
              { group: 0, other: 1, seconds: 1, reference: 10, extra: 0, lost: 0, delta: -1 },
              { group: 1, other: 0, seconds: 8, reference: 10, extra: 0, lost: 0, delta: 0 }];
equal(summarize(rows).wpm, [12, 0, 60]);
equal(summarize(rows).vsPhrase, [-12, -60, 0]);

const trial = { group: 0, owner: "a", kind: "switch", turns, speakers: {a: 1, b: 2, c: 3} };
const plan = { enroll: {a: ["e1"], b: ["e2"], c: ["e3"]}, takes: [{id:"x", profiles:["a","b","c"]}] };
const hashes = {x:"0".repeat(64),e1:"1".repeat(64),e2:"2".repeat(64),e3:"3".repeat(64)};
validate(plan, {x:trial}, hashes, ["x"]);
rejects(() => validate(plan, {x:trial}, {...hashes,e1:hashes.x}, ["x"]));
rejects(() => validate(plan, {x:{...trial, speakers:{a:1,b:2,c:1}}}, hashes, ["x"]));
rejects(() => validate(plan, {}, hashes, ["x"]));
rejects(() => validate(plan, {x:trial}, hashes, ["x","x"]));

// Neither speaker labels nor candidate texts nor the other two profiles should affect A.
function verdict([whole, best]) {
    const keep = best >= .2;
    return { whole, best, keep, reason: keep ? "speakerMatched" : "suppressStranger", ms: 1, voiced: 1 };
}
const row = { words, sections: ranges, enrolled: { a: 12 }, whole: { a: verdict(scores[0]) },
    phrase: { a: scores.map(verdict) }, kept: {a: run("phrase")} };
const original = predict(row, "a");
equal(predict({ ...row, truth: changed, phrase: { ...row.phrase, b: [], c: [] },
    words: words.map(w => ({ ...w, text: "changed" })) }, "a"), original);
rejects(() => predict({...row, kept: {a: []}}, "a"));
rejects(() => predict({...row, enrolled: {a: 11}}, "a"));
const inversion = [[0.45,0.5], [0.2,0.3], [0.1,0.12], [0.15,0.19]];
const conflict = diagnostics({ ...row, phrase: { a: inversion.map(([whole,best]) => ({whole,best})) } }, trial);
equal(conflict.conflicts.map(c => [c.other, c.owner]), [[1,1]]);

// Optional read-only checks against the archived screen, independent of the synthetic tests.
function checkPilot(input, baseline, lengths) {
    const { audit } = require("./margin.cjs");
    const { plan, observations, hashes, truth } = input;
    equal(observations.length, 78);
    equal(baseline.length, 78);
    const result = audit(input);
    const { readiness, inputSHA256, ...aware } = audit(input, { enrollmentAware: true });
    equal(readiness, { profiles: 18, ready: 18, notReady: 0, queries: 90, passThrough: 0 });
    equal(inputSHA256.length, 64);
    equal(aware, result);
    for (const [i, row] of observations.entries()) {
        equal(row.id, baseline[i].id);
        const t = truth[row.id], { profiles } = plan.takes[i];
        for (const p of profiles) {
            const masks = predict(row, p);
            const alone = { words: row.words.map(({start,end}) => ({start,end})), sections: row.sections };
            for (const field of ["phrase","whole","kept","enrolled"]) alone[field] = { [p]: row[field][p] };
            equal(predict(alone, p), masks);
            for (const mode of ["off","whole","phrase"]) {
                const old = baseline[i].modes[mode];
                const expected = old.by_profile?.[p] ?? old;
                const measured = measure(t.turns, row.words, masks[mode], p);
                for (const field of Object.keys(measured)) equal(measured[field], expected[field]);
            }
        }
        if (t.kind === "switch") {
            const [a,b,c] = profiles, swap = {...row};
            for (const f of ["phrase","whole","kept","enrolled"]) {
                swap[f] = { [a]:row[f][b], [b]:row[f][a], [c]:row[f][c] };
            }
            for (const [p,q] of [[a,b],[b,a],[c,c]]) equal(predict(swap,p), predict(row,q));
        }
    }
    for (let group = 0; group < 6; group++) {
        const belongs = r => truth[r.id].group === group;
        const takes = plan.takes.filter(belongs);
        const keys = Object.keys(truth[takes[0].id].speakers);
        const enroll = Object.fromEntries(keys.map(p => [p,plan.enroll[p]]));
        const files = [...takes.map(t => t.id), ...Object.values(enroll).flat()];
        const subset = audit({ plan: { takes, enroll }, observations: observations.filter(belongs),
            hashes: Object.fromEntries(files.map(id => [id, hashes[id]])),
            truth: Object.fromEntries(takes.map(r => [r.id,truth[r.id]])) });
        equal(subset.evidence, result.evidence.filter(belongs));
    }
    // Independent synthetic recordings. Each is a single section. No artificial
    // score concatenation, enrollment interpolation or second voice for a decision.
    const count = {};
    for (const { id, whole } of lengths) {
        const [,speaker,ms] = /^v(\d)-(\d+)$/.exec(id);
        const bucket = count[ms] ??= [0,0];
        [speaker, String((+speaker + 1) % 5)].forEach((p,i) => {
            const v = whole[p], score = v.whole == null ? null : [v.whole,v.best];
            const keep = select([[0,1]], [[0,16000]], [score], "margin").length;
            equal(keep, Number(v.keep));
            bucket[i] += keep;
        });
    }
    equal(count,{500:[5,5],1000:[5,3],2000:[5,3],4000:[5,3],8000:[5,3]});
}
module.exports = { checkPilot };

if (require.main === module && process.argv[2]) {
    const fs = require("node:fs"), path = require("node:path");
    const { readInput, parseJSON } = require("./margin.cjs");
    const rows = name => fs.readFileSync(path.join(process.argv[2],name),"utf8").trim().split(/\r?\n/).map(parseJSON);
    try {
        checkPilot(readInput(process.argv[2]), rows("messages.jsonl"), rows("../length/observations.jsonl"));
    } catch {
        console.error("Pilot check failed.");
        process.exitCode = 1;
    }
}
