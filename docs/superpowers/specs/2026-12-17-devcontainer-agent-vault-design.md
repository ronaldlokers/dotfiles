# Agents vault access from devsy containers

## Intent

Claude Code and Codex running inside a devsy workspace can read the secrets in
the Proton Pass `Agents` vault, using Proton's agent access.

## Goals

- Both agents can list and read `Agents` items from inside any devsy workspace.
- Each read carries a reason and shows up in `pass-cli agent monitor`.
- Personal machines only.

## Non-goals and anti-goals

- No containers started by anything other than devsy.
- No write access, and no vault other than `Agents`. The human session and the
  bootstrap PAT never enter a container.
- The token is never written into the repo, a `devcontainer.json` or argv.

## Constraints

- This changes the 2026-09-07 rule that containers get nothing from Proton.
  `docs/design-notes.md` and `docs/revocation.md` must say so.
- Anything running in a workspace can use the token until it expires or is
  revoked. It reaches the whole `Agents` vault, including the Confetti
  production token.

## Approaches

1. The host reads the items and passes each value as an env var. No Proton
   credential in the container, but values go stale until the next `up`, every
   process sees every value, and there is no agent audit trail.
2. The container holds a read-only agent token and reads the vault itself.
   Current values and logged reads, at the cost of a Proton credential in the
   container. **Picked:** it is the way Proton intends agents to read items.

## Design

- **Agent (by hand, once):**
  `pass-cli agent create devcontainer --expiration 3m --vault Agents`, viewer
  role. Its token goes in the `Dotfiles` vault as `devcontainer agent token`.
- **Host:** `run_after_14-restore-secrets` restores it to
  `~/.config/devpod/agent-token` (0600, `personal`).
- **Wrapper:** `devsy` adds `PROTON_PASS_PERSONAL_ACCESS_TOKEN` to the workspace
  env file, next to `CLAUDE_CODE_OAUTH_TOKEN`. Missing or empty file: nothing
  added. Builds on `feat/devsy-claude-token`.
- **Container:** the `pass-cli` external also installs in containers with the
  `personal` profile.
- **Instructions:** a short section for Claude (`~/.claude/CLAUDE.md`) and Codex
  (`~/.codex/AGENTS.md`): use a separate `PROTON_PASS_SESSION_DIR`, run
  `pass-cli login`, set `PROTON_PASS_AGENT_REASON` on every read, never print or
  save values, and report an auth failure instead of working around it.
- **Renewal:** `pass-cli agent renew`, update the vault item, `chezmoi apply`,
  `devsy workspace up`.

## Tests

Wrapper and restore-gating bats tests, as for the Claude token. One manual check
in a real workspace: login and one read, from Claude and from Codex.

## Left to the builder

Whether `pass-cli` needs a filesystem key provider in a headless container, and
whether Codex's sandbox allows the network call. Both are settled by the manual
check.
