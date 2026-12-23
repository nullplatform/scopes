#!/usr/bin/env bats

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"
  export OVERRIDES_PATH=""
  export NOTIFICATION_ACTION="metric:data"
  export NP_ARGS_FILE="$BATS_TEST_TMPDIR/np.args"
  np() { printf '%s\n' "$@" > "$NP_ARGS_FILE"; }
  export -f np
  cd "$BATS_TEST_TMPDIR"
}

@test "metric entrypoint: a SERVICE_PATH with spaces is passed as one argument" {
  export SERVICE_PATH="$BATS_TEST_TMPDIR/my services"

  run bash "$BATS_TEST_DIRNAME/../entrypoint"

  [ "$status" -eq 0 ]
  assert_equal "$(cat "$NP_ARGS_FILE")" "$(printf '%s\n' service workflow exec --no-output --workflow "$SERVICE_PATH/metric/workflows/metric.yaml")"
}

@test "metric entrypoint: an override workflow with spaces in its path is passed as one argument" {
  export SERVICE_PATH="$BATS_TEST_TMPDIR/svc"
  export OVERRIDES_PATH="$BATS_TEST_TMPDIR/my overrides"
  mkdir -p "$OVERRIDES_PATH/metric/workflows"
  touch "$OVERRIDES_PATH/metric/workflows/list.yaml"
  export NOTIFICATION_ACTION="metric:list"

  run bash "$BATS_TEST_DIRNAME/../entrypoint"

  [ "$status" -eq 0 ]
  assert_equal "$(cat "$NP_ARGS_FILE")" "$(printf '%s\n' service workflow exec --no-output --workflow "$SERVICE_PATH/metric/workflows/list.yaml" --overrides "$OVERRIDES_PATH/metric/workflows/list.yaml")"
}
