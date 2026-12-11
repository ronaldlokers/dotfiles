#!/usr/bin/env bats
#
# run_after_14-restore-secrets.sh.tmpl writes the file-shaped secrets. Its whole
# design is "stale beats truncated" — a failed or empty fetch must leave the
# existing file alone rather than replace it with nothing. That is the rule most
# worth pinning, because getting it wrong destroys the only copy of a secret on
# the machine and nothing would say so.
#
# The template is rendered with the pass-cli stub on PATH: has-proton-session
# shells out to `pass-cli info` at render time, so the stub is what makes the
# rendered script take the session-is-live branch.

bats_require_minimum_version 1.5.0

setup() {
	load 'helpers'
	TMPL="$BATS_TEST_DIRNAME/../home/.chezmoiscripts/run_after_14-restore-secrets.sh.tmpl"
	HOME="$BATS_TEST_TMPDIR/home"
	mkdir -p "$HOME"
	BIN="$BATS_TEST_TMPDIR/bin"
	STUB_LOG="$BATS_TEST_TMPDIR/calls.log"
	: >"$STUB_LOG"
	make_pass_cli_stub "$BIN"

	ITEMS="$BATS_TEST_TMPDIR/items"
	mkdir -p "$ITEMS"
	printf 'AGE-SECRET-KEY-FAKE\n' >"$ITEMS/sops age keys"
	printf 'github.com:\n  oauth_token: fake\n' >"$ITEMS/gh hosts.yml"
	printf '[sugarrush]\nkey = "fake"\n' >"$ITEMS/sugarrush config"
	printf 'TOKEN=fake\n' >"$ITEMS/devpod dotfiles-env"
	printf 'ronaldlokers/homelab=fake-token\n' >"$ITEMS/devpod project-tokens"

	SCRIPT="$BATS_TEST_TMPDIR/restore.sh"
	render_template "$TMPL" "$SCRIPT" "$BIN:$PATH"

	AGE="$HOME/.config/sops/age/keys.txt"
	export HOME STUB_LOG
}

run_restore() {
	run env HOME="$HOME" STUB_LOG="$STUB_LOG" PATH="$BIN:$PATH" \
		PASS_ITEM_DIR="$ITEMS" "$@" sh "$SCRIPT"
}

# The rendered script is only meaningful off a container — the container branch
# exits before any restore happens.
setup_file() {
	if [ -f /.dockerenv ] || [ -f /run/.containerenv ]; then
		skip "runs inside a container; the script's container branch exits early"
	fi
}

@test "writes every configured secret" {
	run_restore
	[ "$status" -eq 0 ]
	[ -s "$AGE" ]
	[ -s "$HOME/.config/gh/hosts.yml" ]
	[ -s "$HOME/.config/sugarrush/config.toml" ]
	[ -s "$HOME/.config/devpod/dotfiles-env" ]
	[ -s "$HOME/.config/devpod/project-tokens" ]
}

@test "writes the fetched content, not something else" {
	run_restore
	[ "$status" -eq 0 ]
	[ "$(cat "$AGE")" = "AGE-SECRET-KEY-FAKE" ]
}

@test "secrets are written unreadable to anyone else" {
	run_restore
	[ "$status" -eq 0 ]
	for f in "$AGE" "$HOME/.config/gh/hosts.yml" \
		"$HOME/.config/sugarrush/config.toml" \
		"$HOME/.config/devpod/dotfiles-env" \
		"$HOME/.config/devpod/project-tokens"; do
		[ "$(stat -c %a "$f")" = "600" ]
	done
}

@test "reports what it wrote" {
	run_restore
	[ "$status" -eq 0 ]
	[[ "$output" == *"wrote keys.txt"* ]]
}

# The core rule. A read failure must not touch the file that is already there.
@test "a failed fetch leaves the existing secret alone" {
	run_restore
	[ "$status" -eq 0 ]
	original="$(cat "$AGE")"
	run_restore PASS_VIEW_RC=1
	[ "$status" -eq 0 ]
	[ "$(cat "$AGE")" = "$original" ]
	[[ "$output" == *"could not read"* ]]
}

