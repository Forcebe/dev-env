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

# --- Alias table and tmux-sessionizer --list ---------------------------------

work_scripts="$DEV_ENV_ROOT/home-work/.local/scripts"
# Laid out as dev-env deploys them, since the sessionizer finds its helpers
# beside itself rather than on PATH.
deployed_scripts="$SANDBOX/deployed-scripts"
mkdir -p "$deployed_scripts"
for script in "$work_scripts"/{tmux-sessionizer,tmrw-aliases.sh} "$DEV_ENV_ROOT/home/.local/scripts/claude-session-state"; do
	ln -s "$script" "$deployed_scripts/"
done
sessionizer="$deployed_scripts/tmux-sessionizer"

echo
echo "tmrw-aliases.sh: one table, read in both directions"
aliases_out=$(
	source "$work_scripts/tmrw-aliases.sh"
	for pair in tmrw-core-api:CORE tmrw-protocols:ORACLE tmrw-client:ATLAS tmrw-native:PULSE \
		tmrw-analytics:ANALYTICS tmrw-public:PUBLIC tmrw-cloud-infrastructure:INFRA nucleus:NUCLEUS \
		tmrw-auth0:AUTH tmrw-landing:LANDING tmrw-lume:LUME anonybot:ANONYBOT \
		biomarker-scores:SCORES claude-plugins:TMRW-CLAUDE tools-developer:DEVTOOLS; do
		repo=${pair%%:*} alias=${pair#*:}
		[[ "$(alias_name "$repo")" == "$alias" ]] || echo "alias_name $repo -> $(alias_name "$repo")"
		[[ "$(unalias_name "$alias")" == "$repo" ]] || echo "unalias_name $alias -> $(unalias_name "$alias")"
	done
)
check "every alias maps to its repo and back" "" "$aliases_out"
check "an unaliased repo passes through alias_name" "sbx-lib" \
	"$(source "$work_scripts/tmrw-aliases.sh" && alias_name sbx-lib)"
check "an unaliased name passes through unalias_name" "sbx-lib" \
	"$(source "$work_scripts/tmrw-aliases.sh" && unalias_name sbx-lib)"
check "the sessionizer holds no alias table of its own" "0" \
	"$(grep -cE '(alias_name|unalias_name)[[:space:]]*\(\)|tmrw-core-api|ATLAS\)' "$sessionizer")"

mkdir -p "$HOME/personal/dotfiles" "$HOME/personal/my.app" "$HOME/personal/notes"
for dir in tmrw-core-api tmrw-client tmrw-client--feat-login tmrw-protocols \
	tmrw-protocols--nick-TMRW-9 sbx-lib sbx-lib--feat-x; do
	mkdir -p "$HOME/tmrw/$dir"
done
# Created oldest first, a second apart, since session_activity has
# one-second resolution.
tmux new-session -d -s dotfiles -c "$HOME/personal/dotfiles"
sleep 1
tmux new-session -d -s my_app -c "$HOME/personal/my.app"
sleep 1
tmux new-session -d -s tmrw-core-api -c "$HOME/tmrw/tmrw-core-api"
sleep 1
tmux new-session -d -s tmrw-client--feat-login -c "$HOME/tmrw/tmrw-client--feat-login"
sleep 0.5

# wt-prune is faked, and tmux is wrapped so the sessionizer's calls are logged
# while still reaching the sandbox server. The fake fzf answers its Nth call
# with line N of fzf-answers and keeps what it was offered in fzf-offered-N.
mkdir -p "$SANDBOX/sessionizer-bin"
ln -s "$DEV_ENV_ROOT/tests/fake" "$SANDBOX/sessionizer-bin/wt-prune"
cat >"$SANDBOX/sessionizer-bin/fzf" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >>"$SANDBOX_LOGS/fzf.log"
n=$(wc -l <"$SANDBOX_LOGS/fzf.log" | tr -d ' ')
cat >"$SANDBOX_LOGS/fzf-offered-$n"
sed -n "${n}p" "$SANDBOX/state/fzf-answers" 2>/dev/null
EOF
chmod +x "$SANDBOX/sessionizer-bin/fzf"
cat >"$SANDBOX/sessionizer-bin/tmux" <<EOF
#!/bin/bash
printf '%s\n' "\$*" >>"\$SANDBOX_LOGS/tmux.log"
unset TMUX
exec "$SANDBOX/bin/tmux" "\$@"
EOF
chmod +x "$SANDBOX/sessionizer-bin/tmux"
run_sessionizer() { PATH="$SANDBOX/sessionizer-bin:$PATH" "$sessionizer" "$@" </dev/null 2>/dev/null; }
reset_sessionizer() { rm -f "$SANDBOX_LOGS"/{tmux,fzf,wt-prune}.log "$SANDBOX_LOGS"/fzf-offered-*; }

echo
echo "tmux-sessionizer --list"
reset_sessionizer
list=$(run_sessionizer --list)
check "exits zero" "0" "$?"
# Changed by the redesign: no directory rows, a blank icon slot on each
# session, the "+ New" entries last.
check "lists live sessions, most recently active first, tagged by layer, then the + New entries" \
	"  [WORK] ATLAS/feat-login (tmrw-client)|  [WORK] CORE (tmrw-core-api)|  [PERSONAL] my_app|  [PERSONAL] dotfiles|+ New PERSONAL|+ New TMRW" \
	"$(paste -sd'|' - <<<"$list")"
check "does not open fzf" "" "$(fake_calls fzf)"
# wt-prune would be forked into the background, so give it time to log.
sleep 0.5
check "does not start wt-prune" "0" "$(fake_calls wt-prune | wc -l | tr -d ' ')"
check "does not touch the wt-prune stamp" "false" "$([[ -e $HOME/.cache/wt-prune-last ]] && echo true || echo false)"

echo
echo "tmux-sessionizer: choosing a row"
reset_sessionizer
rm -f "$SANDBOX/state/fzf-answers"
run_sessionizer
check "exits zero when nothing is chosen" "0" "$?"
check "opens fzf once" "1" "$(fake_calls fzf | wc -l | tr -d ' ')"
check "offers fzf the --list rows" "$list" "$(cat "$SANDBOX_LOGS/fzf-offered-1")"
wait_for 5 test -s "$SANDBOX_LOGS/wt-prune.log"
check "starts wt-prune when the stamp is old" "1" "$(fake_calls wt-prune | wc -l | tr -d ' ')"
check "touches nothing in tmux when nothing is chosen" "" \
	"$(fake_calls tmux | grep -E '^(new-session|attach-session|switch-client)')"
reset_sessionizer
run_sessionizer
sleep 0.5
check "does not start wt-prune again within the hour" "0" "$(fake_calls wt-prune | wc -l | tr -d ' ')"

# Usage: choose <answer>... — one answer per fzf call. Leaves the
# session-changing tmux calls in $chosen.
choose() {
	reset_sessionizer
	printf '%s\n' "$@" >"$SANDBOX/state/fzf-answers"
	run_sessionizer
	chosen=$(fake_calls tmux | grep -E '^(new-session|attach-session|switch-client)' | paste -sd'|' -)
}
for case in \
	"  [WORK] ATLAS/feat-login (tmrw-client)|attach-session -t tmrw-client--feat-login" \
	"  [WORK] CORE (tmrw-core-api)|attach-session -t tmrw-core-api" \
	"  [PERSONAL] my_app|attach-session -t my_app"; do
	row=${case%%|*}
	choose "$row"
	check "'$row' opens the right session" "${case#*|}" "$chosen"
done

TMUX=/fake/socket,1,0 choose "  [PERSONAL] dotfiles"
check "switches the client instead when run inside tmux" "switch-client -t dotfiles" "$chosen"

echo
echo "dev-env deploys tmrw-aliases.sh on the work layer only"
check "--work copies it" "1" \
	"$(deploy_dry --work | grep -c 'cp -p home-work/.local/scripts/tmrw-aliases.sh .*/.local/scripts/tmrw-aliases.sh$')"
check "--personal does not" "0" "$(deploy_dry --personal | grep -c 'tmrw-aliases')"

# --- End alias table and tmux-sessionizer --list -----------------------------

# --- Sessionizer redesign: state icons and the + New lists --------------------

pane_of() { tmux list-panes -t "=$1:" -F '#{pane_id}' | head -1; }
tmux split-window -t "=tmrw-core-api:"
tmux set-option -p -t "$(pane_of tmrw-core-api)" @claude_state idle
tmux set-option -p -t "$(tmux list-panes -t "=tmrw-core-api:" -F '#{pane_id}' | tail -1)" @claude_state working
tmux set-option -p -t "$(pane_of my_app)" @claude_state waiting
tmux set-option -p -t "$(pane_of tmrw-client--feat-login)" @claude_state idle

echo
echo "tmux-sessionizer --list: each session's Claude state"
list=$(run_sessionizer --list)
check "shows ○ idle, ● working (the most urgent pane), ◆ waiting, and a blank where Claude never ran" \
	"○ [WORK] ATLAS/feat-login (tmrw-client)|● [WORK] CORE (tmrw-core-api)|◆ [PERSONAL] my_app|  [PERSONAL] dotfiles|+ New PERSONAL|+ New TMRW" \
	"$(paste -sd'|' - <<<"$list")"
check "lists no directory without a session" "" "$(grep -E "^($HOME|ATLAS|ORACLE|sbx-lib)" <<<"$list")"

for case in \
	"● [WORK] CORE (tmrw-core-api)|attach-session -t tmrw-core-api" \
	"◆ [PERSONAL] my_app|attach-session -t my_app" \
	"○ [WORK] ATLAS/feat-login (tmrw-client)|attach-session -t tmrw-client--feat-login"; do
	row=${case%%|*}
	choose "$row"
	check "'$row' opens the right session" "${case#*|}" "$chosen"
done

echo
echo "tmux-sessionizer: + New PERSONAL"
choose "+ New PERSONAL"
check "opens a second fzf" "2" "$(fake_calls fzf | wc -l | tr -d ' ')"
check "offers only ~/personal directories without a session" "$HOME/personal/notes" \
	"$(cat "$SANDBOX_LOGS/fzf-offered-2")"
check "changes no session when the second fzf is cancelled" "" "$chosen"
choose "+ New PERSONAL" "$HOME/personal/notes"
check "starts a session for the chosen directory" \
	"new-session -ds notes -c $HOME/personal/notes|attach-session -t notes" "$chosen"
mkdir -p "$HOME/personal/notes (old)" "$HOME/personal/scratch"
TMUX=/fake/socket,1,0 choose "+ New PERSONAL" "$HOME/personal/notes (old)"
check "keeps a directory name that looks like an alias label" \
	"new-session -ds notes_(old) -c $HOME/personal/notes (old)|switch-client -t notes_(old)" "$chosen"
TMUX=/fake/socket,1,0 choose "+ New PERSONAL" "$HOME/personal/scratch"
check "switches the client to a new session when run inside tmux" \
	"new-session -ds scratch -c $HOME/personal/scratch|switch-client -t scratch" "$chosen"

echo
echo "tmux-sessionizer: + New TMRW"
choose "+ New TMRW"
check "offers ~/tmrw and its directories without a session, aliased where the repo has an alias" \
	"$HOME/tmrw|$HOME/tmrw/sbx-lib|ATLAS (tmrw-client)|ORACLE (tmrw-protocols)|ORACLE/nick-TMRW-9 (tmrw-protocols)|sbx-lib/feat-x" \
	"$(LC_ALL=C sort "$SANDBOX_LOGS/fzf-offered-2" | paste -sd'|' -)"
for case in \
	"ORACLE/nick-TMRW-9 (tmrw-protocols)|new-session -ds tmrw-protocols--nick-TMRW-9 -c $HOME/tmrw/tmrw-protocols--nick-TMRW-9|attach-session -t tmrw-protocols--nick-TMRW-9" \
	"ATLAS (tmrw-client)|new-session -ds tmrw-client -c $HOME/tmrw/tmrw-client|attach-session -t tmrw-client" \
	"sbx-lib/feat-x|new-session -ds sbx-lib--feat-x -c $HOME/tmrw/sbx-lib--feat-x|attach-session -t sbx-lib--feat-x" \
	"$HOME/tmrw|new-session -ds tmrw -c $HOME/tmrw|attach-session -t tmrw"; do
	row=${case%%|*}
	choose "+ New TMRW" "$row"
	check "'$row' starts the right session" "${case#*|}" "$chosen"
done
check "a started session leaves the + New TMRW list" "$HOME/tmrw/sbx-lib|ORACLE (tmrw-protocols)" \
	"$(choose "+ New TMRW"; LC_ALL=C sort "$SANDBOX_LOGS/fzf-offered-2" | paste -sd'|' -)"
check "and joins the session list as [WORK]" "  [WORK] sbx-lib/feat-x" \
	"$(run_sessionizer --list | grep -F 'sbx-lib/feat-x')"

echo
echo "tmux-sessionizer: no dev-server dot"
check "no row is marked unless Claude has a state there" "" \
	"$(run_sessionizer --list | grep -vE '^(\+ New|[○●◆] \[(WORK|PERSONAL)\] (CORE|ATLAS/feat-login|my_app)|  \[(WORK|PERSONAL)\] )')"

# --- End sessionizer redesign -------------------------------------------------

# --- Claude state hook and status bar -----------------------------------------

hook="$DEV_ENV_ROOT/home/.local/scripts/claude-state"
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
	"PostToolUse|idle|working" \
	"PostToolBatch|waiting|working" \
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

set_state "$pane" idle
fire "$pane" "$(event PreToolUse ',"tool_name":"ExitPlanMode","tool_input":{}')"
check "asking to approve a plan sets waiting" "waiting" "$(pane_state "$pane")"

set_state "$pane" working
# The nested copy comes first, so a regex that matched escaped quotes would find it.
fire "$pane" '{"tool_input":{"command":"echo \"tool_name\":\"AskUserQuestion\""},"tool_name":"Bash","hook_event_name":"PreToolUse"}'
check "a tool whose input mentions AskUserQuestion sets working" "working" "$(pane_state "$pane")"
fire "$pane" '{"hook_event_name":"PreToolUse","tool_input":{"tool_name":"AskUserQuestion"},"tool_name":"mcp__sbx__ask"}'
check "a tool whose input has a tool_name key of AskUserQuestion sets working" "working" "$(pane_state "$pane")"
fire "$pane" '{"tool_input":{"hook_event_name":"Stop"},"hook_event_name":"PreToolUse","tool_name":"Read"}'
check "a hook_event_name inside tool_input is not the event" "working" "$(pane_state "$pane")"

echo
echo "claude-state hook: a parallel tool finishing does not hide a prompt"
set_state "$pane" waiting
fire "$pane" "$(event PostToolUse ',"tool_name":"Read"')"
check "PostToolUse leaves waiting alone" "waiting" "$(pane_state "$pane")"
check "PostToolUse exits zero while waiting" "0" "$status"
check "PostToolUse writes nothing while waiting" "" "$out"
check "PostToolUse while waiting leaves other panes alone" "" "$(pane_state "$other_pane")"
set_state "$other_pane" waiting
fire "$pane" "$(event PostToolUse ',"tool_name":"Read"')"
check "another pane's waiting does not hold this pane's state" "waiting" "$(pane_state "$pane")"
set_state "$pane" idle
fire "$pane" "$(event PostToolUse ',"tool_name":"Read"')"
check "while this pane is not waiting, PostToolUse sets working" "working" "$(pane_state "$pane")"
tmux set-option -p -u -t "$other_pane" @claude_state
set_state "$pane" waiting
fire "$pane" "$(event PostToolBatch ',"tool_calls":[]')"
check "the batch finishing returns waiting to working" "working" "$(pane_state "$pane")"

set_state "$pane" idle
fire "$pane" "$(event Notification ',"notification_type":"idle_prompt","message":"Claude is waiting for your input"')"
check "the idle reminder leaves an idle session idle" "idle" "$(pane_state "$pane")"
for type in permission_prompt elicitation_dialog elicitation_url_dialog; do
	set_state "$pane" working
	fire "$pane" "$(event Notification ",\"notification_type\":\"$type\",\"message\":\"m\"")"
	check "a $type notification sets waiting" "waiting" "$(pane_state "$pane")"
