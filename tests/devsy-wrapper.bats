#!/usr/bin/env bats
#
# executable_devsy wraps the pinned Devsy binary and, for `workspace up`, looks up an
# optional per-project GitHub token in ~/.config/devpod/project-tokens. That
# file is authored in the Proton Pass web UI now, where a stray leading space
# is invisible — and a missed match is silent, because the container comes up
# fine and only `gh` fails inside it. These pin the parse.
#
# The seam is the wrapper's exec of ~/.local/libexec/devsy: a stub there
# records argv and the contents of any --workspace-env-file before the wrapper
# deletes it.

bats_require_minimum_version 1.5.0

setup() {
	WRAPPER="$BATS_TEST_DIRNAME/../home/dot_local/bin/executable_devsy"

	HOME="$BATS_TEST_TMPDIR/home"
	mkdir -p "$HOME/.local/libexec" "$HOME/.config/devpod"

	# The wrapper writes its workspace env file here. Point it at the test's
	# own directory so nothing lands in the real runtime dir.
	XDG_RUNTIME_DIR="$BATS_TEST_TMPDIR/run"
	mkdir -p "$XDG_RUNTIME_DIR"

	# Isolate from this machine's global/system git config. `git remote
	# get-url --push` expands insteadOf/pushInsteadOf rewrites from it, and a
	# rewrite touching the owner/repo portion would change the derived key —
	# breaking every positive test here for a reason nowhere near the test.
	GIT_CONFIG_GLOBAL=/dev/null
	GIT_CONFIG_SYSTEM=/dev/null

	STUB_LOG="$BATS_TEST_TMPDIR/calls.log"
	: >"$STUB_LOG"

	cat >"$HOME/.local/libexec/devsy" <<'STUB'
#!/bin/sh
printf 'ARGV: %s\n' "$*" >>"$STUB_LOG"
# Copy out the workspace env file, and record its mode, while it still
# exists; the wrapper removes it as soon as this returns.
prev=""
for a in "$@"; do
	if [ "$prev" = "--workspace-env-file" ]; then
		sed 's/^/ENVFILE: /' "$a" >>"$STUB_LOG"
		printf 'MODE: %s\n' "$(stat -c %a "$a")" >>"$STUB_LOG"
	fi
	prev="$a"
done
exit 0
STUB
	chmod 755 "$HOME/.local/libexec/devsy"

	# project_token() keys on the push remote, not the directory name.
	PROJ="$BATS_TEST_TMPDIR/proj"
	mkdir -p "$PROJ"
	GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null git -C "$PROJ" init -q
	GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null \
		git -C "$PROJ" remote add origin git@github.com:ronaldlokers/homelab.git

	TOKENS="$HOME/.config/devpod/project-tokens"
	export HOME STUB_LOG XDG_RUNTIME_DIR GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM
}

# Writes $1 as the project-tokens file, interpreting backslash escapes so the
# cases can write `\n` rather than embedding real newlines in the source.
write_tokens() {
	printf '%b' "$1" >"$TOKENS"
	chmod 600 "$TOKENS"
}

run_up() {
	# Same isolation as setup(): the wrapper itself shells out to `git remote
	# get-url --push`.
	run env HOME="$HOME" STUB_LOG="$STUB_LOG" \
		XDG_RUNTIME_DIR="$XDG_RUNTIME_DIR" \
		GIT_CONFIG_GLOBAL="$GIT_CONFIG_GLOBAL" GIT_CONFIG_SYSTEM="$GIT_CONFIG_SYSTEM" \
		sh "$WRAPPER" workspace up "$PROJ"
}

# Asserts the wrapper handed Devsy a workspace env file carrying exactly $1.
assert_token() {
	[ "$status" -eq 0 ]
	grep -qx -- "ENVFILE: GH_TOKEN=$1" "$STUB_LOG"
}

assert_no_token() {
	[ "$status" -eq 0 ]
	! grep -q -- '--workspace-env-file' "$STUB_LOG"
}

@test "a clean entry is passed as GH_TOKEN" {
	write_tokens "$PROJ=tok-clean\n"
	run_up
	assert_token tok-clean
}

# The fault that prompted this: a note edited in a browser picked up a leading
# space, and `$1 == k` silently stopped matching.
@test "a leading space on the line still matches" {
	write_tokens "   $PROJ=tok-lead\n"
	run_up
	assert_token tok-lead
}

@test "a trailing space after the value is stripped" {
	# Built from a variable on purpose: literal trailing spaces in a source
	# file are invisible, and most editors strip them on save — which would
	# make this test pass without ever testing anything.
	pad="   "
	write_tokens "$PROJ=tok-trail${pad}\n"
	run_up
	assert_token tok-trail
}

