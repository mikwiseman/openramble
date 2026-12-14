"""Fair comparisons on tiny, synthetic recordings."""
import unittest

from judge import compare, index_rows, score, validate

CLIPS = [dict(id=str(n), language="en", reference="a b", seconds=3,
              speaker=str(n // 2), audio_sha256=str(n) * 64) for n in range(8)]


def output(text="a b"):
    return [dict(id=r["id"], text=text, audio_sha256=r["audio_sha256"]) for r in CLIPS]


class JudgeTests(unittest.TestCase):
    def test_missing_duplicate_unreadable_or_wrong_audio_fails_closed(self):
        for rows in [output()[:-1], output() + output()[:1], output() + [dict(id="extra")],
                     [dict(output()[0], missing=True)] + output()[1:],
                     [dict(output()[0], text="UNREADABLE")] + output()[1:],
                     [dict(output()[0], text=None)] + output()[1:],
                     [dict(output()[0], audio_sha256="b" * 64)] + output()[1:]]:
            with self.subTest(rows=len(rows)), self.assertRaises(ValueError):
                validate(CLIPS, index_rows(rows))
        self.assertEqual(validate(CLIPS, index_rows(output()[::-1])), ["a b"] * 8)

    def test_explicit_capture_failure_is_never_an_empty_success(self):
        for changed in (dict(status="success", exit_code=1), dict(status="ok", returncode=-9),
                        dict(exit_code=0, returncode=1), dict(exit_code=1, returncode=0),
                        dict(exit_code=0, status="failed"), dict(status="success", error="timeout"),
                        dict(exit_code="0"), dict(returncode=None), dict(returncode=False),
                        dict(language=""), dict(language=None)):
            for text in ("", "a b"):
                rows = output(text)
                rows[0].update(changed)
                with self.subTest(changed=changed, text=text), self.assertRaises(ValueError):
                    validate(CLIPS, index_rows(rows))
        for extra in ({}, dict(exit_code=0), dict(returncode=0),
                      dict(exit_code=0, returncode=0, status="success", language="en")):
            rows = [dict(r, **extra) for r in output("")]
            self.assertEqual(validate(CLIPS, index_rows(rows)), [""] * len(CLIPS))

    def test_bad_decode_metadata_invalidates_text_and_silence(self):
        for changed in (dict(failed=True), dict(status="ok", failed=True, returncode=0),
                        *(dict(decoded_seconds=s) for s in (0, -1, None, "1", True, float("nan"), float("inf")))):
            for text in ("", "a b"):
                rows = output(text)
                rows[0].update(changed)
                with self.subTest(changed=changed, text=text), self.assertRaises(ValueError):
                    validate(CLIPS, index_rows(rows))
        for seconds in (1, 0.125):
            rows = [dict(r, failed=False, decoded_seconds=seconds) for r in output("")]
            self.assertEqual(validate(CLIPS, index_rows(rows)), [""] * len(CLIPS))

    def test_paired_gap_orders_by_clip_and_draws_speakers(self):
        control = score("N1", CLIPS, ["a b"] * 8)
        trial = score("N1", CLIPS, ["a"] * 8)
        self.assertEqual(trial["groups"], 4)
        self.assertEqual(compare(trial, control)["margin"], [50, 50])
        self.assertEqual(compare(trial, control)["status"], "behind")
        self.assertEqual(compare(control, trial)["status"], "first")
        self.assertEqual(compare(trial, trial)["status"], "level")
        changed = score("N1", CLIPS, ["a", "a", "a b", "a b"] * 2)
        self.assertEqual(compare(changed, control)["status"], "level")

    def test_all_silent_is_a_tie_no_invented_words_for_annotations(self):
        quiet = score("N3", CLIPS, [""] * 8)
        self.assertEqual(compare(quiet, quiet)["status"], "level")
        self.assertAlmostEqual(score("N5", CLIPS, ["a"] * 8)["value"], 20)
        self.assertEqual(score("N4", CLIPS, ["[noise] b"] * 8)["value"], 8)
        self.assertEqual(score("N6", CLIPS, [""] * 8)["value"], 100)
        with self.assertRaises(ValueError):
            score("N3", [dict(r, seconds=0) for r in CLIPS], [""] * 8)

    def test_comparison_rejects_unpaired_clips_even_with_equal_denominators(self):
        ref = score("N1", CLIPS, ["a b"] * 8)
        for k, v in [("id", "replacement"), ("language", "ru"), ("reference", "b c"),
                     ("audio_sha256", "9" * 64), ("seconds", 3.2), ("speaker", "unknown")]:
            modified = [{**CLIPS[0], k: v}, *CLIPS[1:]]
            with self.subTest(field=k), self.assertRaises(ValueError):
                compare(ref, score("N1", modified, ["b a"] * 8))
        with self.assertRaises(ValueError):
            compare(ref, score("N6", CLIPS, ["b a"] * 8))
        with self.assertRaises(ValueError):
            compare(ref, score("N1", [CLIPS[1], CLIPS[0], *CLIPS[2:]], ["b a"] * 8))

    def test_strongest_mean_does_not_hide_an_inconclusive_gap(self):
        from judge import rank
        candidate = score("N1", CLIPS, ["a", "a", "a b", "a b"] * 2)
        rivals = {"best": score("N1", CLIPS, ["a", "a", "", ""] * 2),
                  "other": score("N1", CLIPS, ["", "", "a", "a"] * 2)}
        # For "other", all groups are better. For "best" half are tied.
        self.assertEqual(rank(candidate, rivals)["status"], "level")
        self.assertEqual(rank(candidate, {})["status"], "not measured")
        self.assertEqual(rank(candidate, {"other": rivals["other"]})["status"], "first")

    def test_selected_sounds_cannot_be_a_release_score(self):
        from judge import make_row
        candidate = dict(kind="app", platform="mac", lock="off")
        answers = index_rows(output("a"))
        row = make_row("N4d", "all", CLIPS, [""] * 8, candidate, None,
                       {"rival": (dict(candidate, name="rival"), answers)}, None)
        self.assertEqual(row["apps"]["status"], "not measured")
        self.assertTrue(row["target"]["distance"] <= 0)

    def test_incomplete_rival_cannot_be_called_first(self):
        from judge import make_row
        candidate = dict(kind="app", platform="mac", lock="off")
        apps = {"rival": (dict(candidate, name="rival"), index_rows(output("a"))),
                "other": (dict(candidate, name="other"), None)}
        row = make_row("N4", "all", CLIPS, [""] * 8, candidate, None, apps, None)
        self.assertEqual(row["apps"]["status"], "not measured")
        self.assertIn("reason", row["apps"]["comparisons"]["other"])

    def test_floor_against_release_and_other_models(self):
        from judge import floor_result
        self.assertEqual(floor_result({"status":"level", "gap":0.0}, {"status":"behind", "gap":0.9}), "pass")
        self.assertEqual(floor_result({"status":"behind", "gap":0.01}, {"status":"first", "gap":-3}), "fail")
        self.assertEqual(floor_result({"status":"level", "gap":0}, {"status":"behind", "gap":1.1}), "fail")
        self.assertEqual(floor_result(None, {"status":"first", "gap":-1}), "not measured")
        self.assertEqual(floor_result({"status":"first", "gap":-2}, None), "not measured")

    def test_reject_cross_device_app_comparison(self):
        from judge import make_row
        candidate = dict(kind="engine", platform="mac", device="A", lock="off")
        answers = index_rows(output("a"))
        row = make_row("N4", "all", CLIPS, [""] * 8, dict(candidate, kind="app"), None,
                       {"rival": (dict(candidate, kind="app", device="B", name="rival"), answers)}, None)
        self.assertEqual(row["apps"]["status"], "not measured")
        self.assertIn("reason", row["apps"]["comparisons"]["rival"])

    def test_multilingual_support_uses_same_pause_metric(self):
        for label in ("X3", "X5"):
            self.assertEqual(score(label, CLIPS, ["a"] * 8)["unit"], "words/min")
            self.assertAlmostEqual(score(label, CLIPS, ["a"] * 8)["value"], 20)

    def test_validation_rejects_mismatched_output_id(self):
        rows = index_rows(output())
        rows["0"]["id"] = "wrong"
        with self.assertRaises(ValueError):
            validate(CLIPS, rows)

    def test_partial_run_never_overwrites_complete_result(self):
        import json
        import tempfile
        from pathlib import Path
        from judge import checkpoint
        with tempfile.TemporaryDirectory() as work:
            folder = Path(work)
            row = {"measure":"N1", "language":"en", "ours":{"unit":"WER %", "clips":8, "groups":4,
                   "value":0, "margin":[0,0]}, "apps":{"status":"not measured","comparisons":{}, "best":None},
                   "teachers":{"status":"not measured","comparisons":{}, "best":None}}
            record = {"name":"demo", "date":"2026-12-13", "version":"0", "platform":"mac", "device":"A",
                      "lock":"off", "kind":"file"}
            board = {"run": record, "rows": [row, dict(row, measure="N3")]}
            checkpoint(folder, board)
            checkpoint(folder, dict(board, rows=[row]))
            self.assertEqual(json.loads((folder/"board.json").read_text()), board)
            with self.assertRaises(ValueError):
                checkpoint(folder, dict(board, run=dict(record, version="1")))
            self.assertEqual(json.loads((folder/"board.json").read_text()), board)

    def test_release_separate_from_historical_baseline(self):
        from judge import make_row
        candidate = dict(kind="app", platform="mac", device="A", lock="off")
        previous = (dict(candidate, version="055"), index_rows(output("a")))
        shipped = (dict(candidate, version="056", released=True), index_rows(output("")))
        row = make_row("N4", "all", CLIPS, [""] * 8, candidate, None, {}, previous, release=shipped)
        self.assertEqual(row["baseline"]["paired"]["status"], "first")
        self.assertEqual(row["release"]["paired"]["status"], "level")

    def test_file_import_cannot_be_a_live_win(self):
        from judge import make_row
        candidate = dict(kind="file", platform="mac", device="A", lock="off")
        previous = (dict(candidate, version="055"), index_rows(output("a")))
        row = make_row("N4", "all", CLIPS, [""] * 8, candidate, None, {}, previous)
        self.assertEqual(row["apps"]["status"], "not measured")

    def test_only_live_released_apps_can_take_first(self):
        from judge import make_row
        source = dict(name="ours", kind="app", platform="mac", device="A", lock="off",
                      released=True, protocol="recorded playback", version="0")
        other = dict(source, name="rival")
        out = index_rows(output("a"))
        def run(candidate, rival):
            return make_row("N4", "all", CLIPS, [""] * 8, candidate, None, {"r": (rival, out)}, None)
        self.assertEqual(run(source, other)["apps"]["status"], "first")
        for a,b in [(dict(source, released=False), other), (source, dict(other, released=False)),
                    (source, dict(other, protocol="file")), (source, dict(other, name="ours"))]:
            with self.subTest(candidate=a, rival=b):
                self.assertEqual(run(a, b)["apps"]["status"], "not measured")

    def test_unknown_status_or_whitespace_padded_error_is_never_silence(self):
        for changed in [dict(status="failed"), dict(status="incomplete"), dict(text=" FAILED ")]:
            data = [dict(output()[0], **changed), *output()[1:]]
            with self.subTest(fields=changed), self.assertRaises(ValueError):
                validate(CLIPS, index_rows(data))

    def test_full_sound_floor_uses_the_old_reference_even_without_rivals(self):
        from judge import make_row
        source = dict(kind="engine", platform="linux", device="pc", lock="off")
        previous = (dict(source, version="055"), index_rows(output("")))
        row = make_row("N4", "all", CLIPS, ["x"]*8, source, None, {}, previous)
        self.assertEqual(row["target"]["distance"], 8)
        row = make_row("N4", "all", CLIPS, [""]*8, source, None, {}, previous)
        self.assertEqual(row["target"]["distance"], 0)

    def test_streamed_teachers_cannot_mix_runs_or_get_subset_scores(self):
        import json
        import tempfile
        from pathlib import Path
        import infer
        from infer import REVISIONS
        from decode import sha
        from judge import replay_rows, replay_score
        repo = "openai/whisper-large-v3"
        rows = [dict(r, language="en", measure="N1", repo=repo, revision=REVISIONS[repo],
                     model_files="a"*64, runner=sha(infer.__file__), batch=16, device="cuda", dtype="torch.bfloat16",
                     language_hint=True, torch_version="2", transformers_version="5.27.1") for r in output()]
        with tempfile.TemporaryDirectory() as d:
            path = Path(d)/"r.jsonl"
            def write(values):
                path.write_text("".join(json.dumps(r)+"\n" for r in values))
                return replay_rows(path)
            captures = write(rows)
            self.assertEqual(replay_score(captures, "N1", "en", CLIPS)["value"], 0)
            for bad in [rows[:-1], [dict(rows[0],audio_sha256="b"*64),*rows[1:]]]:
                self.assertIn("reason", replay_score(write(bad), "N1", "en", CLIPS))
            for bad in [rows + rows[:1], [dict(rows[0],batch=8),*rows[1:]],
                        [dict(rows[0],revision="unstable"),*rows[1:]]]:
                with self.assertRaises(ValueError):
                    write(bad)
            for wrong in [dict(runner="b"*64), dict(language_hint=False), dict(batch=0),
                          dict(device="cpu"), dict(transformers_version="unknown"),
                          dict(model_files="unknown")]:
                with self.subTest(wrong=wrong), self.assertRaises(ValueError):
                    write([dict(r, **wrong) for r in rows])

    def test_device_coverage_never_counts_file_or_engine_as_live(self):
        from judge import coverage
        row = dict(measure="N1", language="ru", apps={"status":"first"})
        source = dict(kind="app", platform="macOS", released=True)
        for kind in ("file", "engine", "model"):
            self.assertTrue(all(not v for v in coverage(dict(source, kind=kind), [row]).values()))
        self.assertEqual(coverage(source, [row])["macOS"], ["N1/ru"])
        self.assertEqual(coverage(source, [row])["iPhone"], [])
        self.assertEqual(coverage(source, [dict(row, apps={"status":"not measured"})])["macOS"], [])
        self.assertEqual(len(coverage(source, [])), 5)

    def test_file_pair_keeps_its_own_result_without_claiming_live(self):
        from judge import make_row
        source = dict(name="ours", kind="file", platform="mac", device="A", lock="off",
                      released=True, protocol="local wav import", version="0")
        other = dict(source, name="rival")
        out = index_rows(output("a"))
        row = make_row("N4", "all", CLIPS, [""] * 8, source, None, {"r": (other,out)}, None)
        self.assertEqual(row["apps"]["status"], "not measured")
        self.assertEqual(row["files"]["status"], "first")
        row = make_row("N4", "all", CLIPS, [""] * 8, source, None,
                       {"r": (dict(other, kind="app"),out)}, None)
        self.assertEqual(row["files"]["status"], "not measured")

    def test_floor_rejects_mismatched_runtime_or_unknown_base(self):
        from judge import make_row
        source = dict(name="ours", kind="engine", platform="mac", device="A", lock="off",
                      version="0")
        other = dict(source, name="other", device="B")
        out = index_rows(output("a"))
        with self.assertRaises(ValueError):
            make_row("other", "en", CLIPS, [""] * 8, source, None, {}, None, base=(other,out))

    def test_exposed_speakers_cannot_confirm_voice_lock(self):
        from unittest.mock import patch
        from judge import make_row
        source = dict(name="ours", kind="app", platform="mac", device="A", lock="on",
                      released=True, protocol="playback", profile_protocol="owner", version="0")
        out = index_rows(output("a"))
        def run(meta):
            with patch("judge.history", return_value={}):
                return make_row("N2", "en", CLIPS, ["a b"] * 8, meta, None,
                                {"r": (dict(meta, name="rival"), out)}, None)
        row = run(source)
        self.assertEqual(row["apps"]["status"], "not measured")
        self.assertIn("pilot", " ".join(row["apps"]["reasons"]))
        self.assertEqual(run(dict(source, lock="off", profile_protocol=None))["apps"]["status"], "first")

    def test_unverified_release_cannot_supply_a_live_floor(self):
        from unittest.mock import patch
        from judge import make_row
        source = dict(name="ours", kind="app", platform="mac", device="A", lock="off",
                      released=True, protocol="playback", version="1")
        out = index_rows(output("a"))
        with patch("judge.history", return_value={}), self.assertRaises(ValueError):
            make_row("quiet", "en", CLIPS, ["a b"] * 8, source, None,
                     {"r": (dict(source, name="rival"), out)}, None,
                     release=(dict(source, released=False, version="0"), out))