done
for type in auth_success elicitation_complete agent_needs_input agent_completed plugin_notification ""; do
	set_state "$pane" working
	fire "$pane" "$(event Notification ",\"notification_type\":\"$type\",\"message\":\"m\"")"
	check "a '$type' notification leaves working alone" "working" "$(pane_state "$pane")"
	check "a '$type' notification exits zero" "0" "$status"
done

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
rm -f "$SANDBOX_LOGS/tmux.log"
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
state_events="Notification PostToolBatch PostToolUse PreToolUse SessionEnd Stop UserPromptSubmit"
session_start='[{"hooks":[{"type":"command","command":"/Users/nickmather/.local/bin/session-context"}]}]'
guard_tmux='{"matcher":"Bash","hooks":[{"type":"command","command":"/Users/nickmather/.local/bin/guard-tmux"}]}'
for settings in home/.claude/settings.json home-work/.claude/settings.json; do
	file="$DEV_ENV_ROOT/$settings"
	check "$settings registers the hook for every state event" "$state_events" \
		"$(jq -r '.hooks | to_entries[] | select(any(.value[].hooks[]; .command == "/Users/nickmather/.local/scripts/claude-state")) | .key' "$file" | sort | paste -sd' ' -)"
	check "$settings keeps the SessionStart hook" "$session_start" "$(jq -c '.hooks.SessionStart' "$file")"
	check "$settings keeps the guard-tmux hook" "true" "$(jq --argjson g "$guard_tmux" '.hooks.PreToolUse | index($g) != null' "$file")"
