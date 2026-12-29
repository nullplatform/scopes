#!/usr/bin/env bats
# =============================================================================
# Unit tests for log/log
# Tests the epoch-to-ISO conversion and the flags handed to kube-logger, which is stubbed
# =============================================================================

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"
  LOG_SCRIPT="$PROJECT_ROOT/k8s/log/log"

  # Stand in for the kube-logger binary at the path the script derives
  STUB_ROOT="$(mktemp -d)"
  local platform arch
  platform="$(uname | tr '[:upper:]' '[:lower:]')"
  arch="$(uname -m)"
  [ "$arch" = "aarch64" ] && arch="arm64"
  mkdir -p "$STUB_ROOT/log/kube-logger-go/bin/$platform"
  # Echoes its arguments, and writes one per line to argv so tests can tell them apart
  printf '#!/usr/bin/env bash\necho "$@"\nprintf "[%%s]\\n" "$@" > "%s/argv"\n' "$STUB_ROOT" > "$STUB_ROOT/log/kube-logger-go/bin/$platform/exec-$arch"
  chmod +x "$STUB_ROOT/log/kube-logger-go/bin/$platform/exec-$arch"

  # The script reads the namespace helpers from SERVICE_PATH
  ln -s "$PROJECT_ROOT/k8s/utils" "$STUB_ROOT/utils"
  ln -s "$PROJECT_ROOT/k8s/naming" "$STUB_ROOT/naming"
  ln -s "$PROJECT_ROOT/k8s/logging" "$STUB_ROOT/logging"

  unset NAMESPACE_OVERRIDE FILTER_PATTERN NEXT_PAGE_TOKEN DEPLOYMENT_ID INSTANCE_ID LIMIT
  unset NP_RBAC_CLUSTER_ROLE NP_RBAC_SUBJECT

  # No cluster: the pod lookup finds nothing and the namespace falls back
  kubectl() { return 1; }
  export -f kubectl

  export SERVICE_PATH="$STUB_ROOT"
  export APPLICATION_ID="26611171"
  export SCOPE_ID="2075362883"

  # epoch_ms_to_iso is defined inside the script; extract it for isolated testing
  eval "$(sed -n '/^epoch_ms_to_iso()/,/^}/p' "$LOG_SCRIPT")"
}

teardown() {
  unset -f epoch_ms_to_iso 2>/dev/null || true
  unset SERVICE_PATH APPLICATION_ID SCOPE_ID START_TIME END_TIME 2>/dev/null || true
  unset NAMESPACE_OVERRIDE FILTER_PATTERN NEXT_PAGE_TOKEN DEPLOYMENT_ID INSTANCE_ID LIMIT 2>/dev/null || true
  unset -f kubectl 2>/dev/null || true
  [ -n "$STUB_ROOT" ] && rm -rf "$STUB_ROOT"
}

# =============================================================================
# epoch_ms_to_iso
# =============================================================================
@test "epoch_ms_to_iso: converts epoch milliseconds to ISO-8601 UTC" {
  run epoch_ms_to_iso 1786924800000
  [ "$status" -eq 0 ]
  assert_equal "$output" "2026-08-17T00:00:00Z"
}

@test "epoch_ms_to_iso: rejects a non-numeric timestamp" {
  # bc evaluates bare words to 0, which used to convert to 1970 instead of failing.
  run epoch_ms_to_iso "not-a-timestamp"
  [ "$status" -ne 0 ]
  assert_contains "$output" "not epoch milliseconds"
  [[ "$output" != *"1970-"* ]]
}

@test "epoch_ms_to_iso: never answers with the current time" {
  # A bound that cannot be converted must not silently become "now".
  run epoch_ms_to_iso ""
  [ "$status" -ne 0 ]
  [[ "$output" != *"$(date -u +%Y-%m-%d)"* ]]
}

