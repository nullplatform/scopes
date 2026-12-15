#!/usr/bin/env bats

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"
  EXEC="$PROJECT_ROOT/scheduled_task/log/kube-logger-bash/exec"
  export KUBECTL_LOGS_ARGS="$BATS_TEST_TMPDIR/kubectl.logs.args"
  kubectl() {
    case "$1 $2" in
      "get jobs") echo '{"items":[{"metadata":{"name":"job-a"}}]}' ;;
      "get pods") echo "pod-a" ;;
      "get pod") echo "uid-a" ;;
      "-n nullplatform")
        printf '%s\n' "$@" > "$KUBECTL_LOGS_ARGS"
        echo "2026-11-28T00:00:01Z hello"
        ;;
    esac
  }
  export -f kubectl
}

token_for() {
  printf '{"uid-a":"%s"}' "$1" | base64 | tr -d '\n'
}

@test "scheduled task kube-logger-bash: rejects a limit that is not a number" {
  run bash "$EXEC" --namespace nullplatform --application-id 1 --limit ten

  [ "$status" -eq 1 ]
  assert_contains "$output" "Error: --limit must be a number"
}

@test "scheduled task kube-logger-bash: resumes each pod from the timestamp in the page token" {
  run bash "$EXEC" --namespace nullplatform --application-id 1 --limit 100 --next-page-token "$(token_for 2026-11-28T00:00:00Z)"

  [ "$status" -eq 0 ]
  assert_equal "$(cat "$KUBECTL_LOGS_ARGS")" "$(printf '%s\n' -n nullplatform logs pod-a -c application --timestamps=true --since-time=2026-11-28T00:00:00Z --limit-bytes=102400)"
}

@test "scheduled task kube-logger-bash: ignores a page token timestamp that is not a date" {
  run bash "$EXEC" --namespace nullplatform --application-id 1 --limit 100 --next-page-token "$(token_for 'since yesterday')"

  [ "$status" -eq 0 ]
  assert_equal "$(cat "$KUBECTL_LOGS_ARGS")" "$(printf '%s\n' -n nullplatform logs pod-a -c application --timestamps=true --limit-bytes=102400)"
}
