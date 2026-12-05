# MVP Summary

Source of truth for each requirement: `specs/requirements.md`.

## MVP
- REQ-001: Automated bootstrap (mise + QEMU + Talos v1.14.7 + Kubernetes v1.37.3 + OpenTofu + Flux)
- REQ-002: Base infrastructure, first after Talos: Cilium (CNI) + OpenEBS hostpath (default StorageClass)
- REQ-003: RustFS, OpenBao, CloudNativePG operator, Gitea, Jupyter
- REQ-004..006: Jupyter integrated with RustFS (data bucket), OpenBao (secrets) and Gitea (push)
- REQ-007: GPU passthrough mise task with documentation
- REQ-008: TLS on all endpoints (cert-manager + local CA)
- REQ-009: OpenBao as secrets store and certificate authority
- REQ-010: OpenBao as the source of truth for platform credentials

## Advanced

### Data and notebooks
- REQ-011: Prefect with the Titanic dataset in `datasets` and manual SDV synthetic data
- REQ-012: Datasets database (`datasets-db`)
- REQ-013: Titanic notebook

### Platform UX
- REQ-015: Flux Web UI
- REQ-016: JupyterLab dark theme
- REQ-017: Gitea repository for the Titanic project
- REQ-018: Homepage with a button per exposed service
- REQ-019: Browse the OpenBao secrets with fzf
- REQ-020: Dependency updates with Renovate

### Build platform
- REQ-022: Harbor registry on RustFS
- REQ-023: Gitea Actions with a runner in Kubernetes mode
- REQ-024: Release pipeline with semantic versioning

### MLOps path
- REQ-014: MLflow tracking server and model registry
- REQ-021: Training flow with promotion in MLflow
- REQ-025: Inference API for the Titanic champion
- REQ-026: Monitoring platform and inference API metrics
- REQ-027: Prediction log and data drift
- REQ-028: Training on original and synthetic data, evaluated on real passengers

## Backlog (no requirement yet)
- vLLM
- Open WebUI
- Qdrant
- PySpark