@test "spaces either side of the equals still match" {
	write_tokens "$PROJ = tok-spaced\n"
	run_up
	assert_token tok-spaced
}

# Regression guard, not a driver: the current `-F=` implementation already gets
# this right, and the rewrite must not lose it. Splitting on the first `=` only.
@test "a value containing an equals sign comes back intact" {
	write_tokens "$PROJ=tok=with=equals\n"
	run_up
	assert_token 'tok=with=equals'
}

@test "an entry with an empty value passes no token" {
	write_tokens "$PROJ=\n"
	run_up
	assert_no_token
}

@test "a non-matching repo passes no token" {
	write_tokens "/nonexistent/other=tok-other\n"
	run_up
	assert_no_token
}

# A prefix match would hand the private repo's PAT to the public repo's
# container: this fixture's directory is a prefix of its -private sibling.
@test "a key that is a prefix-superset of the directory passes no token" {
	write_tokens "$PROJ-private=tok-other\n"
	run_up
	assert_no_token
}

@test "an absent project-tokens file passes no token" {
	rm -f "$TOKENS"
	run_up
	assert_no_token
}

@test "the workspace env file is written mode 0600" {
	write_tokens "$PROJ=tok-clean\n"
	run_up
	assert_token tok-clean
	grep -qx -- "MODE: 600" "$STUB_LOG"
}

@test "no workspace env file is left behind in XDG_RUNTIME_DIR" {
	write_tokens "$PROJ=tok-clean\n"
	run_up
	assert_token tok-clean
	[ -z "$(find "$XDG_RUNTIME_DIR" -name 'devsy-workspace-env.*' -print -quit)" ]
}

# --- which project the token is chosen for (N2) ------------------------------
#
# Every test above uses the bare `devsy workspace up <dir>` form, which meant the
# argument walk — the code that decides *which* project's token to inject — had
# no coverage at all. It knew four global flags and nothing else, so any of the
# twenty-odd flags that take a value shifted the walk by one and it read the
# flag's value as the workspace source. That value is not a directory, the
# lookup fell back to $PWD, and the container being built for one repo got a
# different repo's fine-grained PAT.

# Same isolation as run_up, with the arguments under test instead of a fixed
# `workspace up <proj>`. cwd is the fixture project, so a $PWD fallback would succeed —
# which is precisely what several of these have to prove does not happen.
run_args() {
	run env HOME="$HOME" STUB_LOG="$STUB_LOG" \
		XDG_RUNTIME_DIR="$XDG_RUNTIME_DIR" \
		GIT_CONFIG_GLOBAL="$GIT_CONFIG_GLOBAL" GIT_CONFIG_SYSTEM="$GIT_CONFIG_SYSTEM" \
		sh -c 'cd "$1" && shift && sh "$@"' _ "$PROJ" "$WRAPPER" "$@"
}

# Run from somewhere that is *not* the project being built, so a $PWD fallback
# cannot rescue a walk that lost its place. Standing in the project would make
# this pass against the broken parse too: it read `vscode` as the source, found
# it was not a directory, and fell back to $PWD — which happened to be right.
@test "a value-taking flag before the source does not shift the walk" {
	elsewhere="$BATS_TEST_TMPDIR/elsewhere"
	mkdir -p "$elsewhere"
	write_tokens "$PROJ=tok-clean\n"
	run env HOME="$HOME" STUB_LOG="$STUB_LOG" \
		XDG_RUNTIME_DIR="$XDG_RUNTIME_DIR" \
		GIT_CONFIG_GLOBAL="$GIT_CONFIG_GLOBAL" GIT_CONFIG_SYSTEM="$GIT_CONFIG_SYSTEM" \
		sh -c 'cd "$1" && shift && sh "$@"' _ "$elsewhere" \
		"$WRAPPER" workspace up --ide vscode "$PROJ"
	assert_token tok-clean
}

@test "the attached --flag=value form still finds the source" {
	write_tokens "$PROJ=tok-clean\n"
	run_args workspace up --ide=vscode "$PROJ"
	assert_token tok-clean
}

@test "no source argument at all still resolves through the working directory" {
	write_tokens "$PROJ=tok-clean\n"
	run_args workspace up
	assert_token tok-clean
}

# The bug itself. Building a workspace for a *different* checkout must never
# pick up the token belonging to the directory the command happened to be typed
# in — that is one repo's credential inside another repo's container.
@test "building another project does not hand it this project's token" {
	other="$BATS_TEST_TMPDIR/other"
	mkdir -p "$other"
	git -C "$other" init -q
	git -C "$other" remote add origin git@github.com:ronaldlokers/somethingelse.git
	write_tokens "$PROJ=tok-clean\n"
	run_args workspace up --ide vscode "$other"
	assert_no_token
}

