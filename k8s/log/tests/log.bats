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
  printf '#!/usr/bin/env bash\necho "$@"\n' > "$STUB_ROOT/log/kube-logger-go/bin/$platform/exec-$arch"
  chmod +x "$STUB_ROOT/log/kube-logger-go/bin/$platform/exec-$arch"

  export SERVICE_PATH="$STUB_ROOT"
  mkdir -p "$STUB_ROOT/utils" "$STUB_ROOT/naming"
  cp "$PROJECT_ROOT/k8s/utils/resolve_k8s_namespace" "$PROJECT_ROOT/k8s/utils/get_config_value" "$STUB_ROOT/utils/"
  cp "$PROJECT_ROOT/k8s/naming/resolve_names" "$STUB_ROOT/naming/"

  # kubectl lists the scope's objects in MOCK_SCOPE_NS, or fails with MOCK_KUBECTL_ERROR and no pods
  mkdir -p "$STUB_ROOT/bin"
  printf '#!/usr/bin/env bash\n[ -z "$MOCK_KUBECTL_ERROR" ] || { echo "$MOCK_KUBECTL_ERROR" >&2; exit 1; }\ncase "$*" in "get deployments,services,cronjobs,jobs"*) printf "%%b" "$MOCK_SCOPE_NS" ;; esac\n' > "$STUB_ROOT/bin/kubectl"
  chmod +x "$STUB_ROOT/bin/kubectl"
  export PATH="$STUB_ROOT/bin:$PATH"
  export MOCK_SCOPE_NS=""
  unset MOCK_KUBECTL_ERROR
  export APPLICATION_ID="26611171"
  export SCOPE_ID="2075362883"

  # epoch_ms_to_iso is defined inside the script; extract it for isolated testing
  eval "$(sed -n '/^epoch_ms_to_iso()/,/^}/p' "$LOG_SCRIPT")"
}

teardown() {
  unset -f epoch_ms_to_iso 2>/dev/null || true
  unset SERVICE_PATH APPLICATION_ID SCOPE_ID START_TIME END_TIME TELEMETRY_REQUIRE_SCOPE_IN_CLUSTER MOCK_SCOPE_NS 2>/dev/null || true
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
# Scope in another cluster (TELEMETRY_REQUIRE_SCOPE_IN_CLUSTER)
# =============================================================================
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
