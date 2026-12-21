# syntax=docker/dockerfile:1
#
# containers (k8s) scope image — the full Kubernetes scope on the lean gRPC
# worker bridge. The bridge dials over gRPC and runs the repo's bash entrypoint
# on each action; this image adds the cloud tooling the k8s steps call and bakes
# the whole repo in, so the package-exec channel needs no cmdline.
#
# NP_SERVICE_PATH=k8s + NP_SCOPE_ENTRYPOINT=<repo>/entrypoint mirrors the classic
# `.../scopes/entrypoint --service-path=k8s` the git-clone model used.

# kubectl built from the release source with golang.org/x/net raised to a patched
# version: the upstream binary bundles an x/net with known vulnerabilities. Drop
# this stage and go back to the dl.k8s.io download once a release ships it.
FROM --platform=$BUILDPLATFORM golang:1.26.12-alpine AS kubectl
ARG KUBECTL_VERSION=1.37.4
ARG KUBECTL_COMMIT=f1f5c455cad34a306c94bf844cc68f5feb1ee861
ARG XNET_VERSION=v0.64.0
ARG TARGETARCH
RUN apk add --no-cache git
RUN set -eux; \
    git -c advice.detachedHead=false clone --depth 1 --branch "v${KUBECTL_VERSION}" https://github.com/kubernetes/kubernetes.git /src; \
    cd /src; \
    test "$(git rev-parse HEAD)" = "${KUBECTL_COMMIT}"; \
    export GOWORK=off GOFLAGS=-mod=mod CGO_ENABLED=0 GOOS=linux GOARCH="${TARGETARCH}"; \
    go get "golang.org/x/net@${XNET_VERSION}"; \
    ld="-s -w"; date="$(git log -1 --format=%cd --date=format-local:%Y-%m-%dT%H:%M:%SZ)"; \
    for p in k8s.io/component-base/version k8s.io/client-go/pkg/version; do \
      ld="$ld -X $p.gitVersion=v${KUBECTL_VERSION} -X $p.gitCommit=${KUBECTL_COMMIT} -X $p.gitTreeState=clean -X $p.buildDate=${date}"; \
      ld="$ld -X $p.gitMajor=${KUBECTL_VERSION%%.*} -X $p.gitMinor=$(echo "${KUBECTL_VERSION}" | cut -d. -f2)"; \
    done; \
    go build -trimpath -ldflags "$ld" -o /out/kubectl ./cmd/kubectl

FROM public.ecr.aws/nullplatform/scopes/worker-bridge:2.0.10

# apk tooling the k8s steps call. bash, jq, np, base64, curl, ca-certs ship in
# the base. aws-cli 2.x, gomplate and yq are packaged on alpine.
RUN apk add --no-cache aws-cli gomplate yq "sqlite-libs>=3.54.1-r1"

COPY --from=kubectl /out/kubectl /usr/local/bin/kubectl
RUN kubectl version --client

# Bake the whole repo in; the overlays (containers-azure, -datadog, -aro) are
# FROM this image and only flip NP_OVERRIDES_PATH — no re-copy needed.
COPY . /app/pkg
ENV NP_PACKAGE_NAME=containers \
    NP_SERVICE_PATH=/app/pkg/k8s \
    NP_SCOPE_ENTRYPOINT=/app/pkg/entrypoint