# Fails closed. A flag this walk has never heard of shifts it by one again, and
# the recovery is to notice that the "source" is not a directory and decline —
# not to quietly substitute $PWD, which is the wrong project by definition
# whenever the walk has gone wrong.
@test "an unrecognised value-taking flag refuses rather than falling back to PWD" {
	write_tokens "$PROJ=tok-clean\n"
	run_args workspace up --some-future-flag its-value "$PROJ"
	assert_no_token
	[[ "$output" == *"not injecting project tokens"* ]]
}

# A workspace addressed by the name Devsy gave it, rather than by path. Not an
# error and not this wrapper's business — but $PWD is not that workspace's
# project either, so it declines the same way.
@test "an existing workspace addressed by name gets no token" {
	write_tokens "$PROJ=tok-clean\n"
	run_args workspace up my-existing-workspace
	assert_no_token
}

# --- the command path: `ws` alias, flags between words, no stray injection ---

@test "the ws alias is recognised as an up" {
	write_tokens "$PROJ=tok-clean\n"
	run_args ws up "$PROJ"
	assert_token tok-clean
	grep -q -- '--dotfiles-script-env MISE_QUIET=1' "$STUB_LOG"
}

# Flags may sit anywhere, so `workspace --ide vscode up <dir>` is still an up,
# and the value of --ide must not be read as the `up` or as the source.
@test "a value-taking flag between workspace and up still finds up and the source" {
	elsewhere="$BATS_TEST_TMPDIR/elsewhere"
	mkdir -p "$elsewhere"
	write_tokens "$PROJ=tok-clean\n"
	run env HOME="$HOME" STUB_LOG="$STUB_LOG" \
		XDG_RUNTIME_DIR="$XDG_RUNTIME_DIR" \
		GIT_CONFIG_GLOBAL="$GIT_CONFIG_GLOBAL" GIT_CONFIG_SYSTEM="$GIT_CONFIG_SYSTEM" \
		sh -c 'cd "$1" && shift && sh "$@"' _ "$elsewhere" \
		"$WRAPPER" workspace --ide vscode up "$PROJ"
	assert_token tok-clean
}

@test "a global flag before the command path does not shift the walk" {
	elsewhere="$BATS_TEST_TMPDIR/elsewhere"
	mkdir -p "$elsewhere"
	write_tokens "$PROJ=tok-clean\n"
	run env HOME="$HOME" STUB_LOG="$STUB_LOG" \
		XDG_RUNTIME_DIR="$XDG_RUNTIME_DIR" \
		GIT_CONFIG_GLOBAL="$GIT_CONFIG_GLOBAL" GIT_CONFIG_SYSTEM="$GIT_CONFIG_SYSTEM" \
		sh -c 'cd "$1" && shift && sh "$@"' _ "$elsewhere" \
		"$WRAPPER" --log-level debug ws up "$PROJ"
	assert_token tok-clean
}

# The absence check: only `workspace up` / `ws up` gets the env flags. Anything
# else — list, ssh, delete — passes through byte for byte.
@test "a non-up command gets no injected flags" {
	write_tokens "$PROJ=tok-clean\n"
	run_args workspace list
	[ "$status" -eq 0 ]
	grep -qx -- 'ARGV: workspace list' "$STUB_LOG"
}

@test "a bare up outside the workspace command gets no injected flags" {
	write_tokens "$PROJ=tok-clean\n"
	run_args up "$PROJ"
	[ "$status" -eq 0 ]
	! grep -q -- '--dotfiles-script-env' "$STUB_LOG"
}

# --- Claude Code's token --------------------------------------------------------

@test "the claude token is passed as CLAUDE_CODE_OAUTH_TOKEN next to the project token" {
	write_tokens "$PROJ=tok-clean\n"
	printf 'sk-ant-oat-test\n' >"$HOME/.config/devpod/claude-token"
	run_up
	assert_token tok-clean
	grep -qx -- "ENVFILE: CLAUDE_CODE_OAUTH_TOKEN=sk-ant-oat-test" "$STUB_LOG"
}

@test "the claude token alone still gets a workspace env file, without GH_TOKEN" {
	rm -f "$TOKENS"
	printf '  sk-ant-oat-test  \n' >"$HOME/.config/devpod/claude-token"
	run_up
	[ "$status" -eq 0 ]
	grep -qx -- "ENVFILE: CLAUDE_CODE_OAUTH_TOKEN=sk-ant-oat-test" "$STUB_LOG"
	! grep -q -- "ENVFILE: GH_TOKEN" "$STUB_LOG"
}

@test "an empty claude token file passes no token" {
	rm -f "$TOKENS"
	printf '\n' >"$HOME/.config/devpod/claude-token"
	run_up
	assert_no_token
}

