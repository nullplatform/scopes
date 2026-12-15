#!/usr/bin/env bats

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"
  EXEC="$PROJECT_ROOT/k8s/log/kube-logger-bash/exec"
  export KUBECTL_LOGS_ARGS="$BATS_TEST_TMPDIR/kubectl.logs.args"
  kubectl() {
    case "$1 $2" in
      "get pods") echo "pod-a|uid-a" ;;
    esac
    for arg in "$@"; do
      if [ "$arg" = "logs" ]; then
        printf '%s\n' "$@" > "$KUBECTL_LOGS_ARGS"
        echo "2026-11-28T00:00:01Z hello"
      fi
    done
  }
  export -f kubectl
}

token_for() {
  printf '{"uid-a":"%s"}' "$1" | base64 | tr -d '\n'
}

@test "kube-logger-bash: rejects a limit that is not a number" {
  run bash "$EXEC" --namespace nullplatform --application-id 1 --limit ten

  [ "$status" -eq 1 ]
  assert_contains "$output" "Error: --limit must be a number"
}

@test "kube-logger-bash: resumes each pod from the timestamp in the page token" {
  run bash "$EXEC" --namespace nullplatform --application-id 1 --limit 20 --next-page-token "$(token_for 2026-11-28T00:00:00Z)"

  [ "$status" -eq 0 ]
  assert_equal "$(cat "$KUBECTL_LOGS_ARGS")" "$(printf '%s\n' -n nullplatform logs pod-a -c application --timestamps=true --since-time=2026-11-28T00:00:00Z --limit-bytes=61440)"
}

@test "kube-logger-bash: ignores a page token timestamp that is not a date" {
  run bash "$EXEC" --namespace nullplatform --application-id 1 --limit 20 --next-page-token "$(token_for 'since yesterday')"

  [ "$status" -eq 0 ]
  assert_equal "$(cat "$KUBECTL_LOGS_ARGS")" "$(printf '%s\n' -n nullplatform logs pod-a -c application --timestamps=true --limit-bytes=61440)"
}
