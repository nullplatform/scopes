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

  unset DEPLOYMENT_ID NEXT_PAGE_TOKEN START_TIME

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
  local marker="$STUB_ROOT/marker"
  export NEXT_PAGE_TOKEN="tok; touch $marker"

  run bash "$LOG_SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -e "$marker" ]
  grep -qxF -- "[$NEXT_PAGE_TOKEN]" "$STUB_ROOT/argv"
}

@test "log: a deployment id with shell metacharacters reaches kube-logger verbatim" {
  local marker="$STUB_ROOT/marker"
  export DEPLOYMENT_ID="1\$(touch $marker)"

  run bash "$LOG_SCRIPT"
  [ "$status" -eq 0 ]
  [ ! -e "$marker" ]
  grep -qxF -- "[$DEPLOYMENT_ID]" "$STUB_ROOT/argv"
}
