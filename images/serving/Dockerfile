# REQ-025 / T-067 — inference API for the Titanic champion (app.py). Built by the release
# pipeline (.gitea/workflows/release.yaml) into harbor.ai.local.test/mlops/serving:<version>.
FROM python:3.15-slim@sha256:b70a7fb3e60ceaf202ec9643be7d05cfddd334840ec58c54cda64242d743e41d
ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1 \
    MLFLOW_DISABLE_AGENT_HINT=1
WORKDIR /app
# Every package pinned with its hash (uv export from uv.lock).
COPY requirements.txt .
RUN pip install --require-hashes --no-deps -r requirements.txt
COPY app.py .
# MLflow downloads the model into a temporary directory: HOME and TMPDIR stay writable with a
# read-only root filesystem when /tmp is an emptyDir.
ENV HOME=/tmp TMPDIR=/tmp
USER 65532:65532
EXPOSE 8000
CMD ["uvicorn", "app:create_app", "--factory", "--host", "0.0.0.0", "--port", "8000"]
