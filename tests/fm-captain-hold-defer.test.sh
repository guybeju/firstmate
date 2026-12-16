#!/usr/bin/env bash
# Behavior coverage for deferred captain calls.
set -eu
# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
command -v tasks-axi >/dev/null || { echo 'tasks-axi required' >&2; exit 1; }
TMP_ROOT=$(fm_test_tmproot fm-captain-defer)
home="$TMP_ROOT/home"
mkdir -p "$home/data" "$home/state" "$home/config" "$home/projects"
fm_test_tasks_toml "$home/.tasks.toml"
printf '## In flight\n\n## Queued\n\n## Done\n' > "$home/data/backlog.md"
run_hold() {
  FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    FM_CONFIG_OVERRIDE="$home/config" "$ROOT/bin/fm-captain-hold.sh" "$@"
}
show_task() { (cd "$home" && tasks-axi show "$1" --full); }
run_hold hold later --title 'Review the change' --reason 'Review is pending' >/dev/null
printf 'later\tlater\tLater\tdefer\n' | run_hold answers --source test >/dev/null
run_hold open later || fail 'undated deferral closed its call'
show_task later | grep -F 'later' >/dev/null || fail 'deferral answer missing'
run_hold hold dated --title 'Review the other change' --reason 'Review is pending' >/dev/null
printf 'dated\tlater\tLater\tdefer\t2099-01-01\n' | run_hold answers --source test >/dev/null
run_hold open dated || fail 'dated deferral closed its call'
show_task dated | grep -F '2099-01-01' >/dev/null || fail 'deferral date missing'
pass 'deferred answers stay open and replay safely'
snapshot=$(FM_HOME="$home" FM_SNAPSHOT_UNDATED_HOLD_AGE_DAYS=0 "$ROOT/bin/fm-fleet-snapshot.sh" --json)
printf '%s' "$snapshot" | jq -e '.backlog.records[] | select(.id == "later") | .hold_bucket == "deferred"' >/dev/null || fail 'undated deferral is not projected as deferred'
run_hold revisit later >/dev/null
snapshot=$(FM_HOME="$home" FM_SNAPSHOT_UNDATED_HOLD_AGE_DAYS=9999 "$ROOT/bin/fm-fleet-snapshot.sh" --json)
printf '%s' "$snapshot" | jq -e '.backlog.records[] | select(.id == "later") | .hold_bucket == "live"' >/dev/null || fail 'revisit did not restore the live call'
run_hold revisit dated >/dev/null
show_task dated | grep -F '  hold_until: 2099-01-01' >/dev/null && fail 'revisit retained the old date'
pass 'deferred calls remain visible and can be revisited'
run_hold hold returning --title 'Review a third change' --reason 'Review is pending' >/dev/null
printf 'later\tlater\tLater\tdefer\n' | run_hold answers --source test >/dev/null
snapshot=$(FM_HOME="$home" FM_SNAPSHOT_UNDATED_HOLD_AGE_DAYS=9999 "$ROOT/bin/fm-fleet-snapshot.sh" --json)
printf '%s' "$snapshot" | jq -e '.backlog.records[] | select(.id == "later") | .hold_bucket == "live"' >/dev/null || fail 'replayed deferral undid an explicit revisit'
pass 'replay survives revisit'
printf 'returning\tlater with date\tLater with date\tdefer\t2099-03-01\n' | run_hold answers --source test >/dev/null
snapshot=$(FM_HOME="$home" FM_SNAPSHOT_NOW=2099-02-28T12:00:00Z "$ROOT/bin/fm-fleet-snapshot.sh" --json)
printf '%s' "$snapshot" | jq -e '.backlog.records[] | select(.id == "returning") | .hold_bucket == "dated"' >/dev/null || fail 'dated call was not deferred before the date'
snapshot=$(FM_HOME="$home" FM_SNAPSHOT_NOW=2099-03-01T12:00:00Z "$ROOT/bin/fm-fleet-snapshot.sh" --json)
printf '%s' "$snapshot" | jq -e '.backlog.records[] | select(.id == "returning") | .hold_bucket == "live"' >/dev/null || fail 'dated call did not return when due'
run_hold revisit returning >/dev/null
run_hold revisit returning >/dev/null || fail 'revisit replay failed'
run_hold open returning || fail 'revisited call did not remain open'
pass 'dated call returns when due and revisit is idempotent'
FM_CAPTAIN_HOLD_NOW=2020-01-01T00:00:00Z run_hold hold ancient --title 'Review the change' --reason 'Review is pending' >/dev/null
printf 'ancient\tlater\tLater\tdefer\n' | run_hold answers --source test >/dev/null
run_hold revisit ancient >/dev/null
snapshot=$(FM_HOME="$home" "$ROOT/bin/fm-fleet-snapshot.sh" --json)
printf '%s' "$snapshot" | jq -e '.backlog.records[] | select(.id == "ancient") | .hold_bucket == "live"' >/dev/null || fail 'revisited old deferral did not return to the live call'
pass 'revisiting an old deferral returns it to the live call'
run_hold hold no-mode-later --title 'Review the change' --reason 'Review remains pending' >/dev/null
printf 'no-mode-later\tlater\tLater\n' | run_hold answers --source test >/dev/null || fail 'later answer without a mode was refused'
run_hold open no-mode-later || fail 'later answer without a mode closed its call'
snapshot=$(FM_HOME="$home" "$ROOT/bin/fm-fleet-snapshot.sh" --json)
printf '%s' "$snapshot" | jq -e '.backlog.records[] | select(.id == "no-mode-later") | .hold_bucket == "deferred"' >/dev/null || fail 'later answer without a mode was not deferred'
pass 'a later answer sent without a mode stays deferred'
run_hold hold release-later --title 'Review another change' --reason 'Review remains pending' >/dev/null
printf 'release-later\tlater\tLater\trelease\n' | run_hold answers --source test >/dev/null || fail 'release-mode later answer was refused'
run_hold open release-later || fail 'release-mode later answer released its call'
snapshot=$(FM_HOME="$home" "$ROOT/bin/fm-fleet-snapshot.sh" --json)
printf '%s' "$snapshot" | jq -e '.backlog.records[] | select(.id == "release-later") | .hold_bucket == "deferred"' >/dev/null || fail 'release-mode later answer was not deferred'
pass 'a release-mode later answer cannot release the hold'
