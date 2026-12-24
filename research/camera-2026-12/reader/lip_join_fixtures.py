"""Generate exact reference fixtures by running the ORIGINAL files/scripts/graph.py functions.

Usage:
    python3 lip_join_fixtures.py [SCRIPTS_DIR] [OUT_JSON]

Runs graph.k_, fuse.spoken, graph.slots, graph.say, fuse.write, and graph.choose
unmodified on made-up n-best lists and made-up scores (English, Russian, repeated
words, empty lists, multi-piece words, numbers/fillers, same-frame caps, and exact
ties) with weights 0.7 and 2.1.
"""
import importlib
import json
import sys
import types
from pathlib import Path

import numpy as np


def _install_rapidfuzz_shim_if_missing():
    """Provide rapidfuzz.distance.Levenshtein.normalized_similarity if rapidfuzz is absent."""
    try:
        import rapidfuzz.distance  # noqa: F401
        return "rapidfuzz"
    except ModuleNotFoundError:
        pass

    def _levenshtein(a, b):
        if a == b:
            return 0
        if not a:
            return len(b)
        if not b:
            return len(a)
        prev = list(range(len(b) + 1))
        for i, ca in enumerate(a, 1):
            curr = [i] + [0] * len(b)
            for j, cb in enumerate(b, 1):
                cost = 0 if ca == cb else 1
                curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
            prev = curr
        return prev[-1]

    class _Levenshtein:
        @staticmethod
        def distance(a, b):
            return _levenshtein(a, b)

        @staticmethod
        def normalized_similarity(a, b):
            m = max(len(a), len(b))
            return 1.0 if m == 0 else 1.0 - _levenshtein(a, b) / m

    rf = types.ModuleType("rapidfuzz")
    rf_dist = types.ModuleType("rapidfuzz.distance")
    rf_dist.Levenshtein = _Levenshtein
    rf.distance = rf_dist
    sys.modules["rapidfuzz"] = rf
    sys.modules["rapidfuzz.distance"] = rf_dist
    return "exact-levenshtein-shim"


class SyntheticRamble:
    """Deterministic ear model matching graph.py's Ramble interface."""

    def __init__(self, pieces, blank, durations, pred_bias):
        # pieces: list of [text, starts_word]
        self._pieces = [(s, bool(st)) for s, st in pieces]
        self.NT = len(self._pieces)
        self.blank = blank
        self.dur = list(durations)
        self._pred_bias = {int(k): np.asarray(v, dtype=np.float64) for k, v in pred_bias.items()}
        self._zero_p = np.zeros(self.NT + len(self.dur), dtype=np.float64)
        self.memo = {}

    def tok(self, k):
        return self._pieces[k]

    def text(self, ids):
        out = []
        for idx in ids:
            s, st = self._pieces[idx]
            if st and out:
                out.append(" ")
            out.append(s)
        return "".join(out)

    def step(self, st, last):
        key = -1 if last is None else int(last)
        nxt = (0 if st is None else st) + 1
        p = self._pred_bias.get(key, self._zero_p).copy()
        return nxt, p

    def joint(self, e_frame, P):
        return np.asarray(e_frame, dtype=np.float64)[None, :] + P


class SyntheticLipScorer:
    """Deterministic lip scorer matching graph.py's Lips.word / Lips.end interface."""

    def __init__(self, word_scores, end_scores, default_word=-5.0, default_end=-1.0):
        # word_scores: {"prev1 prev2|word": score}
        self._word = dict(word_scores)
        self._end = dict(end_scores)
        self._default_word = float(default_word)
        self._default_end = float(default_end)

    def word(self, pre, w):
        key = (" ".join(pre)) + "|" + w
        score = self._word.get(key, self._default_word)
        return float(score), pre + (w,)

    def end(self, pre):
        key = " ".join(pre)
        return float(self._end.get(key, self._default_end))


