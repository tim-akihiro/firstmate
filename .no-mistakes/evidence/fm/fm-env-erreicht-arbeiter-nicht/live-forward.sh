#!/usr/bin/env bash
# Live drive: real bin/fm-spawn.sh against a real private tmux server.
# Only treehouse is stubbed (its `get` cd's the pane shell into a scratch worktree).
set -u
ROOT=${ROOT:?}
. "$ROOT/tests/fixtures.sh"
fail() { echo "FAIL: $*"; }
LAB=$(mktemp -d "${TMPDIR:-/tmp}/fm-lab.XXXXXX"); LAB=$(cd "$LAB" && pwd -P)
"$ROOT/bin/fm-lab-home.sh" create "$LAB/home" >/dev/null
H="$LAB/home"; mkdir -p "$H/state" "$H/data" "$H/config" "$H/projects"; touch "$H/state/.last-watcher-beat"
SOCK="$LAB/tmux.sock"
cleanup() { tmux -S "$SOCK" kill-server >/dev/null 2>&1; rm -rf "$LAB"; }
trap cleanup EXIT
FB="$LAB/fakebin"; mkdir -p "$FB"
cat > "$FB/treehouse" <<'SH'
#!/bin/sh
[ "${1:-}" != --root ] || shift 2
case "${1:-}" in get) cd "$FWD_WT" && exec /bin/bash --noprofile --norc ;; esac
exit 0
SH
chmod +x "$FB/treehouse"
cat > "$LAB/probe.sh" <<SH
#!/bin/sh
printf '%s' "\${FWD_LIVE_SECRET-unset}" > '$LAB/worker-secret'
printf '%s' "\${FWD_LIVE_UNSET-unset}" > '$LAB/worker-unset'
ls -A "\${TMPDIR:-/tmp}" >/dev/null
exec sleep 600
SH
SECRET='live-fwd-4419 it'"'"'s $HOME `x` "q" a\b'
run_case() {  # <id> <proj> <wt> ; caller env decides
  local id=$1 proj=$2 wt=$3
  mkdir -p "$H/data/$id"
  printf '# Task\n## Captain'"'"'s intent\nlive forward %s\n\n## Firstmate spec\nprobe.\n' "$id" > "$H/data/$id/brief.md"
  env -u FM_ROOT_OVERRIDE -u FM_STATE_OVERRIDE -u FM_DATA_OVERRIDE -u FM_CONFIG_OVERRIDE -u FM_PROJECTS_OVERRIDE \
    -u NO_MISTAKES_GATE -u FM_GATE_REFUSE_BYPASS \
    FM_HOME="$H" HOME="$LAB/user-home" CLAUDE_CONFIG_DIR= FWD_WT="$wt" \
    TMUX="$SOCK,$(tmux -S "$SOCK" display -p '#{pid}'),0" PATH="$FB:$PATH" \
    "$ROOT/bin/fm-spawn.sh" "$id" "$proj" --mode no-mistakes --yolo off --harness "/bin/sh '$LAB/probe.sh'" 2>&1
}
mkdir -p "$LAB/user-home"
# Long-lived tmux server started BEFORE the caller exports the value (the staleness gap).
env -u FWD_LIVE_SECRET PATH="$FB:$PATH" FWD_WT=/nonexistent tmux -S "$SOCK" new-session -d -s firstmate -x 160 -y 45 -c "$LAB" /bin/bash --noprofile --norc
echo "== tmux server env has FWD_LIVE_SECRET? -> $(tmux -S "$SOCK" show-environment -g FWD_LIVE_SECRET 2>&1)"

