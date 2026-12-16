# Devcontainer Agents Vault Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Claude Code and Codex in a devsy workspace can read the Proton Pass `Agents` vault with a read-only agent token.

**Architecture:** The host restores the agent token from the `Dotfiles` vault, the `devsy` wrapper puts it in the workspace env file, and containers get `pass-cli` plus instructions.

**Tech Stack:** chezmoi templates, POSIX sh, bats, `pass-cli` 2.2.3.

**Spec:** `docs/superpowers/specs/2026-12-17-devcontainer-agent-vault-design.md`

## Global Constraints

- Vault `Agents` only, viewer role, agent name `devcontainer`, expiry `3m`.
- Vault item `devcontainer agent token`, file `~/.config/devpod/agent-token`, mode 600, profile `personal`.
- Env var `PROTON_PASS_PERSONAL_ACCESS_TOKEN`.
- Token never in the repo, a `devcontainer.json` or argv.
- Branch `feat/devcontainer-agent-vault`; conventional commits.

## Review Focus

- Expired or revoked token: the agent reports the failed login and stops (instruction text, Task 2).
- Headless container with no keyring: `pass-cli login` must still work (Task 3).
- Codex sandbox blocking the network: the read works or the limit is documented (Task 3).
- Token file with surrounding whitespace or empty: trimmed, or nothing passed (Task 1).
- Work machine: no token restored or passed (Task 1).

---

### Task 1: Hand the token to workspaces

**Files:**
- Modify: `home/.chezmoiscripts/run_after_14-restore-secrets.sh.tmpl` (after the `devpod claude-token` line)
- Modify: `home/dot_local/bin/executable_devsy`
- Test: `tests/devsy-wrapper.bats`, `tests/profiles.bats`

**Interfaces:**
- Produces: `PROTON_PASS_PERSONAL_ACCESS_TOKEN` in the environment of every devsy workspace when the token file is non-empty.

- [ ] **Step 1: Write the failing tests**

```bash
@test "the agent token is passed as PROTON_PASS_PERSONAL_ACCESS_TOKEN, alone and trimmed" {
	rm -f "$TOKENS"
	printf '  pst_test::key  \n' >"$HOME/.config/devpod/agent-token"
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
```

In `profiles.bats`: the work test adds `[[ "$output" != *"devcontainer agent token"* ]]`; the personal test becomes "still restores all eight", count `8`, and asserts the new title.

- [ ] **Step 2: Run** `bats tests/devsy-wrapper.bats tests/profiles.bats`. Expected: the first new test and the personal restore test FAIL.

- [ ] **Step 3: Implement**

Restore line: `restore "devcontainer agent token" "$HOME/.config/devpod/agent-token" 600 personal`.

In the wrapper, read `agent_token_file="$HOME/.config/devpod/agent-token"` into `agent_tok` exactly as `claude_tok` is read, include it in the `if`, the env-file write and the `unset`. Extend the header comment.

- [ ] **Step 4: Run** the same command. Expected: PASS. Mutation proof for the empty-file test: write the variable unconditionally, see it fail, restore.

- [ ] **Step 5: Commit** `feat: hand devsy workspaces a proton pass agent token` (include the spec and this plan).

### Task 2: pass-cli and instructions in the container

**Files:**
- Modify: `home/.chezmoiexternals/pass-cli.toml`
- Modify: `home/dot_claude/CLAUDE.md` (Secrets section)
- Create: `home/dot_codex/AGENTS.md`
- Modify: `home/.chezmoiignore`, `CLAUDE.md:23-25`, `docs/design-notes.md`, `docs/revocation.md`, `README.md` (vault item table)
- Test: `tests/profiles.bats`

**Interfaces:**
- Consumes: `PROTON_PASS_PERSONAL_ACCESS_TOKEN` from Task 1.

- [ ] **Step 1: Write the failing test** in `profiles.bats`, "a container gets pass-cli and a host still does": render `pass-cli.toml` with the file's existing container and host setup; both outputs contain `.local/bin/pass-cli`.

- [ ] **Step 2: Run** `bats tests/profiles.bats`. Expected: FAIL on the container render.

- [ ] **Step 3: Gate the external** on linux, amd64 and (host, or `contains " personal "` in `profiles`). Update its header comment.

`proton-ssh-load` and the secrets scripts stay ignored in containers. Check that `has-proton-session` renders false in a container with `pass-cli` present and the env var set but no login, so no vault script starts running there.

- [ ] **Step 4: Write the instructions**, same text in both agent files (`dot_codex/AGENTS.md` holds only this section):

```markdown
## Proton Pass in a devcontainer

If `PROTON_PASS_PERSONAL_ACCESS_TOKEN` is set, you can read the `Agents` vault
(read-only):

    export PROTON_PASS_SESSION_DIR=/tmp/pass-agent
    pass-cli info || pass-cli login
    pass-cli item list --vault-name Agents
    PROTON_PASS_AGENT_REASON="<why>" pass-cli item view --vault-name Agents --item-title "<title>" --field "<field>"

Give a true, specific reason on every read. Use a value inside the command that
needs it; never print it, save it or write it to a file. If login fails, report
it and stop: the token has likely expired or been revoked.
```

- [ ] **Step 5: Update the docs** to the new rule: containers get nothing from Proton except this agent token. `revocation.md` gets a row: vault item `devcontainer agent token`; reaches the whole `Agents` vault; renew with `pass-cli agent renew`, revoke with `pass-cli agent delete`.

- [ ] **Step 6: Run** `mise run test`, `mise run lint`, `mise run verify`. Expected: all pass.

- [ ] **Step 7: Commit** `feat: give devcontainers read access to the agents vault`.

### Task 3: Create the agent and check in a real workspace

**Files:** none, unless the check finds a fix.

- [ ] **Step 1 (user):** `pass-cli agent create devcontainer --expiration 3m --vault Agents`; save the printed token as a note item `devcontainer agent token` in `Dotfiles`; confirm the grant is viewer with `pass-cli agent access --help` / the listing it offers.
- [ ] **Step 2 (user):** `chezmoi apply` from the branch, then `devsy workspace up . --recreate` in a project. The container clones dotfiles `main`, so for this check pass the branch or apply it by hand inside.
- [ ] **Step 3:** In the workspace, from Claude and from Codex, log in and read one field. Expected: success, and both reasons appear in `pass-cli agent monitor devcontainer`.
- [ ] **Step 4:** If login needs a filesystem key provider, add `PROTON_PASS_KEY_PROVIDER=fs` to the instruction block. If Codex's sandbox blocks the call, document what it needs.
- [ ] **Step 5:** Open the PR with `gh`.