# =============================================================================
# Flags handed to kube-logger
# =============================================================================
@test "log: passes both ends of the range to kube-logger" {
  export START_TIME=1786924800000
  export END_TIME=1787011199000

  run bash "$LOG_SCRIPT"
  [ "$status" -eq 0 ]
  assert_contains "$output" "--start-time 2026-08-17T00:00:00Z"
  assert_contains "$output" "--end-time 2026-08-17T23:59:59Z"
}

@test "log: omits --end-time when the request has no upper bound" {
  export START_TIME=1786924800000

  run bash "$LOG_SCRIPT"
  [ "$status" -eq 0 ]
  assert_contains "$output" "--start-time 2026-08-17T00:00:00Z"
  [[ "$output" != *"--end-time"* ]]
}

@test "log: fails when a supplied bound cannot be converted" {
  export START_TIME="not-a-timestamp"

  run bash "$LOG_SCRIPT"
  [ "$status" -ne 0 ]
  [[ "$output" != *"--start-time"* ]]
}

# =============================================================================
# Namespace
# =============================================================================
@test "log: falls back to the nullplatform namespace when no pod is found" {
  run bash "$LOG_SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" != *"No such file"* ]]
  grep -qxF -- '[nullplatform]' "$STUB_ROOT/argv"
}

@test "log: reads from the namespace the scope's pods run in" {
  kubectl() { echo "apps-team"; }
  export -f kubectl
  export NAMESPACE_OVERRIDE="override"

  run bash "$LOG_SCRIPT"
  [ "$status" -eq 0 ]
  assert_contains "$output" "--namespace apps-team"
}

# =============================================================================
# Arguments reach kube-logger as given, never parsed again by the shell
# =============================================================================
@test "log: each argument reaches kube-logger as a single value" {
  export DEPLOYMENT_ID="d 1" INSTANCE_ID="i 1" LIMIT="10" NEXT_PAGE_TOKEN="t 1" FILTER_PATTERN="a b"

  run bash "$LOG_SCRIPT"
  [ "$status" -eq 0 ]
  for value in "[2075362883]" "[d 1]" "[i 1]" "[10]" "[t 1]" "[a b]"; do
    grep -qxF -- "$value" "$STUB_ROOT/argv"
  done
}

@test "log: omits the optional flags that have no value" {
  run bash "$LOG_SCRIPT"
  [ "$status" -eq 0 ]
  for flag in --deployment-id --next-page-token --filter --instance-id --limit --start-time --end-time; do
    ! grep -qxF -- "[$flag]" "$STUB_ROOT/argv" || false
  done
}

@test "log: a filter pattern with shell syntax reaches kube-logger verbatim" {
  export FILTER_PATTERN='cost is $HOME and "quoted"'

  run bash "$LOG_SCRIPT"
  [ "$status" -eq 0 ]
  grep -qxF -- '[cost is $HOME and "quoted"]' "$STUB_ROOT/argv"
}

@test "log: a filter pattern with an unbalanced quote reaches kube-logger verbatim" {
  export FILTER_PATTERN='say "hello and $HOME'

  run bash "$LOG_SCRIPT"
  [ "$status" -eq 0 ]
  grep -qxF -- "[$FILTER_PATTERN]" "$STUB_ROOT/argv"
}

@test "log: a NAMESPACE_OVERRIDE with shell metacharacters reaches kube-logger verbatim" {
  export NAMESPACE_OVERRIDE='ns1 $HOME'

  run bash "$LOG_SCRIPT"
  [ "$status" -eq 0 ]
  grep -qxF -- "[$NAMESPACE_OVERRIDE]" "$STUB_ROOT/argv"
}

@test "log: a next page token with shell metacharacters reaches kube-logger verbatim" {
  export NEXT_PAGE_TOKEN='tok$((1+1)) $HOME'

  run bash "$LOG_SCRIPT"
  [ "$status" -eq 0 ]
  grep -qxF -- "[$NEXT_PAGE_TOKEN]" "$STUB_ROOT/argv"
}

