#!/usr/bin/env bash
# Run a command until a line of its output matches a pass or fail pattern, or
# a wall-clock timeout, then stop it. For simulators that never exit by
# themselves (Linux's /init sleeps forever once it is done).
#
# Usage: k9r5-run-until.sh <timeout_s> <log> <pass_regex> <fail_regex> -- <cmd> [args...]
# Exits 0 on a pass match, 1 on a fail match or timeout. Output also goes to <log>.
set -u

if [ $# -lt 6 ] || [ "$5" != "--" ]; then
    echo "Usage: $0 <timeout_s> <log> <pass_regex> <fail_regex> -- <cmd> [args...]" >&2
    exit 2
fi
timeout_s=$1 log=$2 pass=$3 fail=$4
shift 5

mkdir -p "$(dirname "$log")"
: > "$log"
"$@" > >(tee -a "$log") 2>&1 &
pid=$!

result=1 why="timeout after ${timeout_s} s"
deadline=$((SECONDS + timeout_s))
while [ $SECONDS -lt "$deadline" ]; do
    if grep -qE -- "$pass" "$log"; then result=0 why="pass marker"; break; fi
    if grep -qE -- "$fail" "$log"; then why="fail marker"; break; fi
    if ! kill -0 "$pid" 2>/dev/null; then why="command exited"; break; fi
    sleep 2
done
kill "$pid" 2>/dev/null
wait "$pid" 2>/dev/null
echo "[K9R5] Stopped: $why (log: $log)"
[ $result -eq 0 ] && echo "[K9R5] SUCCESS" || echo "[K9R5] FAILED"
exit $result
