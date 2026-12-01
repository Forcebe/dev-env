# Sourced, not run. Display aliases for work repos, one "repo ALIAS" pair per
# line, read in both directions. A name with no alias passes through unchanged.

TMRW_ALIASES="\
tmrw-core-api CORE
tmrw-protocols ORACLE
tmrw-client ATLAS
tmrw-native PULSE
tmrw-analytics ANALYTICS
tmrw-public PUBLIC
tmrw-cloud-infrastructure INFRA
nucleus NUCLEUS
tmrw-auth0 AUTH
tmrw-landing LANDING
tmrw-lume LUME
anonybot ANONYBOT
biomarker-scores SCORES
claude-plugins TMRW-CLAUDE
tools-developer DEVTOOLS"

alias_name() {
	local repo alias
	while read -r repo alias; do
		[[ "$repo" == "$1" ]] && { echo "$alias"; return; }
	done <<<"$TMRW_ALIASES"
	echo "$1"
}

unalias_name() {
	local repo alias
	while read -r repo alias; do
		[[ "$alias" == "$1" ]] && { echo "$repo"; return; }
	done <<<"$TMRW_ALIASES"
	echo "$1"
}
