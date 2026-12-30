# Lab 3 load-test image (P6-4): k6 in our own registry, so Kyverno's "allowed registry" and
# "image by digest" rules apply to the load test too (no policy exception for load-test).
# Build from the repository root:
#   docker build -f labs/03-kubernetes/image/k6.Dockerfile -t lab3-k6:local .
# k6 v2.4.0, linux-amd64 only (the runners and the laptop are amd64). BuildKit refuses the
# download unless its SHA-256 equals the value from k6's release checksums file (checked
# 2026-12-23; k6 publishes no signature). Both base images pinned by digest.
ARG UNPACK=busybox:1.37.0@sha256:5b0da975d434fb4475a57a353c505122dffbe8b066b7414a3a4391e20bc41028
ARG BASE=gcr.io/distroless/static-debian13@sha256:4c2cd1dee442c9a99924a378c7c126fac8fef14771579ef567c3f2bdd7a5122a

# checkov:skip=CKV_DOCKER_7: FROM uses ${UNPACK}/${BASE}; Checkov cannot resolve the ARGs, whose defaults are pinned by digest
# checkov:skip=CKV_DOCKER_4: ADD is deliberate: the only instruction that downloads a URL AND enforces its SHA-256 (--checksum); COPY cannot fetch
# checkov:skip=CKV_DOCKER_2: a load-test Job has no health to check; HEALTHCHECK is ignored by Kubernetes anyway
FROM ${UNPACK} AS unpack
ADD --checksum=sha256:5a5ecf23529ccf93135bc7e5b0c1cd5126ecf5f2672e22eed1556a0ab74abb87 \
    https://github.com/grafana/k6/releases/download/v2.4.0/k6-v2.4.0-linux-amd64.tar.gz /k6.tgz
RUN tar -xzf /k6.tgz -C /tmp && cp /tmp/k6-v2.4.0-linux-amd64/k6 /k6

FROM ${BASE}
LABEL org.opencontainers.image.source="https://github.com/Olaolu-Ohiomoba/olaolu-aws-project" \
      org.opencontainers.image.description="olaolu-aws-project Lab 3 load test: k6 v2.4.0 (lab)" \
      org.opencontainers.image.licenses="NOASSERTION"
COPY --from=unpack --chown=0:0 --chmod=0555 /k6 /usr/local/bin/k6
USER 65534:65534
ENTRYPOINT ["/usr/local/bin/k6"]
