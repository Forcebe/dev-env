#!/usr/bin/env bash
# Phase 1 acceptance tests: lighter agent worktrees and env failures that
# can't be ignored. Later phases re-run this script.

source "$(dirname "${BASH_SOURCE[0]}")/sandbox.sh"

session_exists() { tmux has-session -t "=$1" 2>/dev/null; }
pane_text() { tmux capture-pane -J -p -t "$1"; }
npm_ran() { [[ "$(fake_calls npm | wc -l | tr -d ' ')" -ge "$1" ]]; }

echo "wt-add: env:pull repo with a multi-window layout"
api=$(make_repo sbx-api env-pull)
cp -p "$DEV_ENV_ROOT/tmrw/tmrw-core-api.ready-tmux" "$api/.ready-tmux"
echo "SECRET=from-main" >"$api/.env.local"
(cd "$api" && wt-add --no-attach nick/tmrw-101-ingest >/dev/null 2>&1)
check "exits zero" "0" "$?"
wt="$HOME/tmrw/sbx-api--nick-TMRW-101"
check "names the worktree <repo>--<prefix>-<ticket>" "true" "$([[ -d $wt ]] && echo true)"
check "checks out the branch there" "nick/tmrw-101-ingest" "$(git -C "$wt" branch --show-current)"
check "creates a session named after the worktree" "true" "$(session_exists sbx-api--nick-TMRW-101 && echo true)"
check "does not copy .env.local" "false" "$([[ -e $wt/.env.local ]] && echo true || echo false)"
run_window=$(tmux list-windows -t "=sbx-api--nick-TMRW-101" -F '#{window_name}' | tail -1)
check "the layout's run window is last" "core-run" "$run_window"
wait_for 5 npm_ran 3
check "runs install, env:pull, then db:local:setup" \
	"install|run env:pull|run db:local:setup" "$(fake_calls npm | paste -sd'|' -)"
check "types the setup command into the run window" "1" \
	"$(pane_text "=sbx-api--nick-TMRW-101:core-run" | grep -c '[$] npm install && npm run env:pull && npm run db:local:setup$')"
wait_for 5 test -s "$SANDBOX_LOGS/claude.log"
check "starts claude in the layout" "--permission-mode auto" "$(fake_calls claude)"

echo
echo "wt-add: npm repo with the default single-window layout"
rm -f "$SANDBOX_LOGS/npm.log" "$SANDBOX_LOGS/claude.log"
web=$(make_repo sbx-web npm)
printf 'PORT=3000\nSECRET=from-main\n' >"$web/.env.local"
(cd "$web" && wt-add --no-attach feat/login-page >/dev/null 2>&1)
check "exits zero" "0" "$?"
wt="$HOME/tmrw/sbx-web--login-page"
check "strips the conventional prefix from the name" "true" "$([[ -d $wt ]] && echo true)"
check "creates a session" "true" "$(session_exists sbx-web--login-page && echo true)"
check "copies .env.local from the main checkout" "$(cat "$web/.env.local")" "$(cat "$wt/.env.local" 2>/dev/null)"
wait_for 5 npm_ran 1
check "runs npm install only" "install" "$(fake_calls npm)"
check "types it into the spare shell pane" "1" \
	"$(pane_text "=sbx-web--login-page:0.1" | grep -c '[$] npm install$')"
check "keeps it out of the claude pane" "0" "$(pane_text "=sbx-web--login-page:0.2" | grep -c 'npm install')"

echo
echo "wt-add: repo without a package.json"
rm -f "$SANDBOX_LOGS/npm.log" "$SANDBOX_LOGS/claude.log"
docs=$(make_repo sbx-docs plain)
(cd "$docs" && wt-add --no-attach nick/notes >/dev/null 2>&1)
check "exits zero" "0" "$?"
check "keeps a non-conventional leading segment" "true" "$([[ -d $HOME/tmrw/sbx-docs--nick-notes ]] && echo true)"
check "creates a session" "true" "$(session_exists sbx-docs--nick-notes && echo true)"
sleep 0.5
check "runs no setup" "" "$(fake_calls npm)"

check "wt-add called none of aws, gh and osascript" "" "$(fake_calls aws; fake_calls gh; fake_calls osascript)"

