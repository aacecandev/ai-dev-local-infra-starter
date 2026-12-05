# Training on original + synthetic data, evaluated on real passengers (REQ-028)

Branch `feature/REQ-028-joined-training`; delivery `ask-on-risk`; runner `./scripts/run.sh test` (spec tests; Python tests with `uv run`).

## Specs

- **S1** (translated) "let's make titanic-load-db create another table titanic.joined with originals + synthetics, and have the trainings use joined, and a mise task that triggers the generation of synthetics".
- **S2** User decision (2026-12-05, option 1): the evaluation uses only real passengers: a fixed 20 % of `titanic.original` is the test set; training uses `joined` minus those rows; promotion always compares the ROC AUC on that same real test set and promotes only when it improves, whether the data fingerprint changed or not (replaces REQ-021 criterion 4 rule 2).
- **S3** (translated) "the notebook also with joined".
- **S4** (translated) "can SDV be tuned to produce more realistic data?" → "yes, include it in this feature": fit on the cleaned data, only the model's 7 features plus `survived`, with explicit types; compare a tuned GaussianCopula, CTGAN and TVAE by SDV quality score and TSTR (train on synthetic, ROC AUC on the real test set); keep the best by ROC AUC; a report of the comparison.

## Tasks

| ID | Specs | Task | Route | Status | Commit |
| --- | --- | --- | --- | --- | --- |
| T-075 | S4 | Synthesizer comparison (script + report in `docs/experiments/`); the generator fits on cleaned features with explicit metadata and the chosen synthesizer; tests | inline | done (live in T-079) | see L2 |
| T-076 | S1 | `titanic-load-db` rebuilds `titanic.joined` (original + synthetic, column `source`) on every load and starts `titanic-train` when it changed; tests | inline | done (live in T-079) | see L3 |
| T-077 | S2, S3 | Fixed real test split; `titanic-train` and the notebook train on `joined` minus the test rows; promotion by ROC AUC on the real test set only; tests; docs | inline | done (live in T-079) | see L4 |
| T-078 | S1 | `mise run titanic:synthetic [rows] [seed]`; docs | inline | pending | |
| T-079 | S1-S4 | Live check on a new cluster | inline | pending | |

## Log

- **L1** (2026-12-05, translated) Next after step 5: "1" (close the loop). Analysis: retraining on the fixed `titanic.original` reproduces the same model, and production inputs have no labels. The user chose: "let's make titanic-load-db create another table titanic.joined with originals + synthetics, and have the trainings use joined, and a mise task that triggers the generation of synthetics"; evaluation option "1, and the notebook also with joined"; "can SDV be tuned to produce more realistic data?" → "yes, include it in this feature".
- **L2** T-075: comparison over 5 seeds (report `docs/experiments/2026-12-05-synthesizers.md`): TVAE quality 0.836 ± 0.015, TSTR ROC AUC 0.819 ± 0.005; CTGAN looks realistic (0.80) but TSTR 0.54 (as low as 0.36); the old raw-column GaussianCopula 0.688 / 0.778. Mixing synthetic rows never beats real-only (0.849) beyond seed noise. Found while writing: SDV 2.2 numerical metadata keys are `range_min`/`range_max`/`decimal_places` (not `computer_representation`); ages have two decimals. Generator tests RED, then GREEN (17 with the REQ-011 tests, rewritten for the cleaned input and the full CSV layout the loader reads).
- **L3** T-076: 7 tests RED, then GREEN (25 load and flow tests). `datasets_db.rebuild_joined` truncates and refills `titanic.joined` in one transaction (readers never see a half-built table); `titanic-load-db` rebuilds it, and starts `titanic-train`, when original or synthetic rows were loaded or when `joined` does not exist yet (first run on a cluster that already had data). `load_bucket` and its result unchanged; `reader` and `jupyter` read `joined` through the existing default privileges of schema `titanic`. The suite then failed on `test_req_021_load_starts_training_only_when_the_original_changed`, which pinned REQ-021's old rule (synthetic loads do not retrain); REQ-028 replaces that rule on purpose, so the test gave way to a pointer to the new parametrized test. A pre-existing E402 in `test_load_db.py` (import after `importorskip`) marked as intended.
- **L4** T-077: shared modules (4 tests RED, then GREEN, 22 in total): `titanic_eda.clean_joined` cleans each source apart (synthetic batches reuse ids 1..n), `titanic_model.split_joined` tests on the same stratified 20 % of the real rows that `split` gives (it does not move when synthetic rows are added) and trains on the rest plus every synthetic row. `titanic-train` (6 tests RED, then GREEN, 14 in total): reads `titanic.joined`, records `test_sha256` and `synthetic_rows`; promotes when there is no champion, when the real test set changed (original data changed, scores not comparable), or when the ROC AUC on the same real test set is higher; a test proves noisy synthetic rows (random labels) are registered but not promoted. Notebook: trains on `joined`, tests on the real 20 %, compares joined / real only / synthetic only on the same test set, logs `notebook-joined`. REQ-021 criterion 4 superseded (dated); its spec check accepts `clean_joined`. Notebook not executed here (needs the cluster): T-079.
