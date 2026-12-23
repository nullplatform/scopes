#!/usr/bin/env bats

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"
  export OVERRIDES_PATH=""
  export NOTIFICATION_ACTION="parameter:read"
  export NP_ARGS_FILE="$BATS_TEST_TMPDIR/np.args"
  np() { printf '%s\n' "$@" > "$NP_ARGS_FILE"; }
  export -f np
  cd "$BATS_TEST_TMPDIR"
}

@test "parameter entrypoint: a SERVICE_PATH with spaces is passed as one argument" {
  export SERVICE_PATH="$BATS_TEST_TMPDIR/my services"

  run bash "$BATS_TEST_DIRNAME/../entrypoint"

  [ "$status" -eq 0 ]
  assert_equal "$(cat "$NP_ARGS_FILE")" "$(printf '%s\n' service workflow exec --no-output --workflow "$SERVICE_PATH/parameters/workflows/read.yaml")"
}

@test "parameter entrypoint: rejects an action that is not a plain name" {
  export SERVICE_PATH="$BATS_TEST_TMPDIR/svc"
  export NOTIFICATION_ACTION='parameter:read all'

  run bash "$BATS_TEST_DIRNAME/../entrypoint"

  [ "$status" -eq 1 ]
  [ ! -e "$NP_ARGS_FILE" ]
  assert_contains "$output" "❌ Invalid parameter action: 'read all'"
}