# --- The agents-vault token -----------------------------------------------------

allow_agent() {
	printf '%b' "$1" >"$HOME/.config/devpod/agent-projects"
}

# Absence checks keep the Claude token present, so an env file is always written
# and only the Proton variable is in question.
with_tokens() {
	rm -f "$TOKENS"
	printf 'sk-ant-oat-test\n' >"$HOME/.config/devpod/claude-token"
	printf 'pst_test::key\n' >"$HOME/.config/devpod/agent-token"
}

assert_no_agent_token() {
	[ "$status" -eq 0 ]
	grep -q -- "ENVFILE: CLAUDE_CODE_OAUTH_TOKEN=" "$STUB_LOG"
	! grep -q -- "PROTON_PASS" "$STUB_LOG"
}

@test "a project that is not listed gets no agent token" {
	with_tokens
	allow_agent "$PROJ-other\n# $PROJ\n"
	run_up
	assert_no_agent_token
}

@test "no agent-projects file means no agent token" {
	with_tokens
	run_up
	assert_no_agent_token
}

@test "a listed project is matched despite comments and stray spaces" {
	with_tokens
	allow_agent '# projects\n/nonexistent\n  ~/../proj  '
	run_up
	grep -qx -- "ENVFILE: PROTON_PASS_PERSONAL_ACCESS_TOKEN=pst_test::key" "$STUB_LOG"
}

@test "a source that is not a directory gets no agent token from the working directory" {
	with_tokens
	allow_agent "$PROJ\n"
	run_args workspace up my-existing-workspace
	assert_no_agent_token
}

@test "the agent token is passed as PROTON_PASS_PERSONAL_ACCESS_TOKEN, alone and trimmed" {
	rm -f "$TOKENS"
	printf '  pst_test::key  \n' >"$HOME/.config/devpod/agent-token"
	allow_agent "$PROJ\n"
	run_up
	[ "$status" -eq 0 ]
	grep -qx -- "ENVFILE: PROTON_PASS_PERSONAL_ACCESS_TOKEN=pst_test::key" "$STUB_LOG"
	grep -qx -- "MODE: 600" "$STUB_LOG"
	! grep -q -- "^ARGV:.*pst_test" "$STUB_LOG"
}

@test "an empty agent token file passes no token" {
	rm -f "$TOKENS"
	printf '\n' >"$HOME/.config/devpod/agent-token"
	run_up
	assert_no_token
}

@test "an empty agent token file adds no variable beside another token" {
	rm -f "$TOKENS"
	printf 'sk-ant-oat-test\n' >"$HOME/.config/devpod/claude-token"
	printf '\n' >"$HOME/.config/devpod/agent-token"
	run_up
	grep -qx -- "ENVFILE: CLAUDE_CODE_OAUTH_TOKEN=sk-ant-oat-test" "$STUB_LOG"
	! grep -q -- "PROTON_PASS" "$STUB_LOG"
}

# The container can write the project's git config, so the remote proves nothing.
@test "an unlisted directory pointing its remote at a listed repo gets no agent token" {
	with_tokens
	listed="$BATS_TEST_TMPDIR/listed"
	git init -q "$listed"
	git -C "$listed" remote add origin git@github.com:ronaldlokers/homelab.git
	allow_agent "$listed\nronaldlokers/homelab\n"
	run_up
	assert_no_agent_token
}

@test "--source or --id can build something else, so neither project token is injected" {
	for flag in "--source git:https://example.com/x" "--source=git:https://example.com/x" \
		"--from-snapshot snap" "--from-snapshot=snap" "--id other" "--id=other"; do
		with_tokens
		write_tokens "$PROJ=tok-clean\n"
		allow_agent "$PROJ\n"
		: >"$STUB_LOG"
		# shellcheck disable=SC2086 # the space-separated forms are two arguments
		run_args workspace up "$PROJ" $flag
		assert_no_agent_token
		! grep -q -- "ENVFILE: GH_TOKEN" "$STUB_LOG"
		: >"$STUB_LOG"
		# shellcheck disable=SC2086
		run_args workspace up $flag
		assert_no_agent_token
		! grep -q -- "ENVFILE: GH_TOKEN" "$STUB_LOG"
	done
}

# The container can write the project's git config, so the remote proves nothing.
@test "a directory whose remote names a listed repo gets no project token" {
	write_tokens "ronaldlokers/homelab=tok-clean\n$BATS_TEST_TMPDIR/elsewhere=tok-other\n"
	run_up
	assert_no_token
}

@test "a ~/ entry matches the directory under HOME" {
	mkdir -p "$HOME/work"
	git init -q "$HOME/work/p"
	write_tokens "~/work/p=tok-home\n"
	run_args workspace up "$HOME/work/p"
	assert_token tok-home
}
