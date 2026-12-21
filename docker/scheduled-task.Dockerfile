# syntax=docker/dockerfile:1
#
# scheduled-task scope image — the scheduled_task scope. Leaner than containers,
# but keeps its apk tooling: customer overrides on top of it call yq.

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

# aws-cli: the k8s scope scripts this overlay runs on top of call `aws` (sts
# assume-role first of all, then IAM and ECR); without it every action fails at
# the assume_role step on AWS installs.
RUN apk add --no-cache aws-cli gomplate yq "sqlite-libs>=3.54.1-r1"

COPY --from=kubectl /out/kubectl /usr/local/bin/kubectl
RUN kubectl version --client

COPY . /app/pkg
# The scheduled task is the k8s scope run with the scheduled_task overlay (see
# scheduled_task/specs/notification-channel.json.tpl: --service-path=k8s
# --overrides-path=scheduled_task), so the base stays k8s and the overlay goes
# in NP_OVERRIDES_PATH, like containers-datadog does.
ENV NP_PACKAGE_NAME=scheduled-task \
    NP_SERVICE_PATH=/app/pkg/k8s \
    NP_OVERRIDES_PATH=/app/pkg/scheduled_task \
    NP_SCOPE_ENTRYPOINT=/app/pkg/entrypoint
