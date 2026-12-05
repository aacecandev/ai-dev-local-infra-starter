# REQ-024 / T-065 — test image of the release pipeline: proves a Kaniko build in a job pod and a
# push to Harbor through the Gateway. The 64 MiB random layer makes the push a multipart upload
# into RustFS, like a real image; a pod pulling it proves the way back. Remove it once step 4
# brings a real image.
FROM busybox:1.37.0@sha256:a7dbc319b1438115a207e11930dc4bb3e643dcb3ec0bdd694bb36cd8fad289ec
RUN head -c 67108864 /dev/urandom > /payload
USER 65534:65534
CMD ["sh", "-c", "echo hello from the release pipeline; wc -c < /payload"]