echo; echo "### S1 forward enabled: value reaches worker, not scrollback"
fm_git_worktree "$LAB/p1" "$LAB/w1" w1 >/dev/null 2>&1
printf 'FWD_LIVE_SECRET\nFWD_LIVE_UNSET\n' > "$H/config/launch-env-forward"
out=$(unset FWD_LIVE_UNSET; FWD_LIVE_SECRET="$SECRET" run_case fwd-a1 "$LAB/p1" "$LAB/w1"); st=$?
echo "spawn exit=$st"; echo "$out" | tail -5 | sed "s/$(printf '%s' live-fwd-4419)/<LEAK>/g"
for i in $(seq 1 40); do [ -f "$LAB/worker-secret" ] && break; sleep 0.5; done
got=$(cat "$LAB/worker-secret" 2>/dev/null)
[ "$got" = "$SECRET" ] && echo "PASS worker received exact value byte-for-byte" || fail "worker got: $got"
echo "worker FWD_LIVE_UNSET=$(cat "$LAB/worker-unset" 2>/dev/null)"
win=$(tmux -S "$SOCK" list-windows -a -F '#{session_name}:#{window_name}' | grep fwd-a1 | head -1)
echo "worker window: $win"
sb=$(tmux -S "$SOCK" capture-pane -p -J -S - -t "$win")
echo "--- worker pane scrollback ---"; echo "$sb"; echo "--- end ---"
case "$sb" in *live-fwd-4419*) fail "secret in pane scrollback";; *) echo "PASS secret absent from pane scrollback";; esac
case "$out" in *live-fwd-4419*) fail "secret in spawn output";; *) echo "PASS secret absent from spawn output";; esac
leftover=$(find "$LAB" "${TMPDIR:-/tmp}" -maxdepth 3 -name 'launch.*.sh' -newer "$H/config/launch-env-forward" 2>/dev/null | xargs -r grep -l live-fwd-4419 2>/dev/null)
[ -z "$leftover" ] && echo "PASS no launch file carrying the value left on disk" || fail "leftover: $leftover"
echo "server global env still lacks it -> $(tmux -S "$SOCK" show-environment -g FWD_LIVE_SECRET 2>&1)"

echo; echo "### S2 no config file: value NOT forwarded (opt-in)"
rm -f "$H/config/launch-env-forward" "$LAB/worker-secret"
fm_git_worktree "$LAB/p2" "$LAB/w2" w2 >/dev/null 2>&1
out=$(FWD_LIVE_SECRET="$SECRET" run_case fwd-a2 "$LAB/p2" "$LAB/w2"); st=$?
echo "spawn exit=$st"
for i in $(seq 1 40); do [ -f "$LAB/worker-secret" ] && break; sleep 0.5; done
got=$(cat "$LAB/worker-secret" 2>/dev/null)
[ "$got" = unset ] && echo "PASS worker did not receive the value (staleness gap remains without opt-in)" || fail "worker got: $got"

echo; echo "### S3 refused names: FM_* and CLAUDE_CONFIG_DIR refused before any pane"
for bad in FM_HOME CLAUDE_CONFIG_DIR SPAWN_CALLER_ENV; do
  printf '%s\n' "$bad" > "$H/config/launch-env-forward"
  before=$(tmux -S "$SOCK" list-windows -a | wc -l)
  out=$(FWD_LIVE_SECRET="$SECRET" run_case "fwd-r-$(echo $bad | tr 'A-Z_' 'a-z-')" "$LAB/p2" "$LAB/w2"); st=$?
  after=$(tmux -S "$SOCK" list-windows -a | wc -l)
  echo "$bad: exit=$st windows $before->$after :: $(echo "$out" | grep -m1 error)"
  [ "$st" -ne 0 ] && [ "$before" = "$after" ] && echo "PASS $bad refused, no pane" || fail "$bad not refused"
done

echo; echo "### S4 malformed file (assignment) refused"
printf 'FWD_LIVE_SECRET=foo\n' > "$H/config/launch-env-forward"
out=$(FWD_LIVE_SECRET="$SECRET" run_case fwd-m1 "$LAB/p2" "$LAB/w2"); st=$?
echo "exit=$st :: $(echo "$out" | grep -m1 error)"
[ "$st" -ne 0 ] && echo "PASS malformed refused" || fail "malformed accepted"