# An empty fetch is a failure that exited 0; writing it through would truncate
# the file to nothing.
@test "an empty fetch leaves the existing secret alone" {
	run_restore
	[ "$status" -eq 0 ]
	original="$(cat "$AGE")"
	empty="$BATS_TEST_TMPDIR/empty-items"
	mkdir -p "$empty"
	run env HOME="$HOME" STUB_LOG="$STUB_LOG" PATH="$BIN:$PATH" \
		PASS_ITEM_DIR="$empty" sh "$SCRIPT"
	[ "$status" -eq 0 ]
	[ -s "$AGE" ]
	[ "$(cat "$AGE")" = "$original" ]
	[[ "$output" == *"came back empty"* ]]
}

@test "a failed fetch creates nothing when there was no file to begin with" {
	run_restore PASS_VIEW_RC=1
	[ "$status" -eq 0 ]
	[ ! -e "$AGE" ]
}

# Everything above pins "one secret failing leaves that secret alone". This
# pins the other half of the same promise: one secret failing must not take the
# rest of the apply with it. The script runs under `set -e`, so an unguarded
# command failing inside restore() exits the whole script — and because this is
# a run_after script, chezmoi stops there and every later one (host packages,
# devpod config) never runs either. A dangling symlink or a plain file where a
# config directory belongs is enough to trigger it.
@test "a directory that cannot be created does not abort the rest of the apply" {
	mkdir -p "$HOME/.config"
	# mkdir -p "$HOME/.config/sops/age" cannot succeed through a regular file
	: >"$HOME/.config/sops"

	run_restore
	[ "$status" -eq 0 ]
	[[ "$output" == *"could not create"* ]]
	# "sops age keys" is the first restore call; the four behind it must still
	# have run
	[ -s "$HOME/.config/gh/hosts.yml" ]
	[ -s "$HOME/.config/sugarrush/config.toml" ]
	[ -s "$HOME/.config/devpod/dotfiles-env" ]
	[ -s "$HOME/.config/devpod/project-tokens" ]
}

@test "does not put plaintext inside a directory at the secret target" {
	mkdir -p "$HOME/.config/gh/hosts.yml"

	run_restore
	[ "$status" -eq 0 ]
	[ -d "$HOME/.config/gh/hosts.yml" ]
	[ -z "$(find "$HOME/.config/gh/hosts.yml" -mindepth 1 -print -quit)" ]
	[ -s "$HOME/.config/sugarrush/config.toml" ]
	[[ "$output" == *"exists and is not a regular file"* ]]
}

@test "leaves no temp file behind after a failed fetch" {
	run_restore PASS_VIEW_RC=1
	[ "$status" -eq 0 ]
	[ -z "$(find "$HOME/.config" -name '*.tmp.*' -print -quit 2>/dev/null)" ]
}

# B5. The mode is the whole security property of these files, and the only code
# that ever sets it sat after the unchanged-content early return — so a secret
# that got loosened (a stray chmod, a restore from a backup, an editor writing a
# new inode) stayed loosened for as long as its content stayed the same. For a
# secret that is not rotated, that is forever, and every apply reported success.
@test "a loosened secret is re-tightened even when the content has not changed" {
	run_restore
	[ "$status" -eq 0 ]
	chmod 644 "$AGE"
	run_restore
	[ "$status" -eq 0 ]
	[ "$(stat -c %a "$AGE")" = "600" ]
}

@test "re-tightening does not depend on the content having changed" {
	run_restore
	[ "$status" -eq 0 ]
	before="$(cat "$AGE")"
	chmod 666 "$AGE"
	run_restore
	[ "$status" -eq 0 ]
	[ "$(stat -c %a "$AGE")" = "600" ]
	# and it did not rewrite the file to get there
	[ "$(cat "$AGE")" = "$before" ]
}

@test "every secret is re-tightened, not just the first" {
	run_restore
	[ "$status" -eq 0 ]
	for f in "$AGE" "$HOME/.config/gh/hosts.yml" \
		"$HOME/.config/devpod/project-tokens"; do
		chmod 644 "$f"
	done
	run_restore
	[ "$status" -eq 0 ]
	for f in "$AGE" "$HOME/.config/gh/hosts.yml" \
		"$HOME/.config/devpod/project-tokens"; do
		[ "$(stat -c %a "$f")" = "600" ]
	done
}

