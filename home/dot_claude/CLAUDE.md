# Global instructions

## Environment
- Two environments: directly on the Omarchy (Arch Linux) host as `ronald`, or as `vscode` inside a devsy container. Check which before assuming paths or tooling.
- Dotfiles managed with chezmoi (source: `~/.local/share/chezmoi`, repo: `ronaldlokers/dotfiles`). Never edit chezmoi-managed file in `$HOME` direct — edit source (`chezmoi source-path <file>`), run `chezmoi apply`.
- CLI tools installed through mise, pinned versions (global: `~/.config/mise/config.toml`; per-project tooling goes that project's `mise.toml`). Prefer `mise` over apt, `npm -g`, pip for tool install.

## Git workflow
- Never commit direct to `main`. Use short-lived branches named `fix/<topic>` or `feat/<topic>`, open PRs with `gh`.
- Commit subjects use conventional-commit style: `fix: ...`, `feat: ...` — lowercase, imperative.

## Secrets
- Secrets live in Proton Pass — the `Dotfiles` vault on a personal machine, `Work` on a work one — fetched by `pass-cli` during `chezmoi apply`; SSH keys go straight into the ssh-agent and never hit disk. Nothing secret belongs in the dotfiles repo — no `.age` blobs, no `encrypted_` files. Never write a secret plaintext to a repo; flag if found.

## Proton Pass in a devcontainer

If `PROTON_PASS_PERSONAL_ACCESS_TOKEN` is set, you can read the `Agents` vault
(read-only). Each command may run in a fresh shell, so set the session directory
on every one (`PROTON_PASS_KEY_PROVIDER=fs` because a container has no keyring):

    export PROTON_PASS_SESSION_DIR=/tmp/pass-agent PROTON_PASS_KEY_PROVIDER=fs; pass-cli info || pass-cli login
    export PROTON_PASS_SESSION_DIR=/tmp/pass-agent PROTON_PASS_KEY_PROVIDER=fs; pass-cli item list --vault-name Agents
    export PROTON_PASS_SESSION_DIR=/tmp/pass-agent PROTON_PASS_KEY_PROVIDER=fs; PROTON_PASS_AGENT_REASON="<why>" pass-cli item view --vault-name Agents --item-title "<title>" --field "<field>"

Give a true, specific reason on every read. Use a value inside the command that
needs it; never print it, save it or write it to a file.

If a login or read fails, report the exact error and stop. A rejected token has
likely expired or been revoked. A network or keyring error is not about the
token: a sandbox without network access (Codex's default) cannot reach Proton.

## Model routing
<!-- MODEL-POLICY:START -->
main: opus
enabled: [opus, sonnet, haiku, fable]
savings_mode: balanced   # conservative | balanced | aggressive
<!-- MODEL-POLICY:END -->

Main loop run `main` model. Delegate down to cut usage-limit burn. Only spawn
subagents on models in `enabled`. Preferred model not in `enabled` → step up
quality ladder (haiku→sonnet→opus; fable→opus) to next enabled model.

Route by task class:
- Creative design — spec-writing, design drafts, approach-gen, UI mockups +
  visual/aesthetic direction → **Fable** subagent (fallback Opus).
- Live design dialogue, reasoning, architecture, hard debug → **Opus main**,
  never delegate (can't offload an interactive conversation).
- Routine implementation (incl. UI code), code review, moderate edits →
  **Sonnet** subagent (fallback Opus).
- Mechanical — search, file-locate, format, log-grep, rename → **Haiku**
  subagent (fallback Sonnet→Opus). Prefer existing cheap subagents (`Explore`,
  `cavecrew-investigator`) for read-only location work.

`savings_mode`: conservative = only clearly-mechanical read-only work leaves
Opus; balanced = map above; aggressive = routine implementation's preferred model drops to Haiku where adequate (Sonnet fallback); creative stays Fable; Opus only for genuinely hard reasoning.

Overrides: `/model-policy` command edits this block + persists (`chezmoi apply`).
Plain chat requests ("stop using Fable", "save tokens") = session-only, write
nothing.

## Mutation proof for delegated tests

Tests that could pass without the behaviour they claim to cover need proof that
they fail. Every subagent dispatched to write or change tests must mutation-test
those risky tests and report the exact assertion-failure output it observed.
Carry this requirement in the dispatch prompt itself.

Risky, needs proof:
- Wiring and integration: the proof is reverting the wiring, not deleting the function.
- Absence checks ("X is not shown"), counts and once-only rules (budgets, single requests).
- Polls or waits on async state, and anything that persists data or emits events.

No proof needed: plain assertions on something directly visible (a text, a
colour, an element being there). They fail by themselves when it is missing.

A compile error or a timeout does not count as proof: the failure has to be an
assertion failing in code that compiles and runs.

Keep it fast: apply several mutations in one run when each targets a different
test, and run the full suite once at the end (rerun only a failing file).

Why: in the squirrel project an end-to-end wiring test passed with the wiring
removed, a once-a-day budget test passed with the budget removed, and a presence
test counted rows before the drain could have written one. Mutating every test,
though, made each card slow without catching more. Reviewers should still
mutation-test the highest-risk claims. A fix that no test would notice being
reverted is an unpinned fix.

## Subagent reports

Put these in every dispatch prompt, and hold the report to them:
- On any failure, report the test name and the full error output, not the tail
  of a log. A failure nobody can name cannot be fixed or ruled out.
- Never wait on a process with a `pgrep -f` loop: the loop's own command line
  matches the pattern, so it never ends. Wait on the command itself, or run it
  in the background and let the harness notify.
- A report is a claim, not proof: the main session reruns lint, typecheck and
  the affected tests itself before calling the work done.

## RTK (Rust Token Killer)

A `PreToolUse` hook rewrites Bash commands to run through `rtk` (token-optimized
output); nothing to do. `rtk proxy <cmd>` runs a command unfiltered. If `rtk gain`
fails, the wrong binary is installed: the right one is `rtk-ai/rtk`, pinned as
`rtk` in mise, not reachingforthejack/rtk.

## Graphify

`/graphify .` builds a code knowledge graph (local AST only, no API key); then
`graphify query|path|god-nodes|affected`. Output goes to `graphify-out/`
(gitignore it). Worth it on big Python/TypeScript codebases, not on the dotfiles
repo (see `docs/design-notes.md`). Never run `graphify install`: it writes over
chezmoi files in `$HOME`. Skill Python: point it at
`~/.local/share/mise/installs/pipx-graphifyy/<version>/graphifyy/bin/python3`
(the mise shim has no shebang).
