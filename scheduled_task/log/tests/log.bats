#!/usr/bin/env bats
# =============================================================================
# Unit tests for scheduled_task/log/log
# Tests the flags handed to kube-logger, which is stubbed
# =============================================================================

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"
  LOG_SCRIPT="$PROJECT_ROOT/scheduled_task/log/log"

  # Stand in for kube-logger at the path the script derives
  STUB_ROOT="$(mktemp -d)"
  mkdir -p "$STUB_ROOT/log/kube-logger-bash"
  # Echoes its arguments, and writes one per line to argv so tests can tell them apart
  printf '#!/usr/bin/env bash\necho "$@"\nprintf "[%%s]\\n" "$@" > "%s/argv"\n' "$STUB_ROOT" > "$STUB_ROOT/log/kube-logger-bash/exec"
  chmod +x "$STUB_ROOT/log/kube-logger-bash/exec"

  unset DEPLOYMENT_ID NEXT_PAGE_TOKEN START_TIME NP_RBAC_CLUSTER_ROLE NP_RBAC_SUBJECT

  # No cluster: the pod lookup finds nothing and the namespace falls back
  kubectl() { return 1; }
  export -f kubectl

  export OVERRIDES_PATH="$STUB_ROOT"
  export SERVICE_PATH="$PROJECT_ROOT/k8s"
  export APPLICATION_ID="26611171"
  export SCOPE_ID="2075362883"
}

teardown() {
  unset OVERRIDES_PATH SERVICE_PATH APPLICATION_ID SCOPE_ID 2>/dev/null || true
  unset DEPLOYMENT_ID NEXT_PAGE_TOKEN START_TIME 2>/dev/null || true
  unset -f kubectl 2>/dev/null || true
  [ -n "$STUB_ROOT" ] && rm -rf "$STUB_ROOT"
}

@test "log: passes the required flags to kube-logger" {
  export DEPLOYMENT_ID="123"

  run bash "$LOG_SCRIPT"
  [ "$status" -eq 0 ]
  assert_contains "$output" "--namespace nullplatform --application-id 26611171 --scope-id 2075362883 --deployment-id 123"
}

@test "log: omits the optional flags that have no value" {
  run bash "$LOG_SCRIPT"
  [ "$status" -eq 0 ]
  for flag in --deployment-id --next-page-token --start-time; do
    ! grep -qxF -- "[$flag]" "$STUB_ROOT/argv" || false
  done
}

@test "log: converts the start time to ISO-8601 UTC" {
  export START_TIME=1786924800000

  run bash "$LOG_SCRIPT"
  [ "$status" -eq 0 ]
  assert_contains "$output" "--start-time 2026-08-17T00:00:00Z"
}

@test "log: a next page token with shell metacharacters reaches kube-logger verbatim" {
  export NEXT_PAGE_TOKEN='tok $HOME'

  run bash "$LOG_SCRIPT"
  [ "$status" -eq 0 ]
  grep -qxF -- "[$NEXT_PAGE_TOKEN]" "$STUB_ROOT/argv"
}

@test "log: a deployment id with shell metacharacters reaches kube-logger verbatim" {
  export DEPLOYMENT_ID='1$((2+3))'

  run bash "$LOG_SCRIPT"
  [ "$status" -eq 0 ]
  grep -qxF -- "[$DEPLOYMENT_ID]" "$STUB_ROOT/argv"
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

@test "log: with permissions only in labeled namespaces, reads the logs of the scope's namespace" {
  export NP_RBAC_CLUSTER_ROLE=scopes-role NP_RBAC_SUBJECT=agents:worker
  np() {
    echo '{"scope": {"id": "2075362883", "nrn": "organization=1:scope=2075362883"},
      "providers": {"container-orchestration": {"cluster": {"namespace": "team-a"}}}}'
  }
  export -f np
  kubectl() { [ "$*" = "auth can-i list secrets -n team-a" ]; }
  export -f kubectl

  run bash "$LOG_SCRIPT"
  [ "$status" -eq 0 ]
  assert_contains "$output" "--namespace team-a --application-id 26611171 --scope-id 2075362883"
}