done

echo
echo "dev-env deploys the hook and the session-state command on both layers"
for layer in --personal --work; do
	dry=$(deploy_dry "$layer")
	check "$layer leaves ~/.claude/hooks alone" "" "$(grep -E '/\.claude/(\./)?hooks' <<<"$dry")"
	check "$layer copies .local/scripts" "1" "$(grep -c 'cp -rp ./scripts .*/.local/./scripts$' <<<"$dry")"
done
check "the hook is executable" "true" "$([[ -x $hook ]] && echo true)"
check "claude-session-state is executable" "true" "$([[ -x $session_state ]] && echo true)"

echo
echo "status bar: an alert for other sessions waiting, ahead of the plugin's right side"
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
check "tpm installs plugins outside the ~/.config/tmux that dev-env replaces" \
	"TMUX_PLUGIN_MANAGER_PATH=~/.tmux/plugins/" "$(tmux show-environment -g TMUX_PLUGIN_MANAGER_PATH)"
check "keeps the plugin's right side" "$plugin_right" "${status_right#*)}"
segment="${status_right%%)*})"
check "starts with a state segment" "true" "$([[ $segment == '#('*')' ]] && echo true)"

# What tmux runs for the segment in a given session: its command with formats expanded.
segment_for() {
	local command
	command=$(tmux display-message -p -t "=$1:" "${segment:2:${#segment}-3}")
	sh -c "$command"
}
clear_states
check "the alert is empty when nothing is waiting" "" "$(segment_for sbx-claude)"
set_state "$other_pane" working
check "a working session raises no alert" "" "$(segment_for sbx-claude-plain)"
set_state "$other_pane" waiting
check "another session waiting raises the alert" "◆ 1 " "$(segment_for sbx-claude-plain)"
check "the current session waiting raises no alert" "" "$(segment_for sbx-claude)"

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
