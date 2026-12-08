#!/usr/bin/env bash
# Smoke test for a built MacMCP binary. Used by .github/workflows/test.yml and release.yml.
#
#   .github/scripts/smoke-test.sh <path-to-MacMCP>
#
# Checks, failing on the first unmet expectation set:
#   1. each valid mode, with stdin at EOF, exits 0;
#   2. an unknown mode exits 64 (EX_USAGE);
#   3. `all` mode answers a piped initialize + notifications/initialized + tools/list
#      with a non-empty tools array. No tool is called.
#
# Every invocation runs under a wall-clock limit (SMOKE_TIMEOUT_SECONDS, default 30).
# macOS runners have no coreutils `timeout`, so perl's alarm is used: it survives exec,
# and a process killed by it exits 142 (128 + SIGALRM), which fails the check.
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "usage: $0 <path-to-MacMCP>" >&2
  exit 2
fi
bin="$1"
limit="${SMOKE_TIMEOUT_SECONDS:-30}"

if [[ ! -x "$bin" ]]; then
  echo "::error::not an executable file: $bin" >&2
  exit 1
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

run_limited() {
  perl -e 'alarm shift; exec { $ARGV[0] } @ARGV or die "exec $ARGV[0]: $!\n"' "$limit" "$@"
}

failures=0
fail() {
  echo "::error::$1" >&2
  if [[ -s "$work/stderr" ]]; then
    echo "--- stderr ---" >&2
    cat "$work/stderr" >&2
    echo "--------------" >&2
  fi
  failures=$((failures + 1))
}

# 1. Valid modes exit 0 when stdin is at EOF.
for mode in mail reminders calendar all; do
  status=0
  run_limited "$bin" "$mode" </dev/null >/dev/null 2>"$work/stderr" || status=$?
  if [[ "$status" -eq 0 ]]; then
    echo "ok: '$mode' with stdin at EOF exited 0"
  else
    fail "mode '$mode' with stdin at EOF exited $status, expected 0"
  fi
done

# 2. Unknown mode is a usage error.
status=0
run_limited "$bin" not-a-mode </dev/null >/dev/null 2>"$work/stderr" || status=$?
if [[ "$status" -eq 64 ]]; then
  echo "ok: unknown mode exited 64"
else
  fail "unknown mode exited $status, expected 64"
fi

# 3. MCP handshake + tools/list over stdio (newline-delimited JSON-RPC).
cat >"$work/requests.jsonl" <<'JSON'
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"macmcp-ci-smoke","version":"1.0.0"}}}
{"jsonrpc":"2.0","method":"notifications/initialized"}
{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}
JSON

status=0
run_limited "$bin" all <"$work/requests.jsonl" >"$work/responses.jsonl" 2>"$work/stderr" || status=$?
if [[ "$status" -ne 0 ]]; then
  fail "'all' mode exited $status after the tools/list exchange, expected 0"
fi

# stdout is the protocol channel: every line must be JSON, so jq failing to parse is a failure too.
if count="$(jq -e -s -r '
    (map(select(.id == 1)) | .[0]) as $init
    | (map(select(.id == 2)) | .[0]) as $list
    | if ($init.result.serverInfo.name | type) != "string" then
        error("no valid initialize result: \($init)")
      elif ($list.result.tools | type) != "array" then
        error("no tools array in tools/list response: \($list)")
      else
        $list.result.tools | length
      end
  ' "$work/responses.jsonl" 2>"$work/jq-error")"; then
  if [[ "$count" =~ ^[0-9]+$ ]] && [[ "$count" -gt 0 ]]; then
    echo "ok: tools/list in 'all' mode returned $count tools"
  else
    fail "tools/list in 'all' mode returned '$count' tools, expected more than 0"
  fi
else
  echo "--- stdout ---" >&2
  head -c 4000 "$work/responses.jsonl" >&2 || true
  echo >&2
  fail "could not read the expected JSON-RPC responses: $(cat "$work/jq-error")"
fi

if [[ "$failures" -gt 0 ]]; then
  echo "smoke test: $failures check(s) failed" >&2
  exit 1
fi
echo "smoke test: all checks passed"