aws_ensure="$DEV_ENV_ROOT/home-work/.local/scripts/aws-ensure"
expired_message="AWS credentials expired and login was skipped or timed out — run aws-ensure"
sts="sts get-caller-identity --profile tmrw"
login="sso login --profile tmrw"
profiles="configure list-profiles"
reset_aws() {
	rm -f "$SANDBOX_LOGS/aws.log" "$SANDBOX_LOGS/osascript.log"
	aws_creds "$1"
}
# Runs aws-ensure with no terminal and fast polling, leaving its stderr in $err.
ensure_headless() {
	AWS_ENSURE_POLL_TIMEOUT=${poll_timeout:-2} AWS_ENSURE_POLL_INTERVAL=0.1 \
		"$aws_ensure" "$@" </dev/null >/dev/null 2>"$SANDBOX/err"
	local status=$?
	err=$(cat "$SANDBOX/err")
	return $status
}
dialog() { fake_calls osascript; }
login_count() { fake_calls aws | grep -cx "$login"; }
sts_count() { fake_calls aws | grep -cx "$sts"; }

echo
echo "aws-ensure: valid credentials"
reset_aws valid
ensure_headless sbx-api--nick-TMRW-101
check "exits zero" "0" "$?"
check "checks the tmrw profile once and does nothing else" "$sts" "$(fake_calls aws)"
check "shows no dialog" "" "$(dialog)"

echo
echo "aws-ensure: expired credentials in a terminal"
reset_aws expired
script -q /dev/null "$aws_ensure" sbx-api--nick-TMRW-101 </dev/null >/dev/null 2>&1
check "exits zero once the login succeeds" "0" "$?"
check "checks, confirms the profile exists, logs in, then checks again" "$sts|$profiles|$login|$sts" "$(fake_calls aws | paste -sd'|' -)"
check "shows no dialog" "" "$(dialog)"

reset_aws expired
FAKE_AWS_LOGIN=fails script -q /dev/null "$aws_ensure" </dev/null >/dev/null 2>&1
check "exits non-zero when the login fails" "1" "$?"

echo
echo "aws-ensure: expired credentials with no terminal, Log in"
reset_aws expired
FAKE_OSASCRIPT_OUT="button returned:Log in, gave up:false" FAKE_AWS_LOGIN_DELAY=0.5 \
	ensure_headless sbx-api--nick-TMRW-101
check "exits zero once the credentials become valid" "0" "$?"
check "the dialog names the context" "1" "$(dialog | grep -c 'display dialog "AWS session expired — needed by sbx-api--nick-TMRW-101"')"
check "the dialog offers Skip and Log in" "1" "$(dialog | grep -c 'buttons {"Skip", "Log in"}')"
check "the dialog defaults to Log in" "1" "$(dialog | grep -c 'default button "Log in"')"
check "the dialog gives up after 120 seconds" "1" "$(dialog | grep -c 'giving up after 120$')"
check "starts one login" "1" "$(login_count)"
check "polls the credentials while the login runs" "true" "$( (($(sts_count) > 2)) && echo true)"

echo
echo "aws-ensure: expired credentials with no terminal, login never completes"
reset_aws expired
started=$SECONDS
poll_timeout=1 FAKE_OSASCRIPT_OUT="button returned:Log in, gave up:false" FAKE_AWS_LOGIN_DELAY=3 \
	ensure_headless sbx-api--nick-TMRW-101
check "exits non-zero" "1" "$?"
check "stops polling at the overridden limit" "true" "$( ((SECONDS - started < 3)) && echo true)"
check "prints the expired message" "$expired_message" "$err"
sleep 3
check "stops the background login" "expired" "$(cat "$SANDBOX/state/aws-creds")"

echo
echo "aws-ensure: expired credentials with no terminal, login fails"
reset_aws expired
started=$SECONDS
poll_timeout=5 FAKE_OSASCRIPT_OUT="button returned:Log in, gave up:false" FAKE_AWS_LOGIN=fails \
	ensure_headless sbx-api--nick-TMRW-101
check "exits non-zero" "1" "$?"
check "stops polling as soon as the login exits" "true" "$( ((SECONDS - started < 3)) && echo true)"
check "says the login failed" "aws sso login exited without producing valid credentials — run aws-ensure" "$err"

for case in "Skip|button returned:Skip, gave up:false|0" \
	"a timed-out dialog|button returned:, gave up:true|0" \
	"a dismissed dialog||1"; do
	IFS='|' read -r label out status <<<"$case"
	echo
	echo "aws-ensure: expired credentials with no terminal, $label"
	reset_aws expired
	FAKE_OSASCRIPT_OUT="$out" FAKE_OSASCRIPT_EXIT="$status" ensure_headless sbx-api--nick-TMRW-101
	check "exits non-zero" "1" "$?"
	check "prints the expired message" "$expired_message" "$err"
	check "does not log in" "0" "$(login_count)"