class SyntheticLipDecoder:
    """Deterministic lip decoder matching graph.py's say(L, enc, beam) interface."""

    def __init__(self, sym_list, step_logp, default_logp):
        # sym_list: index -> symbol string (0=<pad>, 1=<s>, 2=</s>, 3=<unk>, ...)
        self.sym = {w: i for i, w in enumerate(sym_list)}
        self._step_logp = {tuple(int(x) for x in k.split(",") if x): np.asarray(v, dtype=np.float64)
                           for k, v in step_logp.items()}
        self._default_logp = np.asarray(default_logp, dtype=np.float64)
        self.node = {}

    def look(self, enc):
        self.node = {(): (0, self._step_logp.get((), self._default_logp).copy())}

    def run(self, pre, tok, cache):
        lp = self._step_logp.get(pre, self._default_logp).copy()
        return cache + 1, lp


def build_fixtures(scripts_dir):
    lev_backend = _install_rapidfuzz_shim_if_missing()
    sys.path.insert(0, str(scripts_dir))
    graph = importlib.import_module("graph")
    fuse = importlib.import_module("fuse")

    # 1. k_ cases
    k_inputs = [
        "", "   ", "Hello!", "don't", "well-known", "foo_bar", "42nd",
        "café", "Ёжик", "ёлка", "ПРИВЕТ,", "подъезд-2", "100%", "—", "ΟΔΟΣ",
    ]
    k_cases = [{"input": s, "expected": graph.k_(s)} for s in k_inputs]

    # 2. spoken cases
    spoken_inputs = [
        "", "Hello", "don't", "won’t", "'til", "um", "uh", "umm", "hmm",
        "well-known", "0", "000", "7", "19", "21", "100", "105", "1984", "1905",
        "2000", "2026", "3500", "1234567", "01234567", "000000000000000000001",
        "2cats", "привет", "ёлка", "hello123", "um'", "'",
    ]
    spoken_cases = [{"input": s, "expected": fuse.spoken(s)} for s in spoken_inputs]

    # 3. slots cases
    slots_inputs = [
        ("empty_list", []),
        ("single_empty", [""]),
        ("two_empties", ["", ""]),
        ("leading_empty", ["", "hello world"]),
        ("single_english", ["the cat sat"]),
        ("english_nbest", [
            "the cat sat on the mat",
            "the bat sat on mat",
            "a cat sat on the big mat",
        ]),
        ("russian_nbest_yo", [
            "Ёжик шёл домой.",
            "ежик шел к дому",
            "ёжик шёл, домой!",
        ]),
        ("mixed_en_ru", [
            "привет hello world",
            "привет hallo мир",
        ]),
        ("repeated_words_en", [
            "the the cat cat",
            "the cat",
            "the the the cat",
        ]),
        ("repeated_words_ru", [
            "да да нет да",
            "да нет да",
        ]),
        ("alignment_ties", [
            "alpha beta",
            "gamma",
        ]),
        ("swap_tie", [
            "aa bb",
            "bb aa",
        ]),
        ("insert_tie", [
            "cat dog",
            "cat cat dog",
        ]),
        ("punctuation_only_tokens", [
            "hello, ... world!",
            "hello — world",
        ]),
    ]
    slots_cases = []
    for name, sents in slots_inputs:
        S = graph.slots(sents)
        # Preserve exact dict insertion order as list of [key, word] pairs
        slots_cases.append({
            "name": name,
            "sentences": sents,
            "expected": [[[k, v] for k, v in slot.items()] for slot in S],
        })

    # 4. say cases
    say_vocab = [
        "<pad>", "<s>", "</s>", "<unk>",
        "\u2581the", "\u2581cat", "\u2581bat", "\u2581sat",
        "\u2581big", "\u2581mat", "\u2581on", "\u2581привет",
        "\u2581мир", "\u2581пир", "s", "ter",
        "\u2581a", "\u2581b", "\u2581c", "\u2581d",
        "\u2581e", "\u2581f",
    ]
    V = len(say_vocab)
    assert V > 20, "vocab must exceed 2*beam for np.argpartition"

    def lp_vec(overrides, floor=-10.0):
        v = [floor] * V
        for idx, val in overrides.items():
            v[idx] = val
        return v

    say_cases = []
    # 4a: multi-step beam search with length-normalization reordering & masking 0,1,3
    step_4a = {
        "": lp_vec({0: 5.0, 1: 5.0, 3: 5.0, 4: -0.4, 5: -0.6}),  # 0,1,3 must be masked to -99
        "4": lp_vec({5: -0.5, 6: -0.7, 2: -2.0}),                 # the -> cat / bat / </s>
        "5": lp_vec({2: -0.8, 7: -0.3}),                          # cat -> </s> / sat
        "4,5": lp_vec({7: -0.2, 2: -0.5}),                        # the cat -> sat / </s>
        "4,6": lp_vec({7: -0.25, 2: -0.9}),                       # the bat -> sat / </s>
        "5,7": lp_vec({2: -0.2}),                                 # cat sat -> </s>
        "4,5,7": lp_vec({2: -0.15}),                              # the cat sat -> </s>
        "4,6,7": lp_vec({2: -0.1}),                               # the bat sat -> </s>
    }
    dec_4a = SyntheticLipDecoder(say_vocab, step_4a, lp_vec({2: -0.5}))
    out_4a = graph.say(dec_4a, np.zeros((15, 4), dtype=np.float32), beam=4)
    say_cases.append({
        "name": "english_beam_and_masking",
        "vocab": say_vocab,
        "enc_len": 15,
        "beam": 4,
        "step_logp": step_4a,
        "default_logp": lp_vec({2: -0.5}),
        "expected": [[t, s] for t, s in out_4a],
    })

    # 4b: Russian pieces + exact tie across two finished beams (scores distinct within each argpartition)
    step_4b = {
        "": lp_vec({11: -0.5, 4: -0.6}),            # "привет" (-0.5) vs "the" (-0.6)
        "11": lp_vec({12: -0.7, 13: -0.6}),         # "привет пир" (-1.1), "привет мир" (-1.2)
        "4": lp_vec({5: -0.5}),                     # "the cat" (-1.1) — exact tie with "привет пир"!
        "11,13": lp_vec({2: -0.2}),                 # total -1.3 / 3
        "4,5": lp_vec({2: -0.2}),                   # total -1.3 / 3 (exact tie!)
        "11,12": lp_vec({2: -0.2}),                 # total -1.4 / 3
    }
    dec_4b = SyntheticLipDecoder(say_vocab, step_4b, lp_vec({2: -0.3}))
    out_4b = graph.say(dec_4b, np.zeros((9, 4), dtype=np.float32), beam=3)
    say_cases.append({
        "name": "russian_and_beam_exact_tie",
        "vocab": say_vocab,
        "enc_len": 9,
        "beam": 3,
        "step_logp": step_4b,
        "default_logp": lp_vec({2: -0.3}),
        "expected": [[t, s] for t, s in out_4b],
    })

    # 5. choose cases (weights 0.7 and 2.1!)
    pieces = [
        ["<blk>", False],      # 0 blank
        ["<unk>", True],       # 1 special (must be skipped by tokens())
        ["the", True],         # 2
        ["cat", True],         # 3
        ["bat", True],         # 4
        ["sat", True],         # 5
        ["mat", True],         # 6
        ["s", False],          # 7 continuation
        [",", False],          # 8 punctuation inside
        ["um", True],          # 9 filler
        ["2", True],           # 10 digit
        ["привет", True],      # 11 Russian
        ["мир", True],         # 12 Russian
        ["пир", True],         # 13 Russian
        ["ёжик", True],        # 14 Russian yo
        ["да", True],          # 15 Russian
        ["нет", True],         # 16 Russian
        ["'", True],           # 17 empty-key word-start punctuation
    ]
    NT = len(pieces)
    durs = [0, 1, 2, 3, 4]
    ND = len(durs)

    def frame(tok_logits, dur_logits=None):
        v = [-8.0] * NT + (dur_logits if dur_logits is not None else [-4.0, 0.0, -3.5, -5.0, -6.0])
        for idx, val in tok_logits.items():
            v[idx] = val
        return v

    choose_cases = []

    def add_choose_case(name, sentences, frames, pred_bias, lip_cfg, lam=0.7, bonus=2.1, beam=16, margin=12.0):
        R = SyntheticRamble(pieces, 0, durs, pred_bias)
        L = None if lip_cfg is None else SyntheticLipScorer(
            lip_cfg["word_scores"], lip_cfg["end_scores"],
            lip_cfg.get("default_word", -5.0), lip_cfg.get("default_end", -1.0),
        )
        E = np.asarray(frames, dtype=np.float64) if frames else np.zeros((0, NT + ND), dtype=np.float64)
        S = graph.slots(sentences)
        res = graph.choose(R, E, L, S, lam, bonus, beam=beam, margin=margin) if len(E) and S else []
        choose_cases.append({
            "name": name,
            "pieces": pieces,
            "blank": 0,
            "durations": durs,
            "sentences": sentences,
            "frames": frames,
            "pred_bias": {str(k): v for k, v in pred_bias.items()},
            "lip": lip_cfg,
            "lam": lam,
            "bonus": bonus,
            "beam": beam,
            "margin": margin,
            "expected": [[t, a, l, n] for t, a, l, n in res],
        })

    # 5a: English lips flip ear's slight preference for "bat" to "cat" (0.7 & 2.1)
    frames_5a = [
        frame({0: -2.0, 2: 2.0}),             # "the"
        frame({0: -2.0, 4: 1.8, 3: 1.3}),     # ear prefers "bat" by 0.5 over "cat"
        frame({0: -2.0, 5: 2.0}),             # "sat"
    ]
    lip_5a = {
        "word_scores": {
            "|the": -0.3,
            "the|cat": -0.4,
            "the|bat": -3.5,
            "the cat|sat": -0.3,
            "the bat|sat": -0.3,
        },
        "end_scores": {
            "the cat sat": -0.2,
            "the bat sat": -0.2,
        },
    }
    add_choose_case("english_lips_flip_winner", ["the bat sat", "the cat sat"], frames_5a, {}, lip_5a)
    add_choose_case("english_ear_only_no_lips", ["the bat sat", "the cat sat"], frames_5a, {}, None)

    # 5b: Optional slot + word bonus 2.1 keeps full sentence over shorter skipped sentence
    frames_5b = [
        frame({0: 0.4, 2: 0.0}),   # ear slightly prefers blank over "the"
        frame({0: -2.0, 3: 2.0}),  # "cat"
        frame({0: -2.0, 5: 2.0}),  # "sat"
    ]
    lip_5b = {
        "word_scores": {
            "|the": -0.5,
            "the|cat": -0.4,
            "the cat|sat": -0.4,
            "|cat": -0.8,
            "cat|sat": -0.4,
        },
        "end_scores": {"the cat sat": -0.2, "cat sat": -0.2},
    }
    add_choose_case("english_word_bonus_2_1", ["the cat sat", "cat sat"], frames_5b, {}, lip_5b)

    # 5c: Repeated words ("the the cat" vs "the cat") with duration=0 + duration=1 path recombination
    frames_5c = [
        frame({0: -1.5, 2: 2.0}, dur_logits=[-0.4, -0.3, -4.0, -5.0, -6.0]),
        frame({0: -1.5, 2: 1.9, 3: 1.4}, dur_logits=[-0.5, -0.2, -4.0, -5.0, -6.0]),
        frame({0: -1.5, 3: 2.2}),
    ]
    lip_5c = {
        "word_scores": {
            "|the": -0.3,
            "the|the": -0.4,
            "the the|cat": -0.3,
            "the|cat": -0.9,
        },
        "end_scores": {"the the cat": -0.2, "the cat": -0.5},
    }
    add_choose_case("english_repeated_words_and_dur0_merge", ["the the cat", "the cat"], frames_5c, {}, lip_5c)

    # 5d: Multi-piece word ("cats,") + numbers ("2") + filler ("um") + pred_bias
    frames_5d = [
        frame({0: -2.0, 9: 1.5, 10: 1.8}),                                    # "um" or "2"
        frame({0: -2.0, 3: 2.0}, dur_logits=[-0.2, -0.5, -4.0, -5.0, -6.0]),  # "cat" (allows d=0 to emit "s" and ",")
        frame({0: -1.0, 7: 2.2, 8: 1.5}, dur_logits=[-0.2, -0.4, -4.0, -5.0, -6.0]),
        frame({0: 1.5, 8: 0.5}),
    ]
    pred_5d = {
        3: [0.0] * 7 + [0.6] + [0.0] * (NT - 8 + ND),   # boost "s" after "cat"
        7: [0.0] * 8 + [0.8] + [0.0] * (NT - 9 + ND),   # boost "," after "s"
    }
    lip_5d = {
        "word_scores": {
            "|two": -0.3,
            "two|cats": -0.4,
            "|cats": -0.4,
        },
        "end_scores": {"two cats": -0.2, "cats": -0.5},
    }
    add_choose_case("english_multipiece_punct_number_filler", ["2 cats,", "um cats"], frames_5d, pred_5d, lip_5d)

    # 5e: Russian words including ё -> е normalization in slots and tokens
    frames_5e = [
        frame({0: -2.0, 11: 2.0}),             # "привет"
        frame({0: -2.0, 12: 1.7, 13: 1.9}),    # "мир" vs "пир"
    ]
    lip_5e = {
        "word_scores": {},
        "end_scores": {"": -0.5},
    }
    add_choose_case("russian_nbest", ["привет мир", "привет пир"], frames_5e, {}, lip_5e)

    frames_5f = [
        frame({0: -2.0, 14: 2.0}),             # "ёжик" matches key "ежик"
        frame({0: -2.0, 15: 1.5, 16: 1.2}),    # "да" vs "нет"
    ]
    add_choose_case("russian_yo_normalization", ["ежик да", "Ёжик нет"], frames_5f, {}, lip_5e)

    # 5g: Empty lists / empty frames
    add_choose_case("empty_sentences", [], frames_5a, {}, lip_5a)
    add_choose_case("empty_frames", ["the cat sat"], [], {}, lip_5a)
    add_choose_case("empty_string_only", [""], frames_5a, {}, lip_5a)

    # 5h: Exact tie in acoustic + lip scores (tests insertion-order stability)
    frames_5h = [
        frame({0: -2.0, 3: 1.5, 4: 1.5}),  # exact tie between "cat" and "bat"
    ]
    lip_5h = {
        "word_scores": {"|cat": -0.5, "|bat": -0.5},
        "end_scores": {"cat": -0.2, "bat": -0.2},
    }
    add_choose_case("exact_tie_cat_vs_bat", ["cat", "bat"], frames_5h, {}, lip_5h)
    add_choose_case("exact_tie_bat_vs_cat", ["bat", "cat"], frames_5h, {}, lip_5h)

    # 6. write cases (unmodified files/scripts/fuse.py write(), nbest=8)
    write_cases = []

    def add_write_case(
        name, frames, pred_bias, lip_cfg, lam=0.0, bonus=0.0,
        beam=12, margin=9.0, top=8, tdrop=9.0, nbest=8, endw=1.0,
    ):
        R = SyntheticRamble(pieces, 0, durs, pred_bias)
        L = None if lip_cfg is None else SyntheticLipScorer(
            lip_cfg["word_scores"], lip_cfg["end_scores"],
            lip_cfg.get("default_word", -5.0), lip_cfg.get("default_end", -1.0),
        )
        E = np.asarray(frames, dtype=np.float64) if frames else np.zeros((0, NT + ND), dtype=np.float64)
        res = fuse.write(
            R, E, L, lam, bonus,
            beam=beam, margin=margin, top=top, tdrop=tdrop, nbest=nbest, endw=endw,
        ) if len(E) else []
        write_cases.append({
            "name": name,
            "pieces": pieces,
            "blank": 0,
            "durations": durs,
            "frames": frames,
            "pred_bias": {str(k): v for k, v in pred_bias.items()},
            "lip": lip_cfg,
            "lam": lam,
            "bonus": bonus,
            "beam": beam,
            "margin": margin,
            "top": top,
            "tdrop": tdrop,
            "nbest": nbest,
            "endw": endw,
            "expected": [[t, a, l, n] for t, a, l, n in res],
            "expected_sentences": [t for t, _, _, _ in res if t],
        })

    # 6a: English 8-best from the ear alone (no lips)
    frames_6a = [
        frame({0: -1.8, 2: 2.0, 9: 0.7}),            # "the" or "um" or blank
        frame({0: -1.5, 4: 1.9, 3: 1.5, 6: 0.4}),    # "bat" / "cat" / "mat"
        frame({0: -1.6, 5: 2.1, 6: 0.9}),            # "sat" / "mat"
    ]
    add_write_case("ear_8best_english", frames_6a, {}, None)

    # 6b: Russian 8-best from the ear alone
    frames_6b = [
        frame({0: -1.5, 11: 2.0, 14: 1.3}),          # "привет" / "ёжик"
        frame({0: -1.5, 13: 1.9, 12: 1.5, 15: 0.8}), # "пир" / "мир" / "да"
    ]
    add_write_case("ear_8best_russian", frames_6b, {}, None)

    # 6c: Repeated words with duration 0 + duration 1 merging (logaddexp)
    add_write_case("ear_8best_repeated_and_dur0", frames_5c, {}, None)

    # 6d: Multi-piece words ("2 cats," / "um cats") with pred_bias and close()
    add_write_case("ear_8best_multipiece_number_filler", frames_5d, pred_5d, None)

    # 6e: Same-frame cap (same >= 8) with strong duration-0 logit
    frames_6e = [
        frame({0: -1.5, 2: 2.4, 3: 1.6}, dur_logits=[2.0, -0.4, -5.0, -6.0, -7.0]),
    ]
    add_write_case("ear_8best_same_frame_cap", frames_6e, {}, None, beam=4)

    # 6f: Empty frames & blank-only take
    add_write_case("ear_8best_empty_frames", [], {}, None)
    frames_6f = [
        frame({0: 4.0, 2: -7.0}),
        frame({0: 4.0, 3: -7.0}),
    ]
    add_write_case("ear_8best_blank_only", frames_6f, {}, None)

    # 6g: Exact score tie across 2-frame hypotheses ("cat mat" == "bat sat", dyadic floats, distinct per frame)
    frames_6g = [
        frame({0: -3.0, 3: 2.0, 4: 1.5}),            # "cat" leads "bat" by exactly 0.5
        frame({0: -3.0, 5: 1.75, 6: 1.25}),          # "sat" leads "mat" by exactly 0.5 -> cat+mat == bat+sat
    ]
    add_write_case("ear_8best_exact_tie", frames_6g, {}, None)

    # 6h: fuse.write with lips (lam=0.7, bonus=2.1, endw=1.0)
    add_write_case("write_with_lips_0_7_and_2_1", frames_5a, {}, lip_5a, lam=0.7, bonus=2.1)

    return {
        "meta": {
            "source": "files/scripts/graph.py + files/scripts/fuse.py",
            "levenshtein_backend": lev_backend,
            "lip_weight": 0.7,
            "word_bonus": 2.1,
        },
        "k_cases": k_cases,
        "spoken_cases": spoken_cases,
        "slots_cases": slots_cases,
        "say_cases": say_cases,
        "choose_cases": choose_cases,
        "write_cases": write_cases,
    }


def main():
    here = Path(__file__).resolve()
    scripts_dir = Path(sys.argv[1]) if len(sys.argv) > 1 else here.parents[4] / "files/scripts"
    out_path = Path(sys.argv[2]) if len(sys.argv) > 2 else here.parent / "lip_join_fixtures.json"
    data = build_fixtures(scripts_dir)
    out_path.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(
        f"wrote {out_path} ({data['meta']['levenshtein_backend']}): "
        f"{len(data['k_cases'])} k_, {len(data['spoken_cases'])} spoken, "
        f"{len(data['slots_cases'])} slots, {len(data['say_cases'])} say, "
        f"{len(data['choose_cases'])} choose, {len(data['write_cases'])} write"
    )


if __name__ == "__main__":
    main()
