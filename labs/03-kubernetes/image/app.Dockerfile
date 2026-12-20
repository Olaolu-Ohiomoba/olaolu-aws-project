# Lab 3 app image: the Lab 2 web app (one copy of app.py, standard library only).
# Build from the REPOSITORY ROOT (app.py lives in Lab 2):
#   docker build -f labs/03-kubernetes/image/app.Dockerfile -t lab3-app:local .
# app.Dockerfile.dockerignore limits the build context to app.py.
#
# BASE is pinned by digest (ADR-005). Chosen by measurement in part 3D (p3-02):
# distroless had 0 fixable HIGH/CRITICAL findings, python:3.15-slim had 1, and is half
# the size. No shell or package manager: debug with kubectl debug. Python 3.13 (Debian's).
# It stays a build argument so a future candidate can be measured the same way; CI
# uses the default.
ARG BASE=python:3.15-slim@sha256:614f36057c9e5cc2d5e0f537d9e6986170e27bc010d05aefe969ab3e11da9f5f
# checkov:skip=CKV_DOCKER_7: FROM uses ${BASE}; Checkov cannot resolve the ARG, whose default is pinned by digest (stronger than a tag)
# checkov:skip=CKV_DOCKER_2: Kubernetes ignores Docker HEALTHCHECK; liveness/readiness probes on /health are in the pod spec, and build-and-check.sh tests /health
FROM ${BASE}

ARG APP_VERSION=dev
LABEL org.opencontainers.image.source="https://github.com/Olaolu-Ohiomoba/olaolu-aws-project" \
      org.opencontainers.image.description="olaolu-aws-project Lab 3 web app (lab)" \
      org.opencontainers.image.licenses="NOASSERTION"

# Owned by root, read + enter only: the app user can run it but not change it.
# 0555, not 0444: --chmod also applies to the /app folder COPY creates, and a folder
# without the x bit cannot be entered (found in part 3D: Permission denied).
COPY --chown=0:0 --chmod=0555 labs/02-web-tier/ansible/roles/webapp/files/app.py /app/app.py

ENV APP_PORT=8080 \
    APP_VERSION=${APP_VERSION} \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

# Numeric UID/GID (nobody): Kubernetes runAsNonRoot can only verify a number.
USER 65534:65534
EXPOSE 8080
# -I: isolated mode (ignores PYTHON* paths and the current directory).
ENTRYPOINT ["python3", "-I", "/app/app.py"]
