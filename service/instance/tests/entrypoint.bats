#!/usr/bin/env bats

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"
  export NP_ACTION_CONTEXT='{}'
  export OVERRIDES_PATH=""
  export NP_ARGS_FILE="$BATS_TEST_TMPDIR/np.args"
  np() { printf '%s\n' "$@" > "$NP_ARGS_FILE"; }
  export -f np
  cd "$BATS_TEST_TMPDIR"
}

@test "instance entrypoint: a SERVICE_PATH with spaces is passed as one argument" {
  export SERVICE_PATH="$BATS_TEST_TMPDIR/my services"

  run bash "$BATS_TEST_DIRNAME/../entrypoint" </dev/null

  [ "$status" -eq 0 ]
  assert_equal "$(cat "$NP_ARGS_FILE")" "$(printf '%s\n' service workflow exec --no-output --workflow "$SERVICE_PATH/instance/workflows/list.yaml")"
}
