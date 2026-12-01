#!/usr/bin/env bash
# Phase 2 acceptance tests. Re-runs phase 1 first, from the caller's own
# environment, so its sandbox compares against the live tmux server and not
# this script's private one.

phase_1_status=0
"$(dirname "${BASH_SOURCE[0]}")/phase-1.sh" || phase_1_status=$?
echo

source "$(dirname "${BASH_SOURCE[0]}")/sandbox.sh"

check "phase 1 passes" "0" "$phase_1_status"

# --- Alias table and tmux-sessionizer --list ---------------------------------

work_scripts="$DEV_ENV_ROOT/home-work/.local/scripts"
sessionizer="$work_scripts/tmux-sessionizer"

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

# A signed copy of sleep named node, so tmux reports node as the pane's
# command and the sessionizer marks it as a dev server.
mkdir -p "$SANDBOX/devbin"
cp /bin/sleep "$SANDBOX/devbin/node"
codesign -s - -f "$SANDBOX/devbin/node" 2>/dev/null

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
tmux new-session -d -s tmrw-core-api -c "$HOME/tmrw/tmrw-core-api" "$SANDBOX/devbin/node 600"
sleep 1
tmux new-session -d -s tmrw-client--feat-login -c "$HOME/tmrw/tmrw-client--feat-login"
sleep 0.5

# fzf and wt-prune are faked, and tmux is wrapped so the sessionizer's calls
# are logged while still reaching the sandbox server.
mkdir -p "$SANDBOX/sessionizer-bin"
ln -s "$DEV_ENV_ROOT/tests/fake" "$SANDBOX/sessionizer-bin/fzf"
ln -s "$DEV_ENV_ROOT/tests/fake" "$SANDBOX/sessionizer-bin/wt-prune"
cat >"$SANDBOX/sessionizer-bin/tmux" <<EOF
#!/bin/bash
printf '%s\n' "\$*" >>"\$SANDBOX_LOGS/tmux.log"
unset TMUX
exec "$SANDBOX/bin/tmux" "\$@"
EOF
chmod +x "$SANDBOX/sessionizer-bin/tmux"
run_sessionizer() { PATH="$SANDBOX/sessionizer-bin:$PATH" "$sessionizer" "$@" </dev/null 2>/dev/null; }
reset_sessionizer() { rm -f "$SANDBOX_LOGS"/{tmux,fzf,wt-prune}.log; }

echo
echo "tmux-sessionizer --list"
reset_sessionizer
list=$(run_sessionizer --list)
check "exits zero" "0" "$?"
check "lists live sessions first, most recently active first, tagged by layer" \
	"[WORK] ATLAS/feat-login (tmrw-client)|● [WORK] CORE (tmrw-core-api)|[PERSONAL] my_app|[PERSONAL] dotfiles" \
	"$(head -4 <<<"$list" | paste -sd'|' -)"
check "then ~/tmrw" "$HOME/tmrw" "$(sed -n 5p <<<"$list")"
check "then directories without a session, aliased where the repo has an alias" \
	"$HOME/personal/notes|$HOME/tmrw/sbx-lib|ATLAS (tmrw-client)|ORACLE (tmrw-protocols)|ORACLE/nick-TMRW-9 (tmrw-protocols)|sbx-lib/feat-x" \
	"$(tail -n +6 <<<"$list" | LC_ALL=C sort | paste -sd'|' -)"
check "does not open fzf" "" "$(fake_calls fzf)"
# wt-prune would be forked into the background, so give it time to log.
sleep 0.5
check "does not start wt-prune" "0" "$(fake_calls wt-prune | wc -l | tr -d ' ')"
check "does not touch the wt-prune stamp" "false" "$([[ -e $HOME/.cache/wt-prune-last ]] && echo true || echo false)"

echo
echo "tmux-sessionizer: choosing a row"
reset_sessionizer
FAKE_FZF_OUT= run_sessionizer
check "exits zero when nothing is chosen" "0" "$?"
check "opens fzf once" "1" "$(fake_calls fzf | wc -l | tr -d ' ')"
wait_for 5 test -s "$SANDBOX_LOGS/wt-prune.log"
check "starts wt-prune when the stamp is old" "1" "$(fake_calls wt-prune | wc -l | tr -d ' ')"
check "touches nothing in tmux when nothing is chosen" "" \
	"$(fake_calls tmux | grep -E '^(new-session|attach-session|switch-client)')"

# Usage: choose <row> — leaves the session-changing tmux calls in $chosen.
choose() {
	reset_sessionizer
	FAKE_FZF_OUT="$1" run_sessionizer
	chosen=$(fake_calls tmux | grep -E '^(new-session|attach-session|switch-client)' | paste -sd'|' -)
}
for case in \
	"[WORK] ATLAS/feat-login (tmrw-client)|attach-session -t tmrw-client--feat-login" \
	"● [WORK] CORE (tmrw-core-api)|attach-session -t tmrw-core-api" \
	"[PERSONAL] my_app|attach-session -t my_app" \
	"ORACLE/nick-TMRW-9 (tmrw-protocols)|new-session -ds tmrw-protocols--nick-TMRW-9 -c $HOME/tmrw/tmrw-protocols--nick-TMRW-9|attach-session -t tmrw-protocols--nick-TMRW-9" \
	"ATLAS (tmrw-client)|new-session -ds tmrw-client -c $HOME/tmrw/tmrw-client|attach-session -t tmrw-client" \
	"sbx-lib/feat-x|new-session -ds sbx-lib--feat-x -c $HOME/tmrw/sbx-lib--feat-x|attach-session -t sbx-lib--feat-x" \
	"$HOME/personal/notes|new-session -ds notes -c $HOME/personal/notes|attach-session -t notes"; do
	row=${case%%|*}
	choose "$row"
	check "'$row' opens the right session" "${case#*|}" "$chosen"
done

TMUX=/fake/socket,1,0 choose "[PERSONAL] dotfiles"
check "switches the client instead when run inside tmux" "switch-client -t dotfiles" "$chosen"

echo
echo "dev-env deploys tmrw-aliases.sh on the work layer only"
deploy_dry() { (cd "$DEV_ENV_ROOT" && env -u CURRENT_LAYER -u DRY ./dev-env --dry "$1" 2>&1); }
check "--work copies it" "1" \
	"$(deploy_dry --work | grep -c 'cp -p home-work/.local/scripts/tmrw-aliases.sh .*/.local/scripts/tmrw-aliases.sh$')"
check "--personal does not" "0" "$(deploy_dry --personal | grep -c 'tmrw-aliases')"

# --- End alias table and tmux-sessionizer --list -----------------------------

echo
echo "isolation"
check_real_tmux_untouched

summary