# =============================================================================
# Scope in another cluster (TELEMETRY_REQUIRE_SCOPE_IN_CLUSTER)
# =============================================================================

# kubectl answers the scope lookup from MOCK_SCOPE_NS, or fails with MOCK_KUBECTL_ERROR
mock_scope_lookup() {
  kubectl() {
    [ -z "${MOCK_KUBECTL_ERROR:-}" ] || { echo "$MOCK_KUBECTL_ERROR" >&2; return 1; }
    case "$*" in
      "get deployments,services,cronjobs,jobs"*) printf '%b' "${MOCK_SCOPE_NS:-}" ;;
      *) return 1 ;;
    esac
  }
  export -f kubectl
}

@test "log: off by default, a scope with no objects here still reads logs" {
  mock_scope_lookup

  run bash "$LOG_SCRIPT"
  [ "$status" -eq 0 ]
  assert_contains "$output" "--scope-id 2075362883"
}

@test "log: when required, fails for a scope this cluster does not run" {
  mock_scope_lookup
  export TELEMETRY_REQUIRE_SCOPE_IN_CLUSTER=true

  run bash "$LOG_SCRIPT"
  [ "$status" -eq 1 ]
  assert_contains "$output" "scope 2075362883 has no deployments, services, cronjobs or jobs in this cluster"
  [[ "$output" != *"--scope-id"* ]]
}

@test "log: when required, reads logs for a scope this cluster runs" {
  mock_scope_lookup
  export TELEMETRY_REQUIRE_SCOPE_IN_CLUSTER=true
  export MOCK_SCOPE_NS="payments\n"

  run bash "$LOG_SCRIPT"
  [ "$status" -eq 0 ]
  assert_contains "$output" "--scope-id 2075362883"
}

@test "log: when required, a failed lookup still reads logs and warns" {
  mock_scope_lookup
  export TELEMETRY_REQUIRE_SCOPE_IN_CLUSTER=true
  export MOCK_KUBECTL_ERROR="forbidden"

  run bash "$LOG_SCRIPT"
  [ "$status" -eq 0 ]
  assert_contains "$output" "could not check whether scope 2075362883 runs in this cluster"
  assert_contains "$output" "--scope-id 2075362883"
}

# =============================================================================
# Permissions only in namespaces labeled nullplatform=true
# =============================================================================
labeled_access() {
  export NP_RBAC_CLUSTER_ROLE=scopes-role NP_RBAC_SUBJECT=agents:worker
  np() {
    [ -z "${MOCK_NP_ERROR:-}" ] || { echo "$MOCK_NP_ERROR" >&2; return 1; }
    echo '{"scope": {"id": "2075362883", "nrn": "organization=1:scope=2075362883"},
      "providers": {"container-orchestration": {"cluster": {"namespace": "team-a"}}}}'
  }
  export -f np
  kubectl() {
    case "$*" in
      "auth can-i list secrets -n team-a") return 0 ;;
      *) echo "unexpected kubectl $*" >&2; return 1 ;;
    esac
  }
  export -f kubectl
}

@test "log: with permissions only in labeled namespaces, reads the logs of the scope's namespace" {
  labeled_access

  run bash "$LOG_SCRIPT"
  [ "$status" -eq 0 ]
  assert_contains "$output" "--namespace team-a --application-id 26611171 --scope-id 2075362883"
  [[ "$output" != *"unexpected kubectl"* ]]
}

@test "log: with permissions only in labeled namespaces, fails when the scope's namespace cannot be resolved" {
  labeled_access
  export MOCK_NP_ERROR="unauthorized"

  run bash "$LOG_SCRIPT"
  [ "$status" -eq 1 ]
  assert_contains "$output" "Could not read scope 2075362883 from nullplatform to resolve its namespace"
  [[ "$output" != *"--scope-id"* ]]
}