done

echo
echo "aws-ensure: dialog text"
reset_aws expired
FAKE_OSASCRIPT_OUT="button returned:Skip, gave up:false" ensure_headless
check "leaves out 'needed by' with no context" "1" "$(dialog | grep -c 'display dialog "AWS session expired" buttons')"
reset_aws expired
FAKE_OSASCRIPT_OUT="button returned:Skip, gave up:false" ensure_headless 'say "hi" \ bye'
check "escapes quotes and backslashes in the context" "1" \
	"$(dialog | grep -cF 'needed by say \"hi\" \\ bye" buttons')"

not_configured="AWS profile tmrw is not configured — run ./run --work aws"

echo
echo "aws-ensure: expired credentials and no tmrw profile"
reset_aws expired
FAKE_AWS_PROFILES=default ensure_headless sbx-api--nick-TMRW-101
check "exits non-zero" "1" "$?"
check "says the profile is not configured" "$not_configured" "$err"
check "shows no dialog" "" "$(dialog)"
check "does not log in" "0" "$(login_count)"
reset_aws expired
FAKE_AWS_PROFILES= script -q /dev/null "$aws_ensure" </dev/null >"$SANDBOX/out" 2>&1
check "exits non-zero in a terminal too" "1" "$?"
check "does not log in from a terminal" "0" "$(login_count)"
check "says so in a terminal" "1" "$(grep -c "$not_configured" "$SANDBOX/out")"

echo
echo "aws-ensure: no aws CLI"
mkdir -p "$SANDBOX/bin-no-aws"
for f in "$SANDBOX"/bin/*; do
	[[ "$(basename "$f")" == aws ]] || ln -s "$(readlink "$f")" "$SANDBOX/bin-no-aws/$(basename "$f")"
done
reset_aws expired
PATH="$SANDBOX/bin-no-aws:/usr/bin:/bin" ensure_headless sbx-api--nick-TMRW-101
check "exits non-zero" "1" "$?"
check "says the aws CLI is not installed" "The aws CLI is not installed — run ./run --work aws" "$err"
check "shows no dialog" "" "$(dialog)"

echo
echo "dev-env deploys aws-ensure on the work layer only"
deploy_dry() { (cd "$DEV_ENV_ROOT" && env -u CURRENT_LAYER -u DRY ./dev-env --dry "$1" 2>&1); }
check "--work copies it" "1" "$(deploy_dry --work | grep -c 'cp -p home-work/.local/scripts/aws-ensure .*/.local/scripts/aws-ensure$')"
check "--personal does not" "0" "$(deploy_dry --personal | grep -c 'aws-ensure')"

# aws-ensure is deployed only on the work layer, so wt-add sees it only when a
# test opts in with this PATH.
work_path="$SANDBOX/work-bin:$PATH"
mkdir -p "$SANDBOX/work-bin"
ln -s "$aws_ensure" "$SANDBOX/work-bin/aws-ensure"
reset_wt_add() { rm -f "$SANDBOX_LOGS"/{npm,aws,osascript,claude}.log; }
sessions() { tmux list-sessions -F '#{session_name}' 2>/dev/null | sort; }
is_worktree() { git -C "$api" worktree list --porcelain | grep -qx "worktree $1" && echo true; }
# Runs wt-add from a repo with no terminal, leaving stdout in $out and stderr in $err.
wt_add_in() {
    local repo="$1"
    shift
    (cd "$repo" && wt-add "$@") </dev/null >"$SANDBOX/out" 2>"$SANDBOX/err"
    local status=$?
    out=$(cat "$SANDBOX/out")
    err=$(cat "$SANDBOX/err")
    return $status
}

echo
echo "wt-add --headless: env:pull repo with valid AWS credentials"
reset_wt_add
aws_creds valid
before=$(sessions)
PATH="$work_path" FAKE_NPM_OUT="npm output" wt_add_in "$api" --headless nick/tmrw-201-headless
check "exits zero" "0" "$?"
wt="$HOME/tmrw/sbx-api--nick-TMRW-201"
check "names the worktree as the default mode does" "nick/tmrw-201-headless" "$(git -C "$wt" branch --show-current 2>/dev/null)"
check "creates no tmux session" "$before" "$(sessions)"
check "does not start claude" "" "$(fake_calls claude)"
check "checks AWS credentials before setup" "$sts" "$(fake_calls aws)"
check "runs install, env:pull, then db:local:setup in the foreground" \
    "install|run env:pull|run db:local:setup" "$(fake_calls npm | paste -sd'|' -)"
