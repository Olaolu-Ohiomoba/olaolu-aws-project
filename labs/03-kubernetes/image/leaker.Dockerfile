# Lab 3 leaking-job image (P3-3: separate from the app image, so test code never
# ships with the app). Same base and the same hardening as app.Dockerfile.
# Build from the repository root:
#   docker build -f labs/03-kubernetes/image/leaker.Dockerfile -t lab3-leaker:local .
ARG BASE=gcr.io/distroless/python3-debian13@sha256:d8a7b1a5a8bacc87574b8e37fafaa834f87acfca20ee2cbeddda6f4c8fa4764d
# checkov:skip=CKV_DOCKER_7: FROM uses ${BASE}; Checkov cannot resolve the ARG, whose default is pinned by digest (stronger than a tag)
# checkov:skip=CKV_DOCKER_2: a run-to-failure Job has no health to check; HEALTHCHECK is ignored by Kubernetes anyway
FROM ${BASE}

LABEL org.opencontainers.image.source="https://github.com/Olaolu-Ohiomoba/olaolu-aws-project" \
      org.opencontainers.image.description="olaolu-aws-project Lab 3 memory-leak drill job (lab)" \
      org.opencontainers.image.licenses="NOASSERTION"

# 0555, not 0444: --chmod also applies to the /app folder COPY creates, and a folder
# without the x bit cannot be entered (found in part 3D: Permission denied).
COPY --chown=0:0 --chmod=0555 labs/03-kubernetes/image/leaker/leaker.py /app/leaker.py
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1
USER 65534:65534
ENTRYPOINT ["python3", "-I", "/app/leaker.py"]
