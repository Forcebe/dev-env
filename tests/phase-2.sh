#!/usr/bin/env bash
# Phase 2 acceptance tests: seeing what Claude is doing, and the sessionizer.
# Re-runs phase 1 first; later phases re-run this script.

tests_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "=== phase 1 ==="
bash "$tests_dir/phase-1.sh"
phase_1_status=$?

echo
echo "=== phase 2 ==="
source "$tests_dir/sandbox.sh"

deploy_dry() { (cd "$DEV_ENV_ROOT" && env -u CURRENT_LAYER -u DRY ./dev-env --dry "$1" 2>&1); }

# --- Claude state hook and status bar -----------------------------------------

hook="$DEV_ENV_ROOT/home/.claude/hooks/claude-state"
session_state="$DEV_ENV_ROOT/home/.local/scripts/claude-session-state"

tmux new-session -d -s sbx-claude -x 120 -y 40
tmux split-window -t "=sbx-claude:"
tmux new-window -t "=sbx-claude:"
tmux new-session -d -s sbx-claude-plain
read -r pane other_pane third_pane <<<"$(tmux list-panes -s -t "=sbx-claude" -F '#{pane_id}' | paste -sd' ' -)"

pane_state() { tmux show-options -p -t "$1" -v @claude_state 2>/dev/null; }
set_state() { tmux set-option -p -t "$1" @claude_state "$2"; }
clear_states() {
	local p
	for p in $(tmux list-panes -a -F '#{pane_id}'); do tmux set-option -p -u -t "$p" @claude_state; done
}

# Usage: fire <pane|""> <json> [env...]
# Runs the hook as Claude would, leaving its stdout in $out and exit status in $status.
fire() {
	local target="$1" json="$2"
	shift 2
	if [[ -n "$target" ]]; then
		out=$(printf '%s' "$json" | env "$@" TMUX_PANE="$target" "$hook")
	else
		out=$(printf '%s' "$json" | env -u TMUX_PANE "$@" "$hook")
	fi
	status=$?
}
event() { printf '{"session_id":"abc","cwd":"/tmp","hook_event_name":"%s"%s}' "$1" "${2:-}"; }

echo "claude-state hook: events set the pane's @claude_state"
for case in "UserPromptSubmit|idle|working" \
	"PreToolUse|idle|working" \
	"PostToolUse|waiting|working" \
	"Notification|working|waiting" \
	"Stop|working|idle"; do
	IFS='|' read -r name before after <<<"$case"
	set_state "$pane" "$before"
	fire "$pane" "$(event "$name")"
	check "$name sets $after" "$after" "$(pane_state "$pane")"
	check "$name exits zero" "0" "$status"
	check "$name writes nothing to stdout" "" "$out"
	check "$name leaves other panes alone" "" "$(pane_state "$other_pane")"
done

set_state "$pane" idle
fire "$pane" "$(event PreToolUse ',"tool_name":"AskUserQuestion","tool_input":{}')"
check "asking a question sets waiting" "waiting" "$(pane_state "$pane")"

set_state "$pane" working
# The nested copy comes first, so a regex that matched escaped quotes would find it.
fire "$pane" '{"tool_input":{"command":"echo \"tool_name\":\"AskUserQuestion\""},"tool_name":"Bash","hook_event_name":"PreToolUse"}'
check "a tool whose input mentions AskUserQuestion sets working" "working" "$(pane_state "$pane")"

set_state "$pane" idle
fire "$pane" "$(event Notification ',"notification_type":"idle_prompt","message":"Claude is waiting for your input"')"
check "the idle reminder leaves an idle session idle" "idle" "$(pane_state "$pane")"
fire "$pane" "$(event Notification ',"notification_type":"permission_prompt","message":"Claude needs your permission"')"
check "a permission prompt sets waiting" "waiting" "$(pane_state "$pane")"

set_state "$pane" working
fire "$pane" "$(event SessionEnd ',"reason":"prompt_input_exit"')"
check "exiting Claude clears the state" "" "$(pane_state "$pane")"
check "exiting Claude writes nothing to stdout" "" "$out"
set_state "$pane" working
fire "$pane" "$(event SessionEnd ',"reason":"clear"')"
check "/clear sets idle" "idle" "$(pane_state "$pane")"

echo
echo "claude-state hook: does nothing it shouldn't"
set_state "$pane" working
fire "$pane" "$(event PreCompact)"
check "an unknown event leaves the state unchanged" "working" "$(pane_state "$pane")"
check "an unknown event exits zero" "0" "$status"
fire "$pane" "not json"
check "unparseable input leaves the state unchanged" "working" "$(pane_state "$pane")"
check "unparseable input exits zero" "0" "$status"
fire "$pane" ""
check "empty input exits zero" "0" "$status"

mkdir -p "$SANDBOX/logging-tmux"
ln -s "$DEV_ENV_ROOT/tests/fake" "$SANDBOX/logging-tmux/tmux"
fire "" "$(event Stop)" PATH="$SANDBOX/logging-tmux:$PATH"
check "without TMUX_PANE it does not call tmux" "" "$(fake_calls tmux)"
check "without TMUX_PANE it exits zero" "0" "$status"
check "without TMUX_PANE it writes nothing to stdout" "" "$out"
check "without TMUX_PANE the state is unchanged" "working" "$(pane_state "$pane")"

