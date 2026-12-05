# Experiment: which synthesizer makes realistic Titanic passengers? (2026-12-05)

REQ-028 trains on real plus synthetic passengers and evaluates on real ones only. Before that, the
synthetic rows should look like the real ones and carry the same relation to survival. This
report compares four generators and explains the choice of **TVAE**.

| | |
| --- | --- |
| Data | Pinned Titanic CSV (891 rows), cleaned with `titanic_eda.clean()`; the fixed stratified split of the training flow: 712 training rows, 179 test rows |
| Script | `kubernetes/apps/prefect/flows/synth_compare.py` (`uv run python synth_compare.py --seeds 5`) |
| Seeds | 5 per generator (0-4) |
| Result | TVAE: most realistic (quality 0.836) and most useful (ROC AUC 0.819 trained on synthetic only), the steadiest across seeds |

## Candidates

| Generator | What it learns from |
| --- | --- |
| `legacy_raw_copula` | The generator before REQ-028: GaussianCopula on every raw CSV column (identifiers, names, tickets, cabins included), types detected automatically |
| `gaussian_copula` | GaussianCopula on the cleaned rows, only the 7 features and `survived`, explicit types (categories, counts with no decimals, non-negative ranges), truncated normal for age and gamma for fare |
| `ctgan` | CTGAN (conditional GAN, 300 epochs), same cleaned rows and types |
| `tvae` | TVAE (variational autoencoder, 300 epochs), same cleaned rows and types |

## Metrics

Each generator is fitted on the 712 training rows and samples 712 rows.

- **Quality**: SDV's quality score (column shapes and pairwise trends against the real training
  rows), 0 to 1.
- **TSTR**: train the production pipeline on the synthetic rows only, ROC AUC on the 179 real test
  rows. It answers whether the rows carry the relation to survival, which is what matters when they
  are mixed into training.
- **Real + synthetic**: train on the 712 real plus the 712 synthetic rows (what `titanic-train`
  does with `titanic.joined`), ROC AUC on the same real test rows.

Reference: trained on the 712 real rows only, ROC AUC **0.849**.

## Results (5 seeds, mean ± standard deviation)

| Generator | Quality | TSTR ROC AUC | Real + synthetic ROC AUC | Seconds |
| --- | --- | --- | --- | --- |
| `legacy_raw_copula` | 0.688 ± 0.004 | 0.778 ± 0.027 | 0.850 ± 0.007 | 1.6 |
| `gaussian_copula` | 0.758 ± 0.010 | 0.781 ± 0.037 | 0.842 ± 0.005 | 1.0 |
| `ctgan` | 0.803 ± 0.023 | 0.537 ± 0.161 | 0.845 ± 0.008 | 15.8 |
| **`tvae`** | **0.836 ± 0.015** | **0.819 ± 0.005** | 0.844 ± 0.006 | 6.6 |

## Reading

- **Fitting on the cleaned features is the main win**: dropping identifiers and free text and
  declaring the types raises quality from 0.69 to 0.76 with the same GaussianCopula.
- **Quality alone misleads**: CTGAN scores 0.80, yet a model trained on its rows reaches 0.54 on
  average and as low as 0.36 (worse than a coin): it reproduces each column's shape without the
  relation to survival.
- **TVAE is best on both**: the most realistic rows and the most useful ones, with the smallest
  spread across seeds (0.005 on TSTR). It takes about 7 seconds for 712 rows on the worker's CPU.
- **Mixing synthetic rows does not improve the model on real passengers**, with any generator:
  0.842 to 0.850 against 0.849 on real rows only, inside the seed noise. The synthetic rows carry
  no information the real ones lack.

## Consequences

- `synthetic.DEFAULT` is `tvae`; the generator fits on the cleaned features (`synthetic.py`).
- The promotion rule of REQ-028 (promote only when the ROC AUC on the real test rows improves) is
  what keeps the champion honest: most synthetic batches will not be promoted, which is the right
  outcome. A lucky batch can beat the champion by a few thousandths (the best seed reached 0.852)
  and be promoted by noise; a minimum margin would prevent it (not requested, noted here).
