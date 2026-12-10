#!/usr/bin/env bats
# =============================================================================
# Unit tests for scheduled_task log/log
# Tests the scope check before reading logs (TELEMETRY_REQUIRE_SCOPE_IN_CLUSTER),
# with the layout the agent runs it in: k8s as SERVICE_PATH, scheduled_task as OVERRIDES_PATH
# =============================================================================

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"
  LOG_SCRIPT="$PROJECT_ROOT/scheduled_task/log/log"

  # Stand in for the kube-logger script under OVERRIDES_PATH
  STUB_ROOT="$(mktemp -d)"
  mkdir -p "$STUB_ROOT/log/kube-logger-bash" "$STUB_ROOT/bin"
  printf '#!/usr/bin/env bash\necho "$@"\n' > "$STUB_ROOT/log/kube-logger-bash/exec"
  chmod +x "$STUB_ROOT/log/kube-logger-bash/exec"

  # kubectl lists the scope's objects in MOCK_SCOPE_NS, or fails with MOCK_KUBECTL_ERROR
  printf '#!/usr/bin/env bash\n[ -z "$MOCK_KUBECTL_ERROR" ] || { echo "$MOCK_KUBECTL_ERROR" >&2; exit 1; }\ncase "$*" in "get deployments,services,cronjobs,jobs"*) printf "%%b" "$MOCK_SCOPE_NS" ;; esac\n' > "$STUB_ROOT/bin/kubectl"
  chmod +x "$STUB_ROOT/bin/kubectl"
  export PATH="$STUB_ROOT/bin:$PATH"

  export SERVICE_PATH="$PROJECT_ROOT/k8s"
  export OVERRIDES_PATH="$STUB_ROOT"
  export APPLICATION_ID="26611171"
  export SCOPE_ID="2075362883"
  export MOCK_SCOPE_NS=""
  unset MOCK_KUBECTL_ERROR TELEMETRY_REQUIRE_SCOPE_IN_CLUSTER
}

teardown() {
  rm -rf "$STUB_ROOT"
  unset SERVICE_PATH OVERRIDES_PATH APPLICATION_ID SCOPE_ID MOCK_SCOPE_NS MOCK_KUBECTL_ERROR TELEMETRY_REQUIRE_SCOPE_IN_CLUSTER
}

@test "log: off by default, a scope with no objects here still reads logs" {
  run bash "$LOG_SCRIPT"
  [ "$status" -eq 0 ]
  assert_contains "$output" "--scope-id 2075362883"
}

@test "log: when required, fails for a scope this cluster does not run" {
  export TELEMETRY_REQUIRE_SCOPE_IN_CLUSTER=true

  run bash "$LOG_SCRIPT"
  [ "$status" -eq 1 ]
  assert_contains "$output" "scope 2075362883 has no deployments, services, cronjobs or jobs in this cluster"
  [[ "$output" != *"--scope-id"* ]]
}

@test "log: when required, reads logs for a scope this cluster runs" {
  export TELEMETRY_REQUIRE_SCOPE_IN_CLUSTER=true
  export MOCK_SCOPE_NS="payments\n"

  run bash "$LOG_SCRIPT"
  [ "$status" -eq 0 ]
  assert_contains "$output" "--scope-id 2075362883"
}

@test "log: when required, a failed lookup still reads logs and warns" {
  export TELEMETRY_REQUIRE_SCOPE_IN_CLUSTER=true
  export MOCK_KUBECTL_ERROR="forbidden"

  run bash "$LOG_SCRIPT"
  [ "$status" -eq 0 ]
  assert_contains "$output" "could not check whether scope 2075362883 runs in this cluster"
  assert_contains "$output" "--scope-id 2075362883"
}