check "shows setup's output" "3" "$(grep -c '^npm output$' <<<"$out")"

echo
echo "wt-add --headless: stacked on a base ref"
reset_wt_add
git -C "$web" switch --quiet -c nick/parent
git -C "$web" commit --quiet --allow-empty -m "parent work"
parent_sha=$(git -C "$web" rev-parse HEAD)
git -C "$web" switch --quiet main
before=$(sessions)
PATH="$work_path" wt_add_in "$web" --headless nick/child nick/parent
check "exits zero" "0" "$?"
wt="$HOME/tmrw/sbx-web--nick-child"
check "branches from the base ref" "$parent_sha" "$(git -C "$wt" rev-parse HEAD 2>/dev/null)"
check "copies .env.local from the main checkout" "$(cat "$web/.env.local")" "$(cat "$wt/.env.local" 2>/dev/null)"
check "runs npm install only" "install" "$(fake_calls npm)"
check "does not call aws-ensure without env:pull" "" "$(fake_calls aws)"
check "creates no tmux session" "$before" "$(sessions)"

echo
echo "wt-add --headless: setup fails"
reset_wt_add
FAKE_NPM_EXIT=3 wt_add_in "$api" --headless nick/tmrw-202-broken
check "exits with setup's status" "3" "$?"
check "keeps the worktree" "true" "$(is_worktree "$HOME/tmrw/sbx-api--nick-TMRW-202")"
check "says setup failed and where the worktree is" "1" \
    "$(grep -c "setup exited with status 3. The worktree remains at $HOME/tmrw/sbx-api--nick-TMRW-202" <<<"$err")"
check "stops at the first failing step" "install" "$(fake_calls npm)"

echo
echo "wt-add --headless: repo without a package.json"
reset_wt_add
before=$(sessions)
PATH="$work_path" wt_add_in "$docs" --headless nick/more-notes
check "exits zero" "0" "$?"
check "creates the worktree" "true" "$([[ -d $HOME/tmrw/sbx-docs--nick-more-notes ]] && echo true)"
check "runs no setup and calls no aws" "" "$(fake_calls npm; fake_calls aws)"
check "creates no tmux session" "$before" "$(sessions)"

echo
echo "wt-add --headless: env:pull repo without aws-ensure installed"
reset_wt_add
wt_add_in "$api" --headless nick/tmrw-203-personal
check "exits zero" "0" "$?"
check "calls no aws" "" "$(fake_calls aws)"
check "still runs setup" "install|run env:pull|run db:local:setup" "$(fake_calls npm | paste -sd'|' -)"

echo
echo "wt-add --headless: aws-ensure fails"
reset_wt_add
aws_creds expired
PATH="$work_path" FAKE_OSASCRIPT_OUT="button returned:Skip, gave up:false" \
    wt_add_in "$api" --headless nick/tmrw-204-no-aws
check "exits non-zero" "1" "$?"
check "keeps the worktree" "true" "$(is_worktree "$HOME/tmrw/sbx-api--nick-TMRW-204")"
check "names the worktree in the dialog" "1" "$(dialog | grep -c 'needed by sbx-api--nick-TMRW-204"')"
check "runs no setup" "" "$(fake_calls npm)"
check "passes on aws-ensure's message" "1" "$(grep -c "$expired_message" <<<"$err")"
check "says how to finish setup after logging in" "1" \
    "$(grep -c "run: cd $HOME/tmrw/sbx-api--nick-TMRW-204 && aws-ensure && npm install" <<<"$err")"

echo
echo "wt-add (default mode): aws-ensure fails"
reset_wt_add
aws_creds expired
before=$(sessions)
PATH="$work_path" FAKE_OSASCRIPT_OUT="button returned:Skip, gave up:false" \
    wt_add_in "$api" --no-attach nick/tmrw-205-no-aws
check "exits non-zero" "1" "$?"
check "keeps the worktree" "true" "$(is_worktree "$HOME/tmrw/sbx-api--nick-TMRW-205")"
check "creates no session, so nothing is typed into a run window" "$before" "$(sessions)"
sleep 0.5
check "runs no setup" "" "$(fake_calls npm)"