# Fetched every apply, rewritten only on change: CI asserts a second apply
# produces no drift, so an unconditional rewrite would show up as churn.
@test "an unchanged secret is not rewritten" {
	run_restore
	[ "$status" -eq 0 ]
	before="$(stat -c %Y.%i "$AGE")"
	run_restore
	[ "$status" -eq 0 ]
	[ "$(stat -c %Y.%i "$AGE")" = "$before" ]
	[[ "$output" != *"wrote keys.txt"* ]]
}

@test "a rotated secret propagates" {
	run_restore
	[ "$status" -eq 0 ]
	printf 'AGE-SECRET-KEY-ROTATED\n' >"$ITEMS/sops age keys"
	run_restore
	[ "$status" -eq 0 ]
	[ "$(cat "$AGE")" = "AGE-SECRET-KEY-ROTATED" ]
	[[ "$output" == *"wrote keys.txt"* ]]
}

@test "a rotated secret keeps its restrictive mode" {
	run_restore
	printf 'AGE-SECRET-KEY-ROTATED\n' >"$ITEMS/sops age keys"
	run_restore
	[ "$status" -eq 0 ]
	[ "$(stat -c %a "$AGE")" = "600" ]
}

@test "reads each secret from the Dotfiles vault by title" {
	run_restore
	[ "$status" -eq 0 ]
	grep -q -- "--vault-name Dotfiles" "$STUB_LOG"
	grep -q -- "--item-title sops age keys" "$STUB_LOG"
	grep -q -- "--item-title devpod dotfiles-env" "$STUB_LOG"
	grep -q -- "--item-title devpod project-tokens" "$STUB_LOG"
}

# B11. The three lines are one message: the problem, and what to do about it.
# The first used to go to stdout and the other two to stderr, so anything
# reading them separately — a log, a pipe, a CI step — got the problem without
# the fix, or the fix with no idea what it was for.
@test "the no-session message goes to one stream, not two" {
	export PASS_INFO_RC=1
	render_template "$TMPL" "$SCRIPT" "$BIN:$PATH"

	run --separate-stderr env HOME="$HOME" STUB_LOG="$STUB_LOG" \
		PATH="$BIN:$PATH" PASS_INFO_RC=1 sh "$SCRIPT" </dev/null
	[ "$status" -eq 0 ]
	[[ "$stderr" == *"no Proton Pass session"* ]]
	[[ "$stderr" == *"pass-cli login"* ]]
	[[ "$stderr" == *"chezmoi apply"* ]]
	# and none of it went to stdout
	[[ "$output" != *"no Proton Pass session"* ]]
	[[ "$output" != *"pass-cli login"* ]]
}

# The apply path is the one caller that should prompt. ssh-agent.sh must not,
# so this pins which flags cross the boundary.
@test "hands the prompt flag to proton-ssh-load" {
	PSL_LOG="$BATS_TEST_TMPDIR/psl.log"
	cat >"$BIN/proton-ssh-load" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >>"$PSL_LOG"
STUB
	chmod 755 "$BIN/proton-ssh-load"

	# has-proton-session runs `pass-cli info` at render time; it has to come
	# back non-zero here or the rendered script skips the whole branch.
	export PASS_INFO_RC=1 PSL_LOG
	render_template "$TMPL" "$SCRIPT" "$BIN:$PATH"

	run env HOME="$HOME" STUB_LOG="$STUB_LOG" PATH="$BIN:$PATH" \
		PSL_LOG="$PSL_LOG" PASS_INFO_RC=1 sh "$SCRIPT" </dev/null
	[ "$status" -eq 0 ]
	grep -q -- "--quiet --prompt" "$PSL_LOG"
}

# The other half of the boundary above, and the higher-consequence one: this
# runs on every new terminal with an empty agent, so --prompt here would block
# every shell startup on a hung read. Only a comment enforced this before —
# nothing failed if someone added the flag. A static check on the invocation
# is enough; sourcing the whole rc would need a live shell and a real or faked
# agent, for no more coverage than reading the line it calls proton-ssh-load
# from.
@test "ssh-agent.sh never passes --prompt to proton-ssh-load" {
	rc="$BATS_TEST_DIRNAME/../home/dot_config/shell/ssh-agent.sh"
	line="$(grep -n 'proton-ssh-load' "$rc")"
	[ -n "$line" ]
	[[ "$line" == *"--quiet"* ]]
	[[ "$line" != *"--prompt"* ]]
}
