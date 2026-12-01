# Sourced by tests/phase-N.sh. Runs the working tree's scripts against a
# throwaway HOME, a private tmux server and fake external commands, so a test
# can never reach the real HOME, the live tmux server, AWS, GitHub or macOS
# dialogs. Everything lives under $SANDBOX and is removed by an EXIT trap,
# so phase scripts must not set their own.
set -uo pipefail

DEV_ENV_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FAKED_COMMANDS=(aws gh osascript npm lsof claude nvim)

# Read before the overrides below so the live server can be compared at the end.
real_tmux() {
	if [[ -n "${_real_tmux_socket:-}" ]]; then
		tmux -S "$_real_tmux_socket" "$@"
	else
		env -u TMUX TMUX_TMPDIR="${_real_tmux_tmpdir:-}" tmux "$@"
	fi
}
_real_tmux_socket="${TMUX:+${TMUX%%,*}}"
_real_tmux_tmpdir="${TMUX_TMPDIR:-}"
_real_tmux_before=$(real_tmux list-sessions -F '#{session_name}' 2>/dev/null | sort)

# Under /tmp rather than $TMPDIR, whose long macOS path pushes the tmux socket
# near the 104-byte limit. Canonicalised, because git reports /private/tmp.
_sandbox_tmp=$(mktemp -d /tmp/dev-env-test-XXXXXX) || exit 1
SANDBOX=$(cd "$_sandbox_tmp" && pwd -P)
# The cleanup trap deletes $SANDBOX, so it must never be the working directory.
[[ "$SANDBOX" == /private/tmp/dev-env-test-* ]] || { echo "sandbox: bad path '$SANDBOX'" >&2; exit 1; }
SANDBOX_LOGS="$SANDBOX/logs"
export SANDBOX SANDBOX_LOGS

export HOME="$SANDBOX/home"
export TMUX_TMPDIR="$SANDBOX/tmux"
export SHELL=/bin/bash
unset TMUX TMUX_PANE ZDOTDIR XDG_CONFIG_HOME XDG_CACHE_HOME XDG_DATA_HOME XDG_STATE_HOME
unset GIT_DIR GIT_WORK_TREE GIT_CONFIG_GLOBAL NVM_DIR

mkdir -p "$HOME/tmrw" "$HOME/.config/tmux" "$TMUX_TMPDIR" "$SANDBOX_LOGS" "$SANDBOX/bin" "$SANDBOX/origins" "$SANDBOX/state"

for cmd in "${FAKED_COMMANDS[@]}"; do
	if [[ -x "$DEV_ENV_ROOT/tests/fake-$cmd" ]]; then
		ln -s "$DEV_ENV_ROOT/tests/fake-$cmd" "$SANDBOX/bin/$cmd"
	else
		ln -s "$DEV_ENV_ROOT/tests/fake" "$SANDBOX/bin/$cmd"
	fi
done

# Linked singly rather than adding their directories, so the rest of Homebrew
# and ~/.local (the real op, claude, aws) stays unreachable.
for tool in git tmux jq; do
	_tool_path=$(command -v "$tool") || { echo "sandbox: $tool not found" >&2; exit 1; }
	ln -s "$_tool_path" "$SANDBOX/bin/$tool"
done
export PATH="$SANDBOX/bin:$DEV_ENV_ROOT/home/.local/scripts:/usr/bin:/bin:/usr/sbin:/sbin"

cat >"$HOME/.gitconfig" <<'EOF'
[user]
	name = Sandbox
	email = sandbox@example.com
[init]
	defaultBranch = main
EOF

# Pane shells skip login profiles, which would otherwise rewrite PATH and put
# the fakes behind real binaries.
cat >"$HOME/.config/tmux/tmux.conf" <<'EOF'
set -g default-shell /bin/bash
set -g default-command "exec /bin/bash --noprofile --norc"
EOF

cp -p "$DEV_ENV_ROOT/home/.ready-tmux" "$HOME/.ready-tmux"

_sandbox_cleanup() {
	tmux -S "$TMUX_TMPDIR/tmux-$(id -u)/default" kill-server 2>/dev/null
	# Pane shells write their history as they exit, which can land after rm.
	for _ in 1 2 3 4 5 6 7 8 9 10; do
		rm -rf "$SANDBOX" 2>/dev/null && [[ ! -e "$SANDBOX" ]] && return
		sleep 0.2
	done
	rm -rf "$SANDBOX"
}
trap _sandbox_cleanup EXIT

pass=0
fail=0

check() {
	local name="$1" expected="$2" actual="$3"
	if [[ "$expected" == "$actual" ]]; then
		printf '  ok    %s\n' "$name"
		pass=$((pass + 1))
	else
		printf '  FAIL  %s\n        expected: %s\n        actual:   %s\n' "$name" "$expected" "$actual"
		fail=$((fail + 1))
	fi
}

# Usage: make_repo <name> [plain|npm|env-pull]
# Creates ~/tmrw/<name> with a local bare origin and prints its path. Start
# names with sbx- so check_real_tmux_untouched can spot a leaked session.
#   plain     no package.json
#   npm       package.json without env:pull
#   env-pull  package.json with env:pull and db:local:setup
make_repo() {
	local name="$1" kind="${2:-plain}"
	local repo="$HOME/tmrw/$name" origin="$SANDBOX/origins/$name.git"

	git init --quiet --bare "$origin"
	git init --quiet "$repo"
	case "$kind" in
	npm) echo '{"name":"'"$name"'","scripts":{"dev":"true"}}' >"$repo/package.json" ;;
	env-pull) echo '{"name":"'"$name"'","scripts":{"env:pull":"true","db:local:setup":"true"}}' >"$repo/package.json" ;;
	esac
	git -C "$repo" add -A
	git -C "$repo" commit --quiet --allow-empty -m "init"
	git -C "$repo" remote add origin "$origin"
	git -C "$repo" push --quiet -u origin main 2>/dev/null
	git -C "$repo" remote set-head origin --auto >/dev/null
	echo "$repo"
}

fake_calls() { cat "$SANDBOX_LOGS/$1.log" 2>/dev/null; }

# Usage: aws_creds valid|expired
# What the fake aws's `sts get-caller-identity` reports until a login.
aws_creds() { echo "$1" >"$SANDBOX/state/aws-creds"; }

# Usage: wait_for <seconds> <command...>
# Commands typed into panes run asynchronously; poll until one has landed.
wait_for() {
	local deadline=$((SECONDS + $1))
	shift
	until "$@"; do
		((SECONDS >= deadline)) && return 1
		sleep 0.1
	done
}

# Other sessions may come and go on the live server while the tests run, so
# assert that nothing we know about vanished and nothing of ours appeared.
check_real_tmux_untouched() {
	local after
	after=$(real_tmux list-sessions -F '#{session_name}' 2>/dev/null | sort)
	check "the live tmux server lost no sessions" "" \
		"$(comm -23 <(echo "$_real_tmux_before") <(echo "$after") | grep -v '^$')"
	check "the live tmux server gained no sandbox sessions" "" "$(echo "$after" | grep '^sbx-')"
}

summary() {
	echo
	printf '%d passed, %d failed\n' "$pass" "$fail"
	[[ "$fail" -eq 0 ]]
}
