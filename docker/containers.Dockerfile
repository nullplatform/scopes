# syntax=docker/dockerfile:1
#
# containers (k8s) scope image — the full Kubernetes scope on the lean gRPC
# worker bridge. The bridge dials over gRPC and runs the repo's bash entrypoint
# on each action; this image adds the cloud tooling the k8s steps call and bakes
# the whole repo in, so the package-exec channel needs no cmdline.
#
# NP_SERVICE_PATH=k8s + NP_SCOPE_ENTRYPOINT=<repo>/entrypoint mirrors the classic
# `.../scopes/entrypoint --service-path=k8s` the git-clone model used.
FROM public.ecr.aws/nullplatform/scopes/worker-bridge:2.0.9

# apk tooling the k8s steps call. bash, jq, np, base64, curl, ca-certs ship in
# the base. aws-cli 2.x, gomplate and yq are packaged on alpine.
RUN apk add --no-cache aws-cli gomplate yq "sqlite-libs>=3.54.1-r0"

# Pinned binaries not reliably packaged on alpine: kubectl.
# NOTE: review/pin these versions to what the scopes actually target.
ARG TARGETARCH
ARG KUBECTL_VERSION=1.37.4
RUN set -eux; \
    curl -fsSL -o /usr/local/bin/kubectl "https://dl.k8s.io/release/v${KUBECTL_VERSION}/bin/linux/${TARGETARCH}/kubectl"; \
    chmod +x /usr/local/bin/kubectl; \
    kubectl version --client

# Bake the whole repo in; the overlays (containers-azure, -datadog, -aro) are
# FROM this image and only flip NP_OVERRIDES_PATH — no re-copy needed.
# Bake the scope in. --chown so the files belong to the uid this image runs
# as: `np` chmods the action script in place at runtime, and a root-owned tree
# would be read-only for the non-root user.
COPY --chown=10001:10001 . /app/pkg
ENV NP_PACKAGE_NAME=containers \
    NP_SERVICE_PATH=/app/pkg/k8s \
    NP_SCOPE_ENTRYPOINT=/app/pkg/entrypoint

# Hand HOME to the runtime user. The RUN steps above ran as root with HOME
# already set to /home/app by the base, so tools invoked at build time left
# root-owned config and cache dirs there (tofu: ~/.terraform.d, helm: ~/.cache
# and ~/.config) that the non-root user could not write to at runtime.
RUN chown -R 10001:10001 /home/app

# Drop root for the runtime. Everything above installs as root, as usual; the
# base (worker-bridge 2.0.0+) ships the app user, np on PATH and a writable
# HOME, and leaves the switch to each image. Numeric on purpose: k8s
# admission with runAsNonRoot resolves USER to a numeric id to prove it
# isn't root, and a name doesn't satisfy that check.
USER 10001:10001
