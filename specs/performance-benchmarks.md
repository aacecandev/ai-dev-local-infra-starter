# Performance Benchmarks

Measured values from the live runs of 2026-12-05. The evidence is in `docs/experiments/` and `specs/features/`.

## Model quality

Titanic survival model: 7 features, 891 original rows, fixed stratified 80/20 split (712 training rows, 179 real test rows).

| Metric | Target | Measured | Measurement | Requirement |
|--------|--------|----------|-------------|-------------|
| ROC AUC of the `@champion` (v1) | Promote only when strictly higher than the current champion | 0.8492 | MLflow run on the 179 real test rows | REQ-021, REQ-028 |
| Accuracy of v1 | none | 0.8101 | same | REQ-021 |
| F1 of v1 | none | 0.7069 | same | REQ-021 |
| ROC AUC trained on 891 original + 712 TVAE rows | Must beat the champion to be promoted | 0.8466 (not promoted) | MLflow run, same real test rows | REQ-028 |

Evidence: `docs/experiments/2026-12-05-titanic-champion.md`, `specs/features/req28-joined-training.md` (L6).

## Synthetic data

Mean ± standard deviation over 5 seeds, 712 rows sampled per generator.

| Generator | SDV quality | TSTR ROC AUC | Real + synthetic ROC AUC | Fit and sample time |
|-----------|-------------|--------------|--------------------------|---------------------|
| `legacy_raw_copula` | 0.688 ± 0.004 | 0.778 ± 0.027 | 0.850 ± 0.007 | 1.6 s |
| `gaussian_copula` | 0.758 ± 0.010 | 0.781 ± 0.037 | 0.842 ± 0.005 | 1.0 s |
| `ctgan` | 0.803 ± 0.023 | 0.537 ± 0.161 | 0.845 ± 0.008 | 15.8 s |
| **`tvae`** (chosen) | **0.836 ± 0.015** | **0.819 ± 0.005** | 0.844 ± 0.006 | 6.6 s |

Reference: trained on the 712 real rows only, ROC AUC 0.849. Mixing in synthetic rows does not improve the score on real passengers.
Evidence: `docs/experiments/2026-12-05-synthesizers.md`.

## Inference API

| Metric | Target | Measured | Measurement | Requirement |
|--------|--------|----------|-------------|-------------|
| `/predict` latency p95 | none set | 36 ms (at 0.345 requests/s) | `serving_request_duration_seconds` in Prometheus, `serving:0.1.1` | REQ-026 |
| Time to serve a new `@champion` | ≤ 60 s reload cycle + model load | 15 s and 43.9 s | Alias moved in MLflow until `GET /model` returns the new version | REQ-025 |
| Restarts during a champion switch | 0 | 0, `/healthz` 200 throughout | pod status | REQ-025 |

Evidence: `docs/experiments/2026-12-05-serving-champion-switch.md`, `docs/experiments/2026-12-05-monitoring-drift.md`.

## Pipelines and alerts

| Metric | Target | Measured | Measurement | Requirement |
|--------|--------|----------|-------------|-------------|
| `titanic-train` duration | none set | 19 to 20 s | Prefect flow runs | REQ-021 |
| Drift detection on 200 drifted passengers | Dataset drift reported | `dataset_drift` true, 7/7 features; alert `TitanicDatasetDrift` firing | `titanic-drift` run | REQ-027 |
| False positives on 200 passengers sampled from `titanic.original` | No drift | `dataset_drift` false, 0/7 features, every p-value > 0.05 | same | REQ-027 |
| `ServingDown` after scaling the API to 0 | Fires after `for: 5m` | pending at 1 min 21 s, firing at 6 min 25 s | Prometheus alert state | REQ-026 |

Evidence: `docs/experiments/2026-12-05-titanic-champion.md`, `docs/experiments/2026-12-05-monitoring-drift.md`.