echo
echo "wt-add (default mode): aws-ensure passes"
reset_wt_add
aws_creds valid
PATH="$work_path" wt_add_in "$api" --no-attach nick/tmrw-206-ok
check "exits zero" "0" "$?"
check "checks AWS credentials" "$sts" "$(fake_calls aws)"
check "creates the session" "true" "$(session_exists sbx-api--nick-TMRW-206 && echo true)"
wait_for 5 npm_ran 3
check "runs setup in the run window" "install|run env:pull|run db:local:setup" "$(fake_calls npm | paste -sd'|' -)"

echo
echo "wt-add --headless: usage and completion"
check "usage lists --headless" "true" "$( (wt-add --help 2>&1 || true) | grep -q -- '^  --headless' && echo true)"
check "zsh completion lists --headless" "1" "$(sed -n '/^_wt_add()/,/^}/p' "$DEV_ENV_ROOT/home/.zshrc" | grep -c -- '--headless\[')"

echo
echo "dev-env deploys ~/tmrw/CLAUDE.md on the work layer only"
check "--work copies it" "1" "$(deploy_dry --work | grep -c 'cp -p tmrw/CLAUDE.md .*/tmrw/CLAUDE.md$')"
check "--personal does not" "0" "$(deploy_dry --personal | grep -c 'tmrw/CLAUDE.md')"

echo
echo "dev-env --dry leaves repos' .git/info/exclude alone"
git init --quiet "$HOME/tmrw/tmrw-client"
exclude="$HOME/tmrw/tmrw-client/.git/info/exclude"
exclude_before=$(cat "$exclude")
check "--work reports the change" "1" "$(deploy_dry --work | grep -c "Adding .ready-tmux to tmrw-client's .git/info/exclude")"
check "--work does not make it" "$exclude_before" "$(cat "$exclude")"

echo
echo "wt-add --headless: worktree with an .nvmrc"
node=$(make_repo sbx-node npm)
echo 20 >"$node/.nvmrc"
git -C "$node" add .nvmrc
git -C "$node" commit --quiet -m "pin node"
git -C "$node" push --quiet origin main 2>/dev/null
mkdir -p "$HOME/.nvm"
# The npm output proves setup ran in the shell nvm switched.
cat >"$HOME/.nvm/nvm.sh" <<'NVM'
nvm() {
	printf '%s\n' "$*" >>"$SANDBOX_LOGS/nvm.log"
	[[ "${FAKE_NVM_EXIT:-0}" == 0 ]] || return "$FAKE_NVM_EXIT"
	export FAKE_NPM_OUT="node from .nvmrc"
}
NVM
reset_wt_add
rm -f "$SANDBOX_LOGS/nvm.log"
wt_add_in "$node" --headless nick/nvm-ok
check "exits zero" "0" "$?"
check "runs nvm install" "install" "$(fake_calls nvm)"
check "runs setup with the node nvm selected" "1" "$(grep -c '^node from .nvmrc$' <<<"$out")"

reset_wt_add
rm -f "$SANDBOX_LOGS/nvm.log"
FAKE_NVM_EXIT=4 wt_add_in "$node" --headless nick/nvm-fails
check "exits with nvm's status when nvm install fails" "4" "$?"
check "runs no setup after a failed nvm install" "" "$(fake_calls npm)"
check "keeps the worktree" "true" "$([[ -d $HOME/tmrw/sbx-node--nick-nvm-fails ]] && echo true)"

reset_wt_add
rm -f "$SANDBOX_LOGS/nvm.log"
wt_add_in "$web" --headless nick/no-nvmrc
check "skips nvm without an .nvmrc" "" "$(fake_calls nvm)"

reset_wt_add
mv "$HOME/.nvm" "$HOME/.nvm-away"
wt_add_in "$node" --headless nick/no-nvm
check "exits zero when nvm is not installed" "0" "$?"
check "warns that nvm is missing" "1" "$(grep -c 'has an .nvmrc but nvm is not installed' <<<"$err")"
check "still runs setup" "install" "$(fake_calls npm)"
mv "$HOME/.nvm-away" "$HOME/.nvm"

echo
echo "wt-add --headless: recovery hint for a path with a space"
reset_wt_add
spaced=$(make_repo "sbx spaced" npm)
FAKE_NPM_EXIT=3 wt_add_in "$spaced" --headless nick/space
check "exits with setup's status" "3" "$?"
check "quotes the worktree path" "1" \
	"$(grep -cF "run: cd $(printf %q "$HOME/tmrw/sbx spaced--nick-space") && npm install" <<<"$err")"

echo
echo "isolation"
check_real_tmux_untouched

summary