fire "$pane" "$(event Stop)" PATH="$SANDBOX/logging-tmux:$PATH" FAKE_TMUX_OUT="tmux noise" FAKE_TMUX_EXIT=1
check "when tmux fails it exits zero" "0" "$status"
check "when tmux fails it writes nothing to stdout" "" "$out"

fire "$pane" "$(event Stop)" PATH=/usr/bin:/bin
check "without tmux installed it exits zero" "0" "$status"
check "without tmux installed it writes nothing to stdout" "" "$out"

fire "%9999" "$(event Stop)"
check "for a pane that does not exist it exits zero" "0" "$status"
check "for a pane that does not exist it writes nothing to stdout" "" "$out"

echo
echo "claude-session-state: the most urgent state across a session's panes"
clear_states
check "nothing for a session where Claude never ran" "" "$("$session_state" sbx-claude)"
set_state "$third_pane" idle
check "idle when the only Claude is idle" "idle" "$("$session_state" sbx-claude)"
set_state "$other_pane" working
check "working beats idle" "working" "$("$session_state" sbx-claude)"
set_state "$third_pane" waiting
check "waiting beats working, across windows" "waiting" "$("$session_state" sbx-claude)"
check "--icon prints ◆ for waiting" "◆" "$("$session_state" --icon sbx-claude)"
set_state "$third_pane" idle
check "--icon prints ● for working" "●" "$("$session_state" --icon sbx-claude)"
set_state "$other_pane" idle
check "--icon prints ○ for idle" "○" "$("$session_state" --icon sbx-claude)"
check "--icon prints nothing where Claude never ran" "" "$("$session_state" --icon sbx-claude-plain)"
check "does not match a session by prefix" "" "$("$session_state" sbx-clau)"
"$session_state" sbx-missing >/dev/null 2>&1
check "exits zero for a session that does not exist" "0" "$?"

echo
echo "claude-state hook: registered on both layers"
state_events="Notification PostToolUse PreToolUse SessionEnd Stop UserPromptSubmit"
session_start='[{"hooks":[{"type":"command","command":"/Users/nickmather/.local/bin/session-context"}]}]'
guard_tmux='{"matcher":"Bash","hooks":[{"type":"command","command":"/Users/nickmather/.local/bin/guard-tmux"}]}'
for settings in home/.claude/settings.json home-work/.claude/settings.json; do
	file="$DEV_ENV_ROOT/$settings"
	check "$settings registers the hook for every state event" "$state_events" \
		"$(jq -r '.hooks | to_entries[] | select(any(.value[].hooks[]; .command | endswith("/.claude/hooks/claude-state"))) | .key' "$file" | sort | paste -sd' ' -)"
	check "$settings keeps the SessionStart hook" "$session_start" "$(jq -c '.hooks.SessionStart' "$file")"
	check "$settings keeps the guard-tmux hook" "true" "$(jq --argjson g "$guard_tmux" '.hooks.PreToolUse | index($g) != null' "$file")"
done

echo
echo "dev-env deploys the hook and the session-state command on both layers"
for layer in --personal --work; do
	dry=$(deploy_dry "$layer")
	check "$layer copies .claude/hooks" "1" "$(grep -c 'cp -rp ./hooks .*/.claude/./hooks$' <<<"$dry")"
	check "$layer copies .local/scripts" "1" "$(grep -c 'cp -rp ./scripts .*/.local/./scripts$' <<<"$dry")"
done
check "the hook is executable" "true" "$([[ -x $hook ]] && echo true)"
check "claude-session-state is executable" "true" "$([[ -x $session_state ]] && echo true)"

echo
echo "status bar: the session's state ahead of the plugin's right side"
tmux_conf="$DEV_ENV_ROOT/home/.config/tmux/tmux.conf"
mkdir -p "$HOME/.tmux/plugins/tpm" "$HOME/.local"
ln -s "$DEV_ENV_ROOT/home/.local/scripts" "$HOME/.local/scripts"
plugin_right=' #[fg=#78dce8]%H:%M #{?client_prefix,WAIT,TMUX} '
cat >"$HOME/.tmux/plugins/tpm/tpm" <<TPM
#!/usr/bin/env bash
tmux set-option -g status-right '$plugin_right'
TPM
chmod +x "$HOME/.tmux/plugins/tpm/tpm"

tmux source-file "$tmux_conf" 2>/dev/null
status_right=$(tmux show-options -gv status-right)
check "keeps the plugin's right side" "$plugin_right" "${status_right#*)}"
segment="${status_right%%)*})"
check "starts with a state segment" "true" "$([[ $segment == '#('*')' ]] && echo true)"

# What tmux runs for the segment in a given session: its command with formats expanded.
segment_for() {
	local command
	command=$(tmux display-message -p -t "=$1:" "${segment:2:${#segment}-3}")
	sh -c "$command"
}
set_state "$other_pane" working
check "the segment shows the current session's icon" "●" "$(segment_for sbx-claude)"
check "the segment is empty for a session without Claude" "" "$(segment_for sbx-claude-plain)"

rm -rf "$HOME/.tmux"
tmux set-option -g status-right "$plugin_right"
tmux source-file "$tmux_conf" 2>/dev/null
tmux source-file "$tmux_conf" 2>/dev/null
check "reloading without the plugin adds the segment once" "1" \
	"$(tmux show-options -gv status-right | grep -o 'claude-session-state' | wc -l | tr -d ' ')"

# --- end Claude state hook and status bar -------------------------------------

echo
echo "isolation"
check_real_tmux_untouched

summary
phase_2_status=$?
((phase_1_status == 0 && phase_2_status == 0))
