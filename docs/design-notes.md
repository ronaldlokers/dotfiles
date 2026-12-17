# Design notes

Why this repo is built the way it is. [`README.md`](../README.md) covers what to
run; this file covers the decisions behind it, so a change that looks obviously
correct can be checked against the reason the current shape exists.

## The source tree lives in `home/`

`.chezmoiroot` names `home` as the source root, so the repo root holds only
things chezmoi never reads: `README.md`, `CLAUDE.md`, `docs/`, `assets/`,
`setup`, `mise.toml`, `.github/`.

Before it, every one of those was source state that happened to be listed in
`.chezmoiignore`. That made the ignore file load-bearing in a way nothing
checked: adding a new doc, a lint config or a CI helper at the repo root and
forgetting the entry applied it straight into `$HOME`, silently and on every
machine. The failure mode was a new file appearing in someone's home directory,
which no test looks for. `.chezmoiroot` removes the class of mistake instead of
guarding against it — a file outside `home/` cannot be applied, whatever
`.chezmoiignore` says. What is left in `.chezmoiignore` is only what it is
actually for: paths chezmoi *should* see but must not copy.

One file stayed inside the source tree deliberately: `ghostty.terminfo` is read
through `include`, which resolves relative to the source directory, so moving it
along with the tree kept that call site correct with no edit. It is not applied —
it is listed in `.chezmoiignore`.

`--source "$PWD"` is unaffected — chezmoi reads `.chezmoiroot` from the
directory it is pointed at and descends — so `mise run verify`, CI's clean-HOME
bootstrap and `setup` all keep working unchanged. What did break is anything
that assumed the source directory *is* the repo: `dotfiles-update-check` tested
`[ -d "$source_dir/.git" ]`, which is now false, and would have exited 0 on
every timer firing without a word. It asks git instead
(`git -C "$source_dir" rev-parse --is-inside-work-tree`), which walks up to the
repo root.

### The version floor

`.chezmoiversion` sits next to `.chezmoiroot` at the repo root, outside `home/` —
it has to be read before the root is descended into. It names `2.70.5`, the same
version `home/dot_config/mise/config.toml` pins, because that pin is the only
chezmoi CI and every machine actually exercises. A fresh machine satisfies the
floor regardless: `setup` installs latest from `get.chezmoi.io`.

Three files now carry that number — `.chezmoiversion`, the machine pin in
`home/dot_config/mise/config.toml`, and this repo's own pin in `mise.toml` (the
suite renders a script template, so the tests need the binary) — so `mise run
lint` asserts all three agree. Renovate bumps the pins on its own schedule; the
failing assertion is what says "bump the floor too" rather than letting them
drift apart silently.

### `exact_` on two directories, not six

`exact_` makes chezmoi delete anything in the target directory it doesn't
manage, so it only fits directories this repo is the sole writer of. Two
qualify: `home/private_dot_ssh/exact_private_config.d` (whose whole point is
that `~/.ssh/config` includes it and nothing else writes there) and
`home/dot_local/share/exact_devcontainer-template` (a starter this repo
generates in full).

Four were refused, each because something else writes into the target:

- `dot_config/nvim/lua/plugins/` — Omarchy drops `all-themes.lua`, `theme.lua`,
  `omarchy-theme-hotreload.lua` and two more in there, and LazyVim's starter
  leaves `example.lua`. `exact_` would delete all six on the next apply and take
  Omarchy's nvim theming with them.
- `dot_config/television/cable/` — the tv-channels external unpacks into the
  same target.
- `dot_local/bin/` — holds the chezmoi, mise and devsy binaries, none of them
  managed as files.
- `dot_claude/skills/` — holds `omarchy`, installed from outside this repo.

The test before adding `exact_` anywhere is `chezmoi apply --dry-run --verbose
<target>`: if it proposes a deletion, the directory has another writer.

### One numbering, not two

The `run_after_*` and `run_onchange_*` scripts look like two sequences and are
one. chezmoi treats `run_`, `onchange_` and `after_` as attributes, strips them,
and orders what is left — so `run_onchange_after_30-configure-devsy` and
`run_after_14-restore-secrets` sort against each other as `30-…` and `14-…`,
and every `run_after_1x` runs *before* `run_onchange_after_30`. Confirmed by
running four scripts with deliberately crossed prefixes and numbers against a
throwaway HOME, not inferred from the docs.

### Why the enable scripts are not `run_onchange`

The three that enable systemd user units — ssh-agent, update-check,
secrets-check — all skip when no user manager is running, which is right:
containers and CI have none. As `run_onchange` scripts that skip was permanent.
chezmoi records the hash the moment the script exits 0, and "no systemd here,
did nothing" exits 0 like anything else, so one apply from a session-less
context (a bootstrap over ssh, a first apply before the display manager has
started a session, a machine restored from a container image) meant those timers
were never enabled again — not on the tenth apply, not ever, until the script's
own contents changed.

Nothing surfaced it. The scripts print their skip to stderr on that one apply
and are silent forever after; `systemctl --user --failed` says nothing about a
unit that was never enabled; and `dotfiles-status` reports "the secrets check
has never recorded a run on this machine", which is true and reads exactly like
a timer that broke.

They are plain `run_after` now, the same call the host package script made for
the same reason. The cost is one socket probe and two idempotent `systemctl`
calls per apply — `enable --now` on an enabled unit is a no-op — and the gain is
that a machine which grows a session later finishes the job on its next apply.
`tests/enable-scripts-retry.bats` drives two real applies into one HOME, since
the bug lived in what chezmoi remembers between runs rather than in either
script.

Two consequences worth keeping in mind. Reading the prefixes as phases is wrong:
there is one pool, and the number is the only thing deciding order. And two
scripts must not share a number — `12-enable-secrets-check` and
`12-ensure-ssh-include` did, so their relative order came down to `a` sorting
before `s` in the part after the number. That is not an ordering anyone chose,
and it is not one anyone would notice changing. The second is `13-` now.

## Profiles

A machine is described by a *set* of profiles rather than a single label, and
`.chezmoitemplates/profiles` assembles it: `host personal linux` on the laptop,
`container typescript web linux` in a devcontainer for a TypeScript web app.
Anything that should not be installed or applied everywhere gates on one member:

```
{{ if contains " host " (includeTemplate "profiles" .) }}
```

A set rather than one value because the real distinctions are independent and
would otherwise multiply. Personal versus work is one question; host versus
container is another; which language a project wants is a third, and it belongs
to the checkout rather than to the machine. `personal-host`, `work-host`,
`ts-container`, `go-container` is that same information with the combinations
written out by hand, and every new axis doubles it.

Three sources, and which is which is the design:

| | Values | How |
| --- | --- | --- |
| detected | `host` / `container` | `.chezmoitemplates/is-container`, shared with `.chezmoiignore` |
| detected | `linux` / `darwin` | `.chezmoi.os` |
| asked once | `personal` / `work` | `promptStringOnce` in `.chezmoi.toml.tmpl` |
| environment | `typescript`, `web`, … | `DOTFILES_PROFILES`, set by a project's `devcontainer.json` |

Nothing a machine can work out about itself is ever asked. The one thing no
probe can answer — whether this is a personal or a work machine — is asked once
on an interactive init and remembered, and defaults to `personal`, so every
non-TTY apply (CI, `mise run verify`, `devsy workspace up`) lands somewhere sensible
rather than on an empty role. A work machine is a deliberate answer.

The set is assembled on every apply and never stored. That is what keeps the
environment half honest: a project edits `DOTFILES_PROFILES` and the next apply
reflects it, with no cached copy to go stale.

It is padded with a space at each end — `" host personal linux "` — so a caller
writes `contains " host "` and a profile named `ghost` cannot answer for `host`.
A gate that silently matches the wrong machine is worse than one that never
matches, and `tests/profiles.bats` pins that case specifically.

### What a work machine's vault holds

`gh hosts.yml` and `sugarrush config`, and nothing else. The `Work` vault has no
`sops age keys` and neither Devsy token, and four things had to agree about
that or the weekly report fills with faults nobody can act on:

1. the restore list restores two items there, five here;
2. the check derives what it *watches* from that same list, so it asks for two;
3. the offline-copy half of the check goes quiet, since it is entirely about the
   age key;
4. `dotfiles-status` says nothing about a backup, and `dotfiles-secrets-export`
   and `dotfiles-secrets-restore` are not installed at all.

Getting three of those four right is how a check starts crying wolf: a work
machine would report the age key missing every Sunday, correctly, forever.

**The marker, and why it is not a template conditional.** A restore line may
carry a fourth field naming the one profile it belongs to:

```sh
restore "sops age keys" "$HOME/.config/sops/age/keys.txt" 600 personal
```

The obvious alternative — wrapping the block in a template `if` — does not
survive `shellcheck`, which reads this file as shell and cannot parse a template
action at statement position. The lint that would have to be silenced is the one
that checks the file at all, so the gate moved into data the shell can read.

Two readers honour it: `restore()` skips a marked item on a machine without that
profile, and the check's derivation drops it from the watch list. That is a
duplicated rule, deliberately — the alternative is the check rendering the
script to find out, which makes a read-only reporter depend on chezmoi being
installed and on the source tree being present, neither of which it needs today.

### What goes where

The rule that decides a tag, in one line: **gate on what a thing belongs to, not
on what it happens to need.** Most things belong to no profile at all, and
untagged is the default to reach for — a terminal tool is wanted on every
machine, and the mise list is almost entirely untagged for that reason.

| Tag | What has it | Why |
| --- | --- | --- |
| none | the whole mise CLI list, ghostty, zsh, mosh/openssh, the YubiKey stack, bun, Obsidian, Spotify, Zen, Proton Pass, Claude Desktop, all the agent tooling | a machine of either kind is worse without it |
| `personal` | Discord, Signal, Proton VPN, PrusaSlicer, BambuStudio, chirp, winbox, rpi-imager, Tailscale + `run_after_21-ssh-over-tailnet`, moshi-hook + the herdr shim, `repos-sync` | belongs to one life: home hardware, a personal mesh, a personal repo list |
| `work` | Slack, Teams, Zoom, `jira-cli` | belongs to the other |

Three of those are worth their own sentence:

**Tailscale is `personal`, not `host`.** The tailnet is a personal network and
`run_after_21` opens sshd onto it. A work machine joining it has to be something
somebody decides, never something an apply does on its way past.

**moshi-hook is `personal`** for the same shape of reason: a paired phone can
approve tool calls and read what the agent is doing, which is a different
proposition on a machine an employer owns. Three places gate on it — the
external that fetches the binary, the script that starts the daemon, and the
`.chezmoiignore` entry for the shim — because leaving any one ungated leaves a
machine half-configured for something it should not have at all.

**`repos-sync` is `personal`** because its repo list is hardcoded. On a work
machine it is not a useless command, it is a command that does the wrong thing,
which is worse than its absence.

Proton Pass, Obsidian and Spotify are deliberately *not* tagged. A work machine
reads its own `Work` vault and still needs the app to get at it by hand; notes
and music do not change because the laptop did.

Where a gate lives depends on what stops the thing best. A package is a line in
one of three arrays in the host script. A file that should never land at all
goes in `.chezmoiignore` — `repos-sync` and the herdr shim take that route,
since a script that exists is a script somebody runs. A script that must exist
but do nothing renders `is_personal` and exits, which is why
`.chezmoitemplates/is-personal` exists at all: it yields a bare `true` or
`false`, and a `contains` call written at the site instead puts parentheses in
the rendered line that shellcheck cannot parse. That is the same reason
`is-container` is a template rather than a stat call in every script.

### The vault a machine reads

A work machine reads a **separate Proton Pass vault**, `Work`, and that is the
first thing a profile actually decides. Not the same vault with different items:
the bootstrap PAT is vault-scoped, so "same vault, different items" would put
the personal signing key, ssh auth key and gh token within reach of a machine an
employer can image, monitor or repossess. Two vaults, two PATs, no overlap.

The name is decided in `.chezmoitemplates/vault-name` and reaches its consumers
two ways, which is the only interesting part. Templates call it directly —
`signing-pubkey` builds its `pass://` URI from it, and the restore script is a
template too. The other three consumers are *not* templates: `proton-ssh-load`,
`dotfiles-secrets-check` and `dotfiles-secrets-export` are plain files, and
`mise run secrets-check` runs one straight out of the source tree, so making
them templates to interpolate a name would break how they are run and tested.

So chezmoi renders `~/.config/dotfiles/machine.env`, which carries the profile
set and the vault name, and those scripts source it. That file is also the
answer to a problem the container gate solved twice by hand: it is how *runtime*
code learns what kind of machine it is on, rather than re-probing for markers.

Every consumer falls back to `Dotfiles` when the file is missing, unreadable or
carries an empty name, and that is not defensive programming: the secret restore
runs from the same apply that writes the file, so a machine part-way through its
first bootstrap genuinely has no copy yet. An empty vault name would ask Proton
for items in a vault called `""` and report every one of them missing — a
failure that reads as "the vault is empty" rather than "the question was wrong".

`check-agreement`'s vault check inverted rather than relaxed when the second
vault arrived. It used to assert the tree named exactly one vault; it now
asserts **no script names one at all** — every `vault=` reads `DOTFILES_VAULT`,
every fallback equals what `vault-name` calls personal, `machine.env.tmpl` still
carries the variable, and `signing-pubkey` still calls the template. A hardcoded
name is the failure that matters here precisely because it keeps working on a
personal machine: it would only ever be caught on the work one, in the form of
reading the wrong vault.

**The trap worth knowing about.** `run_onchange_after_install_packages` re-runs
`mise install` when its *rendered* contents change, and it reads the tool list
with `include`, which returns the file **unrendered**. So a machine switching
from `personal` to `work` would get a different tool list applied while the
script's own contents never moved: no re-run, and the new profile's tools never
installed. That is the enable scripts' sticky skip arriving through a different
door, and it is why the profile set is part of what that script hashes.

Two things this deliberately does not do. It does not re-express the
`.chezmoiignore` gates in profile terms — they work, they are tested, and
`container` means the same thing in both; converting them buys nothing today.
And it does not put the split in mise: verified on 2026.7.10, mise reads only
`~/.config/mise/config.toml` globally — no `conf.d`, no `config.local.toml`, no
`MISE_ENV` layering — so chezmoi's apply-time rendering is the only seam there is.

## Packages

Two lists, split by *where* a tool is wanted rather than by what installs it:

| | Where | Goes in |
| --- | --- | --- |
| CLI / TUI tools | host **and** devsy containers, unless gated by a profile | `dot_config/mise/config.toml.tmpl` |
| Desktop apps | host only | `run_after_20-install-host-packages.sh.tmpl` |

Most of the mise list is untagged, and that is the default to reach for: a TUI
is wanted inside a container as much as on the host, and a CLI on a work machine
as much as on a personal one. `jira-cli` is the first exception — a work
machine's issue tracker, of no use anywhere else.

Anything that runs in a terminal belongs in mise, even when a distro package
exists — `yazi` is in Arch's `extra` and `sugarrush` has its own AUR package,
but both are TUIs, wanted inside a container as much as on the host, and a
container has no pacman. mise pins versions and Renovate bumps them; the host
list is unpinned and tracks whatever the distro ships.

Ghostty only looks like it breaks that rule: it runs in a terminal because it
*is* the terminal, and it needs a display, so it's a desktop app. Which terminal
`Super + Return` opens is a separate question, answered by
`dot_config/xdg-terminals.list` — Ghostty first, Alacritty second so the binding
still works on a fresh machine in the window between chezmoi writing files and
the package step running.

`zsh` is a real exception rather than an apparent one: a login shell has to be
listed in `/etc/shells` and already be running before anything gets far enough to
activate mise, so mise can't be what provides it. The host script also sets it as
the login shell, once the package is installed. `setup` tries that too, but on a
fresh machine it runs *before* zsh exists, so its check no-ops — the package step
is what actually lands the change.

### Pruning on evidence

The tool list is pruned by asking atuin how often something is genuinely reached
for, remembering that many tools are invoked indirectly (`bat` through the `cat`
alias, `fd` and `rg` through tv channels, `delta` through git, `rtk` through the
Claude Code hook) and that a count of zero for those means nothing. `superfile`
and `kubeconform` left that way — the first a second file manager next to `yazi`
splitting eight invocations across ~1200 commands, the second already pinned by
the one project that uses it.

The same evidence drove aliasing three coreutils replacements over the commands
they replace (`du`→`dust`, `df`→`duf`, `top`→`btop`): an audit found the aliased
tools (`cat`, `ls`) used 144 times between them while the unaliased replacements
sat at one or two apiece, because using them meant remembering a new name.
Aliases apply only to interactive shells, so `du -sh` in a script still runs
coreutils. `sd` and `gping` are left alone deliberately: `sd` takes entirely
different arguments from `sed`, and `gping` plots a graph rather than standing in
for `ping`.

### The host script's shape

It is deliberately a plain `run_after`, not a `run_onchange`: chezmoi records a
`run_onchange` script's hash as soon as it exits 0, so a run that skipped — no
TTY for sudo, no package manager — would be remembered as done and never
retried. Running every apply costs one `pacman -Q` per package and lets a later
interactive apply finish the job.

It installs nothing when `/.dockerenv` or `/run/.containerenv` exists, when
there's no `pacman` on `PATH`, or when sudo needs a password with no TTY to ask
on. The container test lives in `.chezmoitemplates/is-container`, shared with the
devsy external and `.chezmoiignore`, so the gates can't drift apart.

AUR entries need `yay` or `paru`; without either they're skipped and the repo
packages still install. Failures are reported and the apply continues — one
broken PKGBUILD shouldn't block everything else, and the next apply retries it.

AUR builds run on a **system-only `PATH`**. mise's shims sit ahead of `/usr/bin`,
so a PKGBUILD calling `python` would otherwise get a mise-managed interpreter
that can't see the pacman `makedepends` it just declared — and a build that
survived that would bake mise paths into the packaged files.

A few packages need a group membership they can't grant themselves (chirp needs
`uucp` to open `/dev/ttyUSB*`). Those are listed in `PACKAGE_GROUPS`, applied
only when the package is actually installed, and take effect on the next login.

### Saying it once, not never and not always

`proton-ssh-load` runs from the shell rc on every terminal that finds a live but
empty agent, with `--quiet`, so a successful load does not print at every
prompt. That silence used to cover the failures too, and a terminal where ssh
has no keys and nothing says why is how you end up debugging a push instead of
running one command. The obvious fix — always warn — is the one the `--quiet`
flag exists to prevent, and three tests were written to stop exactly that.

So the message is said at most once per boot. The marker lives in
`$XDG_RUNTIME_DIR`, chosen because the OS clears it: there is no cleanup to get
wrong, no stale marker outliving the problem, and a reboot earns the message
again — which is right, because a reboot is when you have forgotten. Where there
is no runtime dir at all (a container, a stripped environment) it warns every
time rather than never; those callers are not the rc and not on a per-prompt
path, so repeating is the safe direction to fail in.

Note for anyone testing this: the marker path comes from the environment, so a
test that does not override `$XDG_RUNTIME_DIR` writes into the developer's real
`/run/user/$UID` and every case after the first silently takes the
already-warned branch. Redirecting `HOME` does not cover it — the same trap as
`XDG_STATE_HOME` in the secrets-export tests.

### The shell rc is a latency budget, not just a caller

The same rc path makes up to three network round trips to Proton — `info`, the
`login` from the cached token, and the `ssh-agent load` — and none of them had a
bound. A Proton that was down, a captive portal, a half-up VPN: every new
terminal stalled for as long as the TCP stack cared to wait, with nothing on
screen to say why. The failure is invisible in exactly the way that matters,
because the thing it delays is the prompt you are waiting for.

So each call goes through `timeout`, and the bound is an option rather than a
constant: 30 seconds by default, for a person who typed the command and can see
it working, and `--timeout 5` from the rc, where nobody opening a terminal is
waiting on their SSH keys. Where `timeout` is absent the calls run unbounded,
which is where this started — nothing is lost by degrading to it.

A timed-out call is told apart from a failed one, and that distinction is the
whole reason the exit code is captured rather than passed through. `timeout`
exits 124; every other non-zero exit from `pass-cli login` means the token was
*refused*, which retires the cached copy and re-asks. An outage must do neither
— a call that never got an answer has not been rejected — so 124 warns once per
boot, gives the terminal back, and stops the run rather than spending the same
wait again on a question the network will not answer either.

### A redirected HOME is not an isolated one

That trap has now been walked into three times, in three suites, and it is worth
stating as a rule rather than as three separate notes. Every `XDG_*` variable
this desktop exports **outranks `HOME`**: a script that resolves a path through
`${XDG_DATA_HOME:-$HOME/.local/share}` reads the variable first, so a test that
sets only `HOME` reaches straight past its own fixture into the real machine.

The three, each found after it had already been writing for a while:

| Suite | Variable | What it reached |
| --- | --- | --- |
| secrets-export | `XDG_STATE_HOME` | the real backup manifest |
| proton-ssh-load | `XDG_RUNTIME_DIR` | the real warn-once markers, silencing later cases |
| repos-sync | `XDG_DATA_HOME` | the real zoxide database — every fixture path, in the picker |

So a runner that redirects `HOME` clears the `XDG_*` set with it, `env -u`, and
a suite that has a reason to keep one says which and why. `mise run verify`
already did this for `chezmoi` and named the reason; the test suites are the
same problem one layer down.

## Shell keys: who owns what

Five pickers coexist because they reach different things: `cd` (zoxide) jumps to
a directory you already know by name, `Alt-C` descends into one you have never
visited, `Ctrl-T` puts a path on the command line rather than changing directory,
`Ctrl-F` switches tmux sessions rather than directories, and `Alt-Y` (yazi) is
for looking around. That last one earns its place from the arrive-look-peek loop
— an audit counted 89 bare `ls` and 48 `cat` against 145 name jumps, and a file
manager with previews collapses the first two without touching the third. `y`
goes through zoxide's `cd` rather than `builtin cd`, so directories reached by
browsing feed the frecency that `cd`, `Alt-C` and `Ctrl-F` all read from.

`Ctrl-R` used to be fzf's; atuin owns it and `Up` exclusively now — nothing else
in either rc file binds either key. fzf itself stays installed regardless,
because zsh's completion menu (fzf-tab) is built on it.

Bash keeps fzf's `**<TAB>` path-completion trigger because `dot_bashrc` sources
the *completion half* of `fzf --bash` and nothing else. Sourcing the whole thing
would also install fzf's `Ctrl-T`, `Alt-C` and `Ctrl-R` bindings; tv and atuin
override most of those, but atuin only binds `Ctrl-R` in the emacs and vi-insert
keymaps, so fzf's would survive in vi-command and `Esc` then `Ctrl-R` would open
the wrong history search. The completion half needs one variable (`__fzf_awk`)
from the other half, which `dot_bashrc` sets itself. The tv widgets are bound
across all three keymaps for the same reason.

### bash history, atuin and `ignorespace`

bash-preexec rebuilds each command from `builtin history 1` to feed
preexec/precmd hooks, so a command kept out of the history list is invisible to
it. Its installer works around that by rewriting `HISTCONTROL` to drop
`ignorespace` at the first prompt — which is why `dot_bashrc` re-asserts the
setting from a precmd hook rather than once at startup: a one-shot export runs
before that rewrite and gets clobbered.

Only `ignorespace` is restored, deliberately dropping `ignoredups`. A
leading-space command is absent from the history list, so bash-preexec's DEBUG
trap resolves `history 1` to the *previous* command and re-fires every preexec
function with stale text. The guard beside atuin's init detects that by checking
whether the history number advanced — but `ignoredups` also withholds a genuine
repeat from the list, advancing the number exactly as little. With both rules
active the guard cannot distinguish "same command twice" from "phantom re-fire",
and every real repeat would silently lose its atuin entry.

The cost is adjacent duplicates in `~/.bash_history`, which zsh's
`hist_ignore_dups` would never produce. Acceptable because atuin owns `Ctrl-R`:
bash's history file is no longer what gets searched, only what the DEBUG trap
reads, and atuin's database is unaffected by `HISTCONTROL`.

### Television channels

Channels come from a pinned archive external rather than `tv update-channels`, so
the host and a container see the same set and Renovate bumps them with everything
else. Several are host-only in practice: `pacman-packages`, `systemd-units`, the
`docker-*` pair and `tldr` have nothing to list inside a container, and the
`k8s-*` channels need a `kubectl` on PATH, which comes from a project's own
`mise.toml`. An empty channel there is the tool missing, not the channel broken.

Three channels in the `Ctrl-T` list — `bash-history`, `git-diff` and `text` —
come from tv itself rather than that set: tv compiles ten defaults into the
binary, and only a same-named channel file can override one.

Two channels are local rather than upstream's. `alias` is a faster rewrite of one
that shipped, and `atuin` has no upstream equivalent: it searches atuin's
database instead of a history file, cycling with `Ctrl-S` between all history,
this directory only, and commands that actually failed. The preview shows when a
command last ran, how it exited, and where. Imported history predates that
bookkeeping and shows `exit=-1` / `unknown`, which is the import having no such
data rather than a failure. `Ctrl-R` is still atuin's own TUI, which does filter
modes, time syntax and stats better than a channel can; the channel is for
reaching history without leaving the picker that is already open.

## Secrets

Everything secret lives in the **Dotfiles vault in Proton Pass**. The repo holds
no ciphertext, no age identity and no `encrypted_` files.

It did not start there. Secrets were `.age` blobs decrypted at apply time by a
`run_before` script, with a YubiKey PIV identity as the primary recipient and a
passphrase-protected file identity as backup. That design had one property this
one does not — it needed no account, no network and no session — and one flaw
that eventually decided it: **unlocking the identity required a controlling
TTY**. Every non-interactive apply, meaning every timer, script and agent-driven
run, skipped every secret and printed "run this again from an interactive
shell". A machine could sit for weeks with stale secrets and a green apply.

A scoped access token has no TTY requirement, so unattended applies derive
secrets exactly like interactive ones do wherever a token is already reachable —
from the environment or the on-disk cache. `run_after_14-restore-secrets.sh.tmpl`
fetches each item on every apply and rewrites the target only when it differs,
which also means rotating a secret in the vault propagates without touching this
repo. The one case that still splits the two: a machine with no token anywhere.
There, `proton-ssh-load --prompt` lets an interactive apply ask for it on the
terminal and derive secrets anyway, while an unattended apply — which must never
block on a prompt — still cannot.

**What the change costs, stated plainly:** the token is cached at
`~/.config/pass-cli-bootstrap-pat`, mode 0600. Disk access alone is now enough to
read the vault, where before it took the YubiKey or the passphrase. That is not
a side effect to be papered over — it is the mechanism that makes non-interactive
work, and accepting it was the decision. The mitigations are that the token is
scoped `viewer` on one vault, is revocable, and expires; the age identity was
none of those things.

The second cost is concentration. Proton now holds the SSH keys, the file
secrets and the recovery path, so a lockout — forgotten password, lost 2FA
device, account issue — takes all of it at once. An offline copy of anything
that cannot be re-issued is the only thing that closes that.

That sentence used to end "and nothing in this repo can do it for you", which
was true and useless: it addressed a human's memory, weekly, forever.
`dotfiles-secrets-export` is the mechanism behind it now.

Three decisions in it are worth stating, because each had an alternative that
looks simpler and is wrong:

**It exports one item, not the vault.** Only `sops age keys` is unreissuable —
a new age key can be generated, but nothing already encrypted to the old one
opens again. Every other item can be revoked and re-minted, and copying them
offline would make the copy bigger, more dangerous to lose, and no more useful.
The list is declared rather than derived, because "can this be re-issued" is a
judgement about each secret, not a fact about the code.

**It is passphrase-encrypted, and refuses to run without a terminal.** `age -p`
has to ask. An export that could run unattended would need its passphrase
stored somewhere, and the only somewhere available is the vault it exists to
survive the loss of. The refusal is the design, not a limitation.

**Staleness is a fingerprint mismatch, not an age in days.** The manifest
records the *public* half of the age key — derivable from the private one,
useless to an attacker, and safe to leave in cleartext in `~/.local/state`. The
weekly check derives the same value from the vault through a pipe (no private
key touches disk, in either direction) and compares. So the backup medium never
has to be plugged in, and an untouched key means a two-year-old copy is still a
good copy. A check that nagged about calendar age would only teach you to
ignore it — which is the failure mode of the sentence it replaced.

Failure handling is deliberately conservative: a fetch that errors or returns
empty leaves the existing file untouched. A stale secret is recoverable; a
truncated one silently breaks whatever reads it. `mise run secrets-check` exists
because nothing else exercises the restore path — a renamed item or a lapsed
grant is invisible until the day a machine is rebuilt — and it reports byte
counts rather than contents.

Containers are outside all of this. They have no `pass-cli` and no session by
design: git uses the forwarded ssh-agent, and the Devsy token arrives as an env
file passed by the wrapper on the host.

### Why the check keeps growing sections

`dotfiles-secrets-check` verifies item readability and template rendering
separately because they are different code paths, and only checking one has
already hidden a real fault. Every section added since is another instance of
the same shape — some claim that looks implied by an earlier one and is not:
the ssh keys load, an offline copy exists and is current, the bootstrap PAT has
not expired, the devsy token is still accepted by GitHub. Reading a secret out
of the vault proves none of those. The first instance: `secrets-check` reported all
eight vault items readable at the same moment `chezmoi apply` was failing on a
stale `pass://` share id — the item existed and could be fetched by title, but
the template referencing it by share id could not resolve. Item readability
said nothing about whether a template could render.

The second instance was narrower, and is what this repo's item list being
*derived* rather than hand-kept now fixes: `secrets-check` used to test
`git signing key` by reading its `private_key` field, while
`.chezmoitemplates/signing-pubkey` reads `public_key` from that same item. The
two fields are independent — deleting `public_key` alone would have left the
item check green (the item is still readable, on the field the check happened
to use) while `allowed_signers` quietly stopped being generated. Checking a
field is not the same as checking the field a consumer actually reads, which
is why the render half exists rather than stopping at "the item is there" —
and why the item list is now derived from the `pass://<vault>/<title>/<field>`
URIs the templates themselves use: `secrets-check` reads `public_key` for
`git signing key` today because that is the field `signing-pubkey` actually
calls, not a hand-kept guess that can drift from it.

### Comparing keys, not lines

`allowed_signers` carries two entries: the retired signing key bounded with
`valid-before`, and the current key unbounded. The second is skipped when the
two are the same key, because emitting the retired key again without a bound
hands straight back the forgery window the first entry exists to close — and
that matters here more than it would in most repositories, since the retired
key's private half is in this repository's public history, age-encrypted to an
identity whose own private half sat at the repository root behind a single
passphrase.

That guard compared whole strings, and so never fired. The two sources of the
current key disagree about the trailing comment: the agent fallback in
`.chezmoitemplates/signing-pubkey` strips it (`print $1" "$2`), while the
vault's `public_key` field carries it. So on any machine reading the vault —
which is every machine that has a Proton session, meaning the normal case —
the comparison was

    ssh-ed25519 AAAA… git-signing   ≠   ssh-ed25519 AAAA…

and the retired key went out a second time with nothing bounding it. Silently,
on every apply, for as long as the rotation stayed unfinished. Found
28 August 2026, and it had been that way since the entry was added.

The comparison is on key material alone now — type and base64, never the
comment. The general shape is worth keeping in mind wherever this repo compares
two strings that came from different places: a key, a path and a version each
have exactly one canonical form and several textual ones, and the guard has to
name which one it is comparing. A guard that silently never fires is worse than
no guard, because the entry above it reads as protected.

`tests/allowed-signers.bats` pins it, and pins it by mutation: reverting the
template to the whole-string compare turns two of its cases red on the
two-line output, rather than on a symbol that stopped existing.

The half that is not code: the vault still holds the retired key. Until it is
rotated, the choice is between unverifiable recent history and a boundary moved
forward, and a boundary in the present protects very little — backdating a
commit is trivial. Rotate.

### Why SSH keys are counted, not named

`secrets-check` used to assert three SSH item titles by name, the same way it
checks every other vault item. That tested something no code relies on:
`proton-ssh-load` runs `pass-cli ssh-agent load --vault-name Dotfiles`, which
selects items by *type*, never by title, so a title list was an independent
assertion about vault contents rather than something derived from a consumer.
It raised a false alarm whenever a key was renamed in the vault while
`proton-ssh-load` carried on working unaffected.

`pass-cli ssh-agent debug --vault-name Dotfiles` answers the question
`proton-ssh-load` actually depends on — how many usable SSH keys are there —
without touching the agent, which matters because this script must never
mutate anything. Its report also lists every other item in the vault as an
"invalid" SSH key (a Note is not an SSH key item, a trashed item is trashed)
purely because the vault holds every secret this repo has, not just the SSH
keys; `secrets-check` treats that as expected noise and only escalates a
`Reason:` outside those two shapes — with one exception: a trashed item whose
type *is* SSH Key still faults. Trashing an item is one click, and is the
likeliest way a key actually gets lost, so the one case where "trashed" and
"was a key" coincide is exactly the signal the general allowance would
otherwise bury. `secrets-check` reads the item's type off the same "•
title (Type)" line the report prints above each `Reason:`, not off the
reason text itself, since "Item is trashed" alone can't tell an ssh key apart
from any other trashed item.

The accepted cost: a key swapped for a different one keeps the count at 3 and
passes. That is right, not a gap — `ssh-agent load` would load the
replacement exactly as well, so a title-based check would have reported a
failure `proton-ssh-load` never had.

### A run that dies has to say so where something can read it

Everything `dotfiles-secrets-check` reports is ephemeral except the record it
writes to `$XDG_STATE_HOME/dotfiles/last-check`. The toast is gone the moment
you look away and never appears at all when the timer fires outside a graphical
login; `systemctl --user --failed` is durable but answers only "did the last run
fail", and a unit that has stopped running is indistinguishable there from one
that runs and passes — both are absent. `dotfiles-status` reads the record to
tell those apart, so anything that leaves the record wrong defeats the whole
mechanism.

The EXIT trap was the hole. It fired `alarm()` and stopped there, so a run that
aborted before its summary — an unguarded command dying under `set -e`, a killed
process — notified through the one channel that reaches nobody during an
unattended run, and left the *previous* run's `result=ok` in place. A check that
crashed every week read as healthy until the record went stale ten days later.
The trap now records the fault before it alarms: a run that died is a fault
about itself.

Testing that needs a real abort rather than a simulated one, and the script is
guarded thoroughly enough that there is exactly one unguarded call left to
break: `date -u +%s`, in the PAT expiry arithmetic. `tests/helpers.bash` fails
that one call under `DATE_EPOCH_FAILS`, scoped to `+%s` so `record_status` can
still stamp its own date while the run is dying. If a future change guards it,
the test stops crashing the script and fails loudly on its "it really did die"
assertion rather than passing vacuously.

### Reading Proton Pass from a template

`pass-cli` is a checksummed external rather than a mise pin, because Proton
publishes it from `proton.me` and it is not in the mise registry — so it follows
`.chezmoiexternals/k9s.toml`: a pinned URL plus a `checksum.sha256`. Bumping is
manual and Renovate is deliberately not wired up, since a version bump without
the matching hash produces an external that fails its own checksum on every
apply. Both values come from
`https://proton.me/download/pass-cli/versions.json` and have to be read as a
pair.

Two rules govern calling it from chezmoi, and both were learned the hard way.

**Every call must be able to fail.** chezmoi's `output` aborts the *entire*
template on any non-zero exit, and `protonPass` does the same on any `pass-cli`
failure. An unguarded call therefore breaks apply everywhere the binary or
session is absent — every container, and CI. The `sh -c … || true` wrapper is
what keeps the exit status at 0, which is the very failure the gate exists to
prevent; `.chezmoitemplates/has-proton-session` uses the `&& echo true || echo
false` form of the same trick, and `lookPath` returns `""` rather than failing
when the binary is missing.

A gate on *whether a session exists* was not enough, and
`.chezmoitemplates/signing-pubkey` is where that showed. It gated `protonPass`
on `has-proton-session`, but a live session says nothing about one particular
item: a renamed item, a renamed field, a lapsed share or a transient 422 each
still aborted the whole apply over a git config file that has a perfectly good
fallback in the agent. `protonPass` offers no escape hatch — there is no way to
catch its failure in a template — so that template now reads the vault through
`pass-cli` inside a guarded `output` call instead, and an unreadable signing key
costs the signing key and nothing else.

That has a knock-on worth knowing: `dotfiles-secrets-check` used to find
Proton-backed templates by grepping for the literal string `protonPass`, which
stops being a marker the moment a template reads the vault another way. It now
greps for the `pass://` URI shape, which is also where half one derives the item
list from — one definition of "this reads Proton Pass", serving both halves. So
a template referencing the vault must keep naming a `pass://` URI even when it
does not call `protonPass`; `signing-pubkey` splits its vault, title and field
back out of that URI rather than spelling them out as flags, which is what keeps
it inside the health check.

**Secrets are written by scripts, never by template files.** A guarded template
file is quietly destructive: when the gate is false it renders empty, and
chezmoi responds by *removing the target*. One apply with a session and one
without deletes the secret from `$HOME`. `run_after_14-restore-secrets.sh.tmpl`
therefore writes files from a script, leaving anything it cannot fetch alone.
The only template-side use is `.chezmoitemplates/signing-pubkey`, which yields a
*public* key — safe to be absent, and its absence deliberately makes the next
commit fail rather than go unsigned.

Containers and CI never have a session, which is why nothing they need comes
from Proton: git there uses the forwarded ssh-agent, and the Devsy token
arrives as an env file from the host.

## Dev containers

### Arch, not Debian

Two reasons. It matches the host, so package commands and versions are the same
either side of the container boundary. And `debian:trixie` ships no
`libatomic.so.1`, which mise's prebuilt node links against — on Debian
`mise install` failed on node and failed the whole `chezmoi apply` behind it.

The cost is that the image is built from a `Dockerfile` rather than pulled: the
`common-utils` and `git` devcontainer features accept debian, rhel and alpine
only, and exit with `Linux distro arch not supported`. The Dockerfile covers what
those features were actually relied on for — the `dev` user, the sudoers entry,
zsh, generating the `en_US.UTF-8` locale that `dot_zshrc` expects, an `openssh`
client, and a `~/.local/bin` PATH entry. The rest of what `common-utils` bundled
(`bash-completion`, `wget`, `rsync`, an editor, `man-db`, `tree`) is not
reproduced; the mise tool list covers what this setup actually uses.

`openssh` is required, not optional: Arch's git only optdepends on it, Devsy
clones over SSH inside the container, git commit signing shells out to
`ssh-keygen`, and the ssh-agent liveness check needs `ssh` to exist to tell a dead
agent from a missing binary. Without it the dotfiles clone fails with exit 128.

There is deliberately **no compiler**. `base-devel` and `python` used to be
required because `gemini-cli` pulled `node-pty`, whose install script is an
unconditional `node-gyp rebuild` — no prebuilt binary exists for any node
version, so every bootstrap compiled it. Dropping that tool removed the only
thing on the list that builds from source. Add `base-devel` back in a project's
own copy if it needs to build.

mise is installed from Arch's repos rather than as a feature because
`postCreateCommand` runs before Devsy clones the dotfiles — as do
`postStartCommand` and `postAttachCommand` — so the pinned `~/.local/bin/mise`
this repo installs does not exist yet when `post-create.sh` runs `mise install`.
Interactive shells still use the pinned one, because `dot_zshrc` prefers it
explicitly.

### Host-side configuration

`run_onchange_after_30-configure-devsy.sh.tmpl` drives the `devsy` CLI rather
than managing Devsy's `config.yaml` in its home directly, because Devsy writes that file
itself — the provider's `initialized` flag and creation timestamp are its own
bookkeeping. A managed copy would be reverted on every apply and show as
permanent drift.

It sets `DOTFILES_SCRIPT=setup` explicitly. Left empty, Devsy guesses — probing
`install.sh`, `install`, `bootstrap.sh`, `bootstrap`, `script/bootstrap` and
`setup.sh` before it reaches `setup`, logging a `Failed to make install script …
not found` line for each miss. Those are all scripts this repo has deliberately
never had, so the six failures reported nothing and only buried the lines that
mattered.

### The GitHub token gap

A cold bootstrap needs a GitHub token. mise resolves a version through the GitHub
API for every `github:`, `vfox:` and `pipx:` tool, and unauthenticated that is 60
requests an hour per IP — less than this repo's tool list, so a cold container
fails partway through with `rate limit exceeded` and takes the whole apply with
it. The host is unaffected because `gh` is authenticated there; a container has
no `gh` session, because `hosts.yml` comes from the vault and containers get
nothing from Proton at bootstrap. The one exception came later: a read-only
agent token for the `Agents` vault, passed into the running workspace so Claude
Code and Codex can read it the way Proton intends agents to, with a reason on
each read. The token is usable by anything in the workspace until it expires or
is revoked, so the wrapper passes it only to the projects listed in
`home/dot_config/private_devpod/agent-projects`, and to none when the source is
not a local directory. The list holds host paths, not repo names: a container can
rewrite its project's `.git/config`, so a remote does not prove which project it
is. The per-project GitHub token still keys on the remote.

A container has no keyring, so `pass-cli` there needs
`PROTON_PASS_KEY_PROVIDER=fs`, which keeps the session key in the session
directory. Codex's own sandbox (bubblewrap) cannot create namespaces inside a
devsy container, so Codex reaches `pass-cli` there only with a command run
outside that sandbox.

So `~/.config/devpod/dotfiles-env` holds a **fine-grained** PAT as
`MISE_GITHUB_TOKEN`, and `~/.local/bin/devsy` — a managed wrapper script — hands
that file to `devsy workspace up --dotfiles-script-env-file`. The token carries no
permissions beyond public-repository read, because mise needs it only for the
rate limit — a container that leaks it leaks public-read quota and nothing else.

### Git in a container uses SSH, not a token

The PAT above is scoped to nothing on purpose, which also means it cannot push.
The obvious next step — hand the container the real `gh` token — was built and
then thrown away, because Devsy materialises workspace env as
`/etc/envfile.json` **mode 0644 inside the container**: every process and every
user there could read a token that can push to every repo the account can. A
dependency's postinstall script is enough.

Forwarded SSH avoids the exchange entirely. Devsy turns on
`SSH_AGENT_FORWARDING` by default, and a spike confirmed that a container with
**no token at all** can clone private repos, push (verified with
`git push --dry-run`, which GitHub accepts or rejects on real authorisation),
and sign commits with the host's signing key — the agent socket is all it gets,
so nothing is stored and nothing survives the session.

The one thing missing is that agent forwarding only helps *SSH* remotes, and
project remotes are HTTPS. Inside a container that fails with `could not read
Username for 'https://github.com'`, because the `gh` credential helper has no
authenticated `gh` to ask. `dot_config/git/config.tmpl` therefore rewrites
github HTTPS URLs to SSH **inside containers only** — on the host, HTTPS plus
the helper already works and is what `gh repo clone` produces.

What forwarding does *not* cover is the GitHub API: SSH cannot authenticate it,
so `gh pr create`, `gh api` and the MCP server still need a token. That is what
`~/.config/devpod/project-tokens` is for — `/host/path/of/project=token`, mode 0600,
keyed on the host directory because a container can rewrite its project's
`.git/config`, restored from a single shared vault note and consulted by the wrapper for the
workspace being started. "Single shared note" is a cost, not a detail: every
machine that applies with a Proton session receives *every* entry in it, not
just the ones it minted, so a token scoped to one host's project now sits at
0600 on every other host too. That spread was accepted deliberately, in
exchange for the property a per-machine file cannot offer — a revoked token
disappears from every machine on its next apply instead of lingering wherever
it was typed in by hand. Each entry should be a fine-grained PAT limited to
that one repository. The 0644 exposure still applies to whatever is passed,
which is exactly why it is one repo's worth rather than the whole account's.

Keying is on the **push** remote, not the directory name: a Home Assistant
checkout pushes to your fork, and the fork is what you can mint a token for
without anyone's approval. Org-owned repos are the awkward case — fine-grained
PATs there need the org to permit them and usually an admin to approve each one;
where that is refused, a per-repo deploy key in the host agent gets pushes
working with no token at all.

The lookup tolerates surrounding whitespace, which strictness would not have
bought anything. Once the file comes from a vault note it is authored in a web
textarea, where a leading space is invisible — and the resulting failure is
silent, because `devsy workspace up` succeeds, the container comes up, and only `gh`
fails inside it with a credentials error pointing at GitHub rather than at a
space in a note. The parse splits on the first `=` so a value containing one
survives, and skips lines without an `=`, which drops blank lines.

Two things the forwarding does cost. Every key in the agent is usable from
inside the container while it is connected — the GitHub key, the AUR key and the
signing key — so a container can sign commits as you, though it cannot steal the
keys. And `devsy workspace ssh --command` runs a non-login shell without mise activated,
so `gh` is not on `PATH` there; that is a PATH artefact, not an auth failure.

### Why the wrapper is an executable and not a shell function

It was a `devsy` function in both rc files first, and that version only ever
worked from an interactive shell. `bash -c`, `zsh -c`, scripts, timers and agent
tool calls do not source rc files, so none of them got the token: they fell back
to the anonymous 60/hour quota and failed only on the days it was already spent —
with a `403` from mise that points at GitHub, not at the missing flag. Devsy has
no context option to persist the flag either (v0.6.15 exposes `DOTFILES_URL` and
`DOTFILES_SCRIPT` and nothing else), so the flag has to be added per invocation
by something every caller goes through. That is a file on `PATH`.

The binary therefore moved to `~/.local/libexec/devsy`, off `PATH`, and the
external writes it there; `~/.local/bin/devsy` is the wrapper and `exec`s it.
`~/.local/libexec/dot_keep` exists solely so chezmoi creates that directory — an
external cannot create its own parent, and without it the apply fails with
`stat …/.local/libexec: no such file or directory`. The wrapper is ignored inside
containers and on non-linux-amd64 platforms via the same two templates that gate
the external, so the two cannot drift apart.

The wrapper walks the arguments rather than just checking `$1`, since devsy is a
cobra CLI and flags are legal anywhere (`devsy --debug workspace --ide vscode up .`
is valid). It skips every value-taking flag — the six globals and the value-taking
flags of `workspace up`, taken from its `--help` — and treats the first two
non-option tokens as the command path (`workspace up` or `ws up`) and the third as
the source. Only that path gets the env flags; `workspace list` and the rest pass
through untouched. A future flag that takes a separate value but isn't in the list
would be misread as the source, which the token lookup refuses rather than guess.
`~/.local/libexec/devsy` runs the binary unwrapped, and a
machine with no token file yet passes straight through.

The token's liveness *is* checked now, and it was worth closing: a lapsed PAT
used to look exactly like the original bug — `devsy workspace up` dying partway through a
build with `rate limit exceeded` — while every local check stayed green, because
"the vault still hands the token over" is not the same claim as "GitHub still
accepts it". `dotfiles-secrets-check` asks GitHub directly.

The trap in asking is worth recording, because the obvious version of this check
does not work. `/rate_limit` answers **200 to anonymous requests too**, so the
status code proves nothing: a header that was dropped or ignored would read as
success. The rate limit in the response is what discriminates — 60 anonymous,
5000 authenticated, whatever the token's scopes — and that endpoint costs no
quota to ask. The header goes in through a `curl --config -` on stdin, never
`-H`, for the same reason `proton-ssh-load` refuses
`--personal-access-token`: an argument is visible in `ps`.

An unreachable github.com is reported as a skip rather than a failure. Every
other check in that script needs only Proton, so calling the token bad because
GitHub was down would be a lie of the kind that teaches you to ignore the line.

One limit remains, and it is not fixable here: this covers the dotfiles
bootstrap only — a project whose own `mise.toml` pulls `github:`/`vfox:`/`pipx:`
tools can still exhaust the anonymous quota in its `postCreateCommand`, which
runs before Devsy clones the dotfiles and before this token is in scope.

### Quiet bootstraps

The same `up` gets `MISE_QUIET=1`, secret or not. A cold bootstrap otherwise
prints well over a hundred lines of mise install progress through Devsy's
logger; `MISE_QUIET` drops that and keeps the errors — a failing install still
prints `mise ERROR …` and exits non-zero. Deliberately not devsy's own
`--silent`, which suppresses everything short of a panic, including the
`Execution of ./setup was unsuccessful` line that is how a broken bootstrap
announces itself.

`CXXFLAGS=-w` goes along with it. Nothing on the tool list builds from source
today, so this currently silences nothing. It stays because the next tool that
does compile will otherwise dump upstream gcc warnings into every bootstrap, and
`-w` drops warnings only: a real compile error still prints and still fails the
build.

## Co-owned configuration files

Some files under `$HOME` are written by both this repo and by the program that
reads them: Devsy appends a `# Devsy Start <workspace>` … `# Devsy End` block
to `~/.ssh/config` per workspace, and Claude Code writes runtime keys like
`agentPushNotifEnabled` into `~/.claude/settings.json` that this repo has never
heard of. Managing either file the ordinary way — as a static, fully
chezmoi-owned target — means every `chezmoi apply` overwrites whatever the other
writer just wrote, silently reverting it. There are three answers depending on
what the other writer's file supports.

**Own a fragment beside it** when the file supports an include mechanism.
`~/.ssh/config` is deliberately unmanaged; chezmoi owns
`~/.ssh/config.d/10-dotfiles.conf`, and `run_after_13-ensure-ssh-include.sh`
asserts that the real config has an `Include config.d/*.conf` line pointing at it
— prepending one if it's missing or placed below a `Host`/`Match` block — and,
the first time it has to rewrite the file, also migrates away the old three-line
`AddKeysToAgent` block the fragment supersedes. Devsy's blocks live below,
untouched. That script runs on every apply rather than only on `run_onchange`,
because it's re-asserting an invariant about a file chezmoi can't diff: if
something later removed the Include line, a `run_onchange` script would only ever
check once and never notice.

**Merge** when there's no include mechanism and the two sets of keys have to
share one document. `~/.claude/settings.json` has no notion of fragments, so
`dot_claude/modify_settings.json` is a `modify_` script: chezmoi feeds it the
file's current on-disk contents on stdin, and whatever it prints on stdout
becomes the new file. The merge is shallow and managed-wins — `jq -s '.[0] +
.[1]'` with the on-disk contents first — so `enabledPlugins` and
`extraKnownMarketplaces` are replaced wholesale while an unrecognized top-level
key like `agentPushNotifEnabled` passes through untouched.

Being the sole authority over `enabledPlugins` means the baseline is where plugin
state is decided, not `/plugin` — a plugin re-enabled interactively is reverted
by the next apply, so a lasting change is an edit to `modify_settings.json`. The
baseline pins the same way for `skillOverrides` and `permissions.defaultMode`,
which is set to `auto`: routine per-action approvals go to the safety classifier
instead of prompting. That one has to be user-scope — an `auto` default mode in a
project's own settings is ignored as repo-controllable — and it can't lock anyone
out, since an unavailable auto mode falls back to prompting.

**Don't manage it at all** is the third answer. Devsy's `config.yaml` in its home is
entirely Devsy's own bookkeeping, so chezmoi doesn't touch it; the
`run_onchange` script drives the CLI instead, and whatever the CLI then writes is
none of chezmoi's business.

`modify_` scripts carry a constraint the other two don't: they run on *every*
apply, not just when their rendered content changes, and CI asserts that a second
`chezmoi apply` produces no managed-file drift. A `modify_` script's output
therefore has to be a fixed point — feeding its own output back in as stdin must
reproduce it byte-for-byte — or the second apply changes the file again and CI
fails. That's what made `modify_settings.json` fiddly: the merge has to stay
stable under jq's own pretty-printing, and it has to behave the same on the
clean-HOME apply where the settings file doesn't exist yet as on the apply right
after, where jq itself isn't installed. A plain `run_after` script re-running is
fine as long as it's idempotent; it never has to reproduce a whole file's bytes.

The screensaver branding is co-owned in the same sense:
`omarchy branding screensaver <image|text|reset>` writes to the exact path
`dot_config/omarchy/branding/` manages, so anything it does is undone by the next
apply. Change the source art in `assets/` and regenerate instead.

`dot_config/hypr/monitors.lua` is the third of these, and it is managed because
of what happened when it was not. Omarchy 4 moved Hyprland's config from `.conf`
to Lua, and its migration replaced this machine's hand-tuned `monitors.conf`
with the stock template — silently, and with no backup of the `.conf` beside the
`.lua` it wrote. The stock template ships `scale = "auto"`, and the
`omarchy.monitor` bar widget then resolved that to 1.6 and wrote the number back
into the file (`~/.local/state/omarchy/monitor-scaling.log` records the
resolution, which is how this was reconstructed at all). Two writers, one of
them a GUI, and a display that came back 28% larger than it went away.

So this repo pins the literal, and the consequence is the same as for
`enabledPlugins`: a scale changed from the bar's Display widget is reverted by
the next apply, and a lasting change is an edit to the source file. `GDK_SCALE`
is pinned to 1 rather than Omarchy 4's default of 2, which is the retina-class
value and doubles every GTK app on top of whatever the monitor scale already is.

The pinned literal was 1.25 until 2026-08-23 and is now 1 — the ultrawide runs
1:1, one logical pixel per physical pixel. The scale is not just a number in
this file: the portrait Dell beside it is positioned in logical pixels, so
changing it moves the other monitor too. At 1.25 the rotated Dell was 1152x2048
logical and the ultrawide sat at 1152x448; at 1:1 it is 1440x2560 and the
ultrawide sits at 1440x560, still vertically centred against it. Editing the
scale without recomputing the position leaves the two overlapping, which is
exactly what a live `hyprctl` scale change did here — Hyprland took the new
scale and kept the old coordinates. If it ever goes back up, 1.25 and 1.6 are
the only fractional scales that divide 3440x1440 into whole pixels.

Not `~/.config/hypr` wholesale, though. The rule is that a file is managed once
it has been customised, and left alone while it is still Omarchy's: managing a
copy of someone else's defaults buys nothing while guaranteeing a fight with the
next migration.

Three files meet that test today. `monitors.lua` is described above.
`bindings.lua` carries a dictation binding driven by the compositor, because
handy's own hotkey backends both fail on this machine — the `tauri` one grabs
through X11 and re-registers without unregistering, so every visit to handy's
settings screen kills the binding until the app restarts, and `handy_keys` wants
write access to a root-owned `/dev/uinput`. `looknfeel.lua` uncomments the
decoration block: rounded corners, and unfocused windows dimmed by 0.15.

This file said until 2026-08-24 that every hypr file except `monitors.lua` was
byte-identical to the template. That had quietly stopped being true, and the
claim was load-bearing — it was the whole argument for not managing them, so
while it went stale two customised files sat in `$HOME` with no copy anywhere
else. Exactly the loss `monitors.lua` was adopted to prevent, running unnoticed
on the strength of a sentence nobody rechecked. The two are container-ignored
but not `personal`-gated, unlike `monitors.lua`: a keybinding and a corner
radius are preferences that travel with the person, not facts about one desk.

The monitor rule is also a
catch-all rather than a `desc:`-matched monitor, because `GDK_SCALE` is a single
process-global env: a second display at a different DPI could not get its own
value however the `hl.monitor` line were keyed, so keying it would imply a
precision that isn't there. That is why the ignore gate is `personal`, not
`host` — the scale is a fact about one desk.

## The ssh-agent bar widget

`agent-status` and the `lokilabs.ssh-agent` bar widget exist because of one
failure mode that keeps costing an hour: the agent is empty, and nothing says
so. `proton-ssh-load` does warn, but on stderr, once per boot, in whichever
terminal happened to be first — close that terminal and the machine looks fine
until a push fails to authenticate, at which point the visible symptom is git's
and the cause is Proton's.

It is deliberately not a second `dotfiles-secrets-check`. That one runs weekly
under a timer and asks the expensive questions: is every vault item readable,
does every template render, is the offline copy of the unreissuable secret
current, has the PAT expired. This one runs on every bar tick and asks one
question — can this machine sign right now — as cheaply as it can be asked.

Three decisions are worth keeping:

**Green means the signing key, not a key count.** The agent can hold the host
key and the AUR key while the one git signs with is missing; that is exactly
what 2026-08-23 looked like, and a count would have called it healthy. The
match is on the base64 blob of `user.signingkey`, not the comment, because the
comment differs between `git config` and `ssh-add -L` and proves nothing.

**The network call is on the empty path only.** With keys loaded there is
nothing to diagnose, so the steady state is one local `ssh-add -L` per tick and
no round trip at all. An empty agent does earn a `pass-cli info`, because the
reason matters — and the result is cached in `$XDG_RUNTIME_DIR` with a TTL,
since "empty" does not resolve on its own and would otherwise be re-asked every
tick for as long as the fault is on screen. Two tests pin this: one asserts a
healthy run makes no `pass-cli` call at all, the other that a second tick
inside the TTL makes none either. Both were mutation-checked by moving the
probe above the healthy branch, and both caught it.

**`info` failing is not one fault.** A lapsed session and a sqlcipher database
that will not decrypt both exit non-zero, and the fixes are opposites —
`pass-cli login` versus `pass-cli logout --force`. Reading the second as the
first is what sent 2026-08-23 down the wrong path for an hour, so the two are
told apart by pass-cli's own error text and given different tooltips.

The widget follows the sugarrush plugin's contract rather than the stock
widgets': a plain `Item` using only `bar`, `moduleName` and `settings`, with no
import of `qs.Ui` or `qs.Commons`. Stock widgets get `BarIconButton` and its
tooltip for free; the cost is that a shell release which moves those modules
takes the widget with it, and this one is supposed to be the thing still
working when something else is broken.

One thing the widget cannot rely on: its `Process` does not reliably carry
`SSH_AUTH_SOCK`. The bar read "no ssh-agent reachable" while the identical
command in a terminal reported three keys. Rather than fix the caller, the
script falls back to `$XDG_RUNTIME_DIR/ssh-agent.socket` — the path the systemd
unit listens on — when `ssh-add` exits 2 and that socket exists.

The bar placement is seeded, not managed, and the difference is the whole
point. `~/.config/omarchy/shell.json` cannot be a managed file: `omarchy bar`,
`omarchy theme` and the plugin commands all write to it, so an apply would
revert whatever the last command did — the fight described above. But leaving
it entirely manual meant the widget did not exist on a new machine until
somebody remembered two commands.

So `run_after_23-seed-bar-widget.sh.tmpl` merges each entry in with jq and
records what it wrote in `~/.local/state/dotfiles/bar-widget-seeded`. While the
recorded spec matches the one it would write, it does nothing — so a widget
moved or removed with `omarchy bar` stays that way, because the repo has
already had its say. Change the spec in the script and the next apply seeds
again. The consequence to know: after a deliberate removal, getting the widget
back is a manual command, since nothing about the spec changed.

The script inserts `lokilabs.ssh-agent` before `omarchy.power`, falling back to
appending when the anchor is absent. It updates the widget in place when it is
already present, so a widget moved to a new position keeps it.

It is a plain `run_after` with its own state file rather than a `run_onchange`,
and that is deliberate. A `run_onchange` records its hash on the exit 0 that
means "nothing here to act on", and this script has two such conditions — no
`shell.json` yet, and no `jq` yet, both entirely normal on a machine part-way
through its first bootstrap. Either would have marked the seeding done for the
life of the machine. With a state file, a run that could not act records
nothing and the next apply tries again. Two tests pin exactly that, and both
catch a mutation that records the spec before the write is known to have
happened.

## Project checkouts

The `host/owner/repo` layout is more depth than six GitHub repos need, but it's
what stops a third-party clone of the same name — or a second forge — from
colliding later. Depth costs nothing to navigate with zoxide.

`repos-sync` is deliberately **not** part of `chezmoi apply`: a fresh machine
shouldn't be made to pull every repo before it's usable, and a devsy container
has no business holding them.

Clones use **HTTPS**, authenticated by the `gh` credential helper already in
`dot_config/git/config.tmpl`. `gh` itself is configured to prefer SSH for git
operations while this machine has no SSH *auth* key (only the signing key), so
`gh repo clone` would take a path that doesn't work here.

A successful clone is also added to zoxide's database, which is what puts a
brand-new checkout in the `sesh` picker before anyone has ever `cd`'d into it —
zoxide is the only source of directories sesh has.

## Moshi over the tailnet

### sshd waits for the address it binds

`ListenAddress <tailnet ip>` is the whole security argument for reaching this
machine from a phone — the port is unanswerable to anything not already on the
tailnet — and it is also a bind to an address that does not exist at boot.
tailscaled assigns it some seconds in. `sshd.service` knows nothing about that,
so on 8 August 2026 the machine came up with sshd dead:

```
error: Bind to port 22 on 100.112.124.106 failed: Cannot assign requested address.
sshd.service: Start request repeated too quickly.
```

Five restarts inside one second, the start limit latched, and sshd stayed off
for the rest of the boot — while the address it wanted appeared moments later.
Nothing was misconfigured; the config was simply self-defeating on every reboot.
The visible symptom was Moshi, which reaches this machine over SSH, unable to
connect at all, with a `moshi-hook` daemon reporting itself perfectly healthy —
paired, bridge connected, usage syncing. The daemon is not the SSH path, so it
had nothing to complain about.

`run_after_21` now writes a second file, `/etc/systemd/system/sshd.service.d/
10-wait-for-tailnet.conf`, regenerated from `tailscale ip -4` alongside the sshd
config so the two can never disagree about the address.

Three decisions in it:

**Wait on the address, not on tailscaled and not on tailscale0.** Ordering after
the daemon still races the address it hands out, and the interface exists before
it is configured. What sshd needs is the exact thing it is about to bind, so the
`ExecStartPre` polls for `inet <ip>/` and nothing else.

**No counter in the wait loop.** systemd expands `$i` in an `Exec` line as a unit
variable and would hand the shell an empty string, quietly turning the loop into
something else. The ceiling is `TimeoutStartSec` instead — systemd's own, which
is what bounds a hanging boot anyway.

**`StartLimitIntervalSec=0`.** The outage was not the failed bind; it was the
rate limiter deciding, correctly by its own rules, that a unit failing five
times in a second should stop being retried. With a real precondition in front
of the bind, an attempt now costs up to two minutes rather than 200ms, so there
is nothing left for the limiter to protect against.

A drop-in also fixes only the *next* boot, and the machine that runs the apply is
the one already broken — a latched start limit stays latched. So the script
starts sshd when it finds it enabled but not running, which is safe unasked in a
way the existing reload branch is not: starting a daemon that is down cuts no
session. `chezmoi apply` is therefore also the recovery, which is the property
worth having, since it is the thing a person reaches for anyway.

Not chosen: `net.ipv4.ip_nonlocal_bind=1`, one sysctl line that lets sshd bind an
address before it exists. It is smaller, and it is global — every process on the
machine gains the ability to bind any address, to fix an ordering problem in one
unit.

### Moshi's launcher cannot see a mise shim

`MOSHI_HERDR_PATH` on the daemon's unit fixes the daemon, and the daemon is not
the only thing that has to find herdr. Opening a workspace from the phone runs a
command the app composes and sends over mosh, and that command exports its own
fixed PATH:

```
sh -lc export PATH="$HOME/.local/bin":"$HOME/bin":"$HOME/.linuxbrew/bin":...:'/usr/bin':'/bin':"$PATH"; ...
```

Homebrew, nix and `/usr/bin` — no mise shims, and `$PATH` is appended to a list
that already decided the answer. So the launcher does not find herdr, falls back
to `tmux new-session -A -s <name>`, and the phone shows tmux sessions it created
itself sitting beside the seven herdr workspaces it cannot see. Nothing errors.
The daemon reports herdr in `moshi-hook status` the whole time, because the
daemon *can* find it — which is what makes this look like the drop-in having
failed rather than a second PATH nobody has fixed yet.

`~/.local/bin` is on that list and is already ours, so a symlink there is the
whole fix. It is a chezmoi `symlink_` entry rather than a wrapper script: there
is nothing to wrap, and a script would be a second thing to keep in step with
the mise pin.

The shim path, not the versioned install path — same reasoning as the daemon's
drop-in, and now the same reasoning in two places, which is the argument for
them being one line apart in the README.

Confirmed by re-reading the launch command after the change: `herdr --session
'default' workspace focus 'wF'; exec herdr --session 'default'`, and the
gateway answering `{"kind":"herdr"}` with the real workspace labels instead of
`{"kind":"tmux"}`.

Two things found while tracing this, worth writing down because both look like
bugs on the next visit:

Workspace enumeration is scoped to the *caller's* terminal. A phone session that
lands in a plain login shell gets `workspace enumeration requires tmux or herdr;
current terminal kind is "shell"` — not an empty list, and not an error the app
surfaces. There is nothing to fix on the host; the session has to be opened as a
workspace rather than as a terminal.

The `ssh-connection` session identifier does not work for mosh. The daemon walks
up the process tree looking for the SSH bootstrap, and `mosh-server` reparents
to pid 1 as soon as it has handed over the port, so the walk ends at systemd and
the session is reported as not live. `mosh-port` resolves the same session
without trouble. Upstream's, not ours, but it is the first thing that looks
broken when probing the gateway by hand.

### Bumping moshi-hook means diffing its hook installer

`moshi-hook install` is never run on this machine. The Claude Code hook entries
it would write live in `dot_claude/modify_settings.json` instead, because the
merge there is managed-wins on `hooks` and an apply would delete anything the
installer had written. That is settled (see "Co-owned configuration files"),
but it has a consequence for updates that is easy to miss: when the pin in
`.chezmoiexternals/moshi-hook.toml` moves, nothing tells the repo that the new
release wants a different set of hooks. The daemon simply stops being told
about an event, and the phone goes quiet for that one case while everything
else keeps working.

So a bump is two steps, not one. Move the version and hash together, then run
the new binary's installer against a scratch `HOME` and diff it against the
old one's:

```sh
for v in old new; do
  mkdir -p "/tmp/$v/.claude"
  HOME="/tmp/$v" ./moshi-hook-$v install --target claude
done
diff <(jq -S . /tmp/old/.claude/settings.json) <(jq -S . /tmp/new/.claude/settings.json)
```

Everything but the absolute path it bakes in is a real change. v0.2.76 to
v0.3.19 added exactly one: a `Notification` hook matching `permission_prompt`,
which is how the phone learns a permission prompt is waiting. Without it the
approval round-trip Moshi exists for still works when the agent asks through
`PermissionRequest`, and silently does not when Claude Code raises a
notification instead.

v0.3.19 to v0.4.50 left those hooks unchanged. Its installer additionally
writes an optional Claude plugin for forwarding prompt suggestions and a skill
for inline visuals; neither is required for the existing approval and
notification integration managed here.

`moshi-hook status` reports the Claude hooks as `stale` on this machine
permanently, and that is not a signal of this. It compares against its own
installer output, which bakes in `/home/ronald/...`; the baseline here is
`"$HOME"`-relative because it has to apply on any machine. The string differs,
so the comparison fails, and it will keep failing. Read the diff above instead.

## Updates

`dotfiles-update-check` **only notifies**; it never pulls and never applies. An
unattended `chezmoi update` would restart services and re-run scripts at an
arbitrary moment, including the secret restore — which now means a vault fetch,
and on a machine with no cached token a prompt with no terminal to answer it. It stays silent when there's nothing to
say, and distinguishes a clean fast-forward from a diverged branch. Enabled by
`run_after_11-enable-update-check.sh.tmpl`, which skips where no systemd
user session exists — so containers don't get it.

It also carries the daily health report, which is not about updates at all:
`dotfiles-status --quiet` is silent and exits 0 unless something is *broken*,
and this timer is the only thing on the machine that fires daily and knows how
to reach a person. That half sits *above* the git work deliberately — below it,
five ordinary early exits (no git, not a work tree, detached HEAD, no upstream,
a failed fetch) each silently disabled the only automated word that the weekly
check had stopped running.

Testing that half needs two stubs and one deletion. `dotfiles-status` is stubbed
because the real one answers from recorded state a test cannot arrange without
also arranging whatever wrote it — and because a developer machine has a real
one on `PATH`, which made the suite exercise *this* machine's health locally
while CI, where nothing is installed, skipped the block outright. Both are wrong
and they disagree, which is the worse property. `XDG_STATE_HOME` is cleared for
the mirror-image reason: the debounce record lives under it, so a test that
makes the check fail would otherwise write into the developer's real
`~/.local/state` and read back whatever was already there.


### Laying a workspace out as 25/50/25

`SUPER + M` runs `hypr-center-master`, which puts the active workspace
on Hyprland's master layout with `orientation = center`. With `mfact = 0.5` set
in `looknfeel.lua`, the master takes the middle half and the two slave stacks
take a quarter each.

**This replaced a script that did the same thing by hand, and the reason is
worth recording because the hand-rolled version looked reasonable.** It read
every window's position from `hyprctl clients`, sorted them left to right,
focused each in turn and resized its column, because `colresize` only acts on
the focused column. That worked -- three windows landed at 846/1696/846 on the
ultrawide, which is exactly where the master layout puts them -- but it set the
widths *once*. A fourth window forced a fallback to even columns and the
arrangement was gone; on the scrolling layout it needed, the fourth window
scrolled the first one off-screen. The master layout keeps enforcing the split
instead of applying it: at four and five windows the columns stay 846/1696/846
and the extras stack vertically inside the side columns. Twelve tests and a
hundred-odd lines of shell went away with it, and the geometry got better.

The lesson generalises: reaching for a script to compute a layout is a sign the
layout has not been read closely enough. `orientation = center` is documented
one page away from the `mfact` that was already in use.

**`mfact` in the config is only a seed, which is not obvious and cost a live
experiment to find.** Hyprland stores a live mfact *per workspace*. Setting
`hl.config({ master = { mfact = 0.4 } })` at runtime changed nothing on a
workspace that had already been laid out -- it kept its own value -- so the
config alone gives the intended split on a fresh workspace and whatever was
there last on any other. That is the sort of difference nobody traces back to
this script. It therefore sends `hl.dsp.layout("mfact exact <n>")` as well,
after the workspace rule, since `mfact` is a master-layout message and a
workspace still on dwindle or scrolling answers "no such layoutmsg".

The value is read back out of Hyprland with `getoption master:mfact` rather
than written into the script a second time, so `looknfeel.lua` remains the one
place the ratio is stated and there is no pair of copies to keep in agreement.

**`mfact` is global rather than per-workspace, and that is a Hyprland limit
rather than a choice.** The master layout exposes only `orientation` as a
workspace `layout_opts` rule. It costs nothing here because master is not the
default layout, so 0.5 applies only where a workspace has been switched to it
deliberately. Omarchy's own default is 0.55, which would give 27.5/45/27.5.

**The script is one-way, not a toggle, because Omarchy already owns the way
back.** `SUPER + L` runs `omarchy-hyprland-workspace-layout-toggle`, whose
"anything that is not dwindle" branch turns a master workspace into a dwindle
one. A second toggle over the same state would fight it, and the state is a
single file per workspace, so the fight would be silent.

That file is why the script persists at all. `hyprctl eval` changes only the
running compositor, and Hyprland re-reads its config whenever a config file is
saved -- which `chezmoi apply` does routinely -- so a runtime-only layout
reverts at that moment with nothing to say why. The path and format belong to
`omarchy-hyprland-workspace-layout-toggle` and Omarchy's
`default/hypr/workspace-layouts.lua` reloads every file in the directory:
writing there rather than inventing a second store is what keeps the toggle and
this script from disagreeing about a workspace.

`jq` is deliberately not used. The only thing needed is the workspace id, and
`hyprctl activeworkspace` prints it unadorned on its first line, so the script
keeps working on a machine part-way through its first apply -- which is when
someone is most likely to be pressing keys to find out what works.


### The ponytail plugin, and why its two halves differ

`ponytail` is enabled for both Claude Code and Codex, and the two are installed
by different mechanisms because the two tools keep their configuration
differently.

**Claude Code is declarative.** `dot_claude/modify_settings.json` already owns
`enabledPlugins` and `extraKnownMarketplaces` and replaces both wholesale, so
adding ponytail is two entries there and removing it later actually removes it.

**Codex is not, so its half drives the CLI.** `~/.codex/config.toml` is written
by Codex itself -- a `trust_level` appears for each project as it is trusted,
and `hooks.state` records a `trusted_hash` per hook that changes whenever the
hook does -- so a managed copy would revert whatever Codex last recorded and
show as drift on every apply. It also sits beside `auth.json`, and nothing here
goes near that directory's credentials.
`run_after_25-install-codex-plugins.sh.tmpl` therefore asks the CLI what is
installed and adds what is missing, which is the arrangement
`run_onchange_after_30-configure-devsy` already has with Devsy for the same
reason.

**Only the Codex half is pinned, and that asymmetry is deliberate.** Codex's
`plugin marketplace add` accepts `owner/repo@ref` and honours it. Claude Code's
does not accept a ref at all -- which is why the pins were stripped from the
three third-party marketplaces on 2026-08-08, recorded at length in
`modify_settings.json`: a field that reads as supply-chain control while
enforcing nothing is worse than an honest absence. Here the pin enforces
something, so it is worth having. A Renovate custom manager bumps it, because a
pin nobody bumps is how a plugin that injects instructions into every session
quietly stops being the one that was reviewed.

**ponytail replaced `andrej-karpathy-skills` rather than joining it.** Both
exist to argue against over-engineering and both inject guidance into every
session; running the pair spends context saying one thing twice. karpathy is
declared-but-disabled rather than removed, so its marketplace entry survives and
re-enabling is one line. `tests/modify-settings.bats` pins both halves of that,
since nothing else would notice the swap reverting.

## The lokilabs theme

The palette is derived, not chosen. lokilabs.nl carries its own design system
in `.impeccable/design.json` — tokens and tonal ramps — and the site's ANSI code
blocks are written with truecolor escapes, so most of the terminal set already
existed somewhere authoritative. Ember Light `#f67d51` is the accent because it
is the site's own accent; the lavender and green are the exact values those
code blocks use. Only yellow and cyan are invented, and only because the system
has no token for either: both sit on axes that already exist (the Paper warm
neutral, Violet Tint 4) at the chroma the rest of the system uses, rather than
being picked to look right next to the others.

Ground and accent are calibrated to the boot-log wallpaper the theme ships
with. Its field runs `#351a5a` to `#562c8b` and its prompt glyph is Ember Light
unmodified, so `background` sits one step under the wallpaper's darkest field.
That is what makes windows read as resting on the wallpaper rather than being
punched out of it, and it is why the ground is not simply the darkest value
available.

Three files are hand-authored that Omarchy would otherwise generate, each
because the generated one was wrong for this palette specifically:

- `btop.theme` — the stock template runs every gauge cyan to blue to magenta,
  which in a violet system is three shades of the same colour.
- `shell.bar.toml` — the bar takes the site's Deep Violet nav band rather than
  the terminal ground, so bar and desktop agree instead of the bar looking like
  a docked terminal.
- the Hyprland border keys in `colors.toml` — the site never uses a flat fill
  where a gradient belongs, and the generated theme has no way to express one.

The wallpaper is JPEG at q92 with 4:4:4 chroma: 49.4 dB PSNR against the PNG
original, 243 KB against 1.1 MB. A gradient is the worst possible thing to
store losslessly in git, because no future delta will ever compress it and
every clone carries the megabyte forever.

### What a review found afterwards

Two things this derivation did not check, both measured on 2026-09-06:

`red #e9622e` and `orange #f67d51` are **0.7° apart in hue**. Both trace
honestly back to the Ember ramp, which is how they got here — but they are the
two colours a diff, a test runner and `btop` use to mean different things, and
only lightness separates them. Deriving each colour correctly in isolation does
not make the set legible as a set; that is a separate question, and it was not
asked. Green sits 98° clear of both, so the failure is specific to red-versus-
orange rather than general.

Two pairs that carry meaning also fall below 4.5:1: the bar's active colour
`#f67d51` on the bar ground `#562c8b` at **3.74**, and `muted #967bbd` on
`background #2f1950` at **4.26** — the latter being comment text in every
terminal on the machine. `looknfeel.lua` then sets `dim_inactive` with
`dim_strength = 0.15`, so an unfocused window's 4.26 becomes roughly 3.6, and
the unfocused window is the one being read out of the corner of an eye.

Neither is an argument against deriving the palette from the site. Both are an
argument that "traceable to a token" and "legible on this ground at this size"
are different claims, and only the first one was made.

## Zen Browser preferences

`run_after_24-seed-zen-prefs.sh.tmpl` writes a fixed list of Zen preferences
into `user.js` in the browser's profile, from `.chezmoitemplates/zen-user-js`.
Zen re-reads `user.js` at every startup and its values override `prefs.js`, so
a preference listed there is repo-owned: changing it from Zen's own settings
appears to work and reverts at the next restart. That is the whole trade, and
it is deliberate — reproducible on a rebuilt machine costs editing in place.

**Why `user.js` and not `policies.json`.** `policies.json` is Mozilla's actual
management mechanism, and it can lock a preference outright rather than merely
reassert it. It is unusable here for a reason that has nothing to do with its
capabilities: it lives at `/opt/zen-browser-bin/distribution/policies.json`,
inside the install directory, owned by the `zen-browser-bin` package. That file
already ships content — `DisableAppUpdate`, `DefaultSerialGuardSetting` — so
writing to it means a root-privileged script overwriting a pacman-owned file,
and losing the edit on the next AUR rebuild regardless. An autoconfig `.cfg`
file (`general.config.filename`) dies for the identical reason: it also lives
under the install directory, not `$HOME`. `user.js` is the only one of the
three this repo can own outright. The cost of that choice is that `lockPref()`
is rejected outright in a user preference file — Mozilla reserves it for
`policies.json` and autoconfig — so nothing here is actually locked. The
browser can still change a managed value at runtime; what this script
guarantees is that the value is back to the repo's choice the next time Zen
starts. Enforcement by reassertion, not by locking, and sufficient for
preferences that are set-once choices rather than security boundaries.

**Why `installs.ini` is read before `profiles.ini`, and why the block that
reads it first is still guarded.** Zen (like Firefox) keeps two records of
which profile is the default: `installs.ini`, keyed per install and
authoritative for what the browser itself launches into, and a mirror inside
`profiles.ini`. `profiles.ini` also carries a third, older record — a
`[ProfileN]` section flagged `Default=1` — which is the one most naive readers
reach for because it needs no per-install key. On the machine this was written
for, that record is wrong: it flags `0rk8j4vs.Default Profile`, an unused 4 KB
directory, while `installs.ini` correctly names `a2s1x793.Default (release)`,
the 277 MB profile actually holding the session. A reader that globs
`profiles.ini` or trusts `Default=1` first writes `user.js` into the empty
profile and reports success — no error, no missing file, just a script that
did exactly what it was asked and helped nobody. The resolution order in
`resolve_profile` exists to put `installs.ini` first and the `Default=1`
fallback last, tried only when neither install record exists.

The `[ -z "$rel" ]` guard in front of the `installs.ini` block looks pointless
in isolation — `$rel` starts empty and this is the first source tried, so
nothing has set it yet. A review during Task 3 mutated the function by moving
that block below the `Default=1` block, guard and all, and it still produced
the wrong answer: without the guard, a block that runs later in a reordered
function unconditionally clobbers whatever an earlier block already found, so
priority held only because of the blocks' textual position, not because
anything enforced it. With the guard, `installs.ini` stays authoritative no
matter where in the function it sits — it simply declines to overwrite a
`$rel` that a higher-priority source already set. Sources 2 and 3 guard
themselves the same way for the same reason. The mutation the ordering test
exists to catch is exactly a future edit that reorders these blocks without
noticing which one is supposed to win.

**Why managing preferences Firefox Sync also carries is deliberate, not an
oversight.** The account signed into this profile already syncs a small
allowlist — nine `services.sync.prefs.sync-seen.*` entries locally — and seven
of the twenty-two preferences managed here overlap it:
`browser.contentblocking.category`, `browser.ctrlTab.sortByRecentlyUsed`,
`browser.tabs.warnOnClose`, `media.eme.enabled`, `nimbus.rollouts.enabled`,
`privacy.clearOnShutdown_v2.formdata` and `signon.rememberSignons`. Dropping
those seven because Sync already sets them would make the repo's coverage
depend on Sync having run at all: a fresh machine's first boot, or a moment
where the account is deliberately signed out, would see the account-linked
half of the list simply missing. Managing them anyway makes the machine
correct before sign-in and keeps it correct if Sync is ever turned off or
abandoned. `user.js` is read at every startup, after Sync has already written
whatever it is going to write, so where the two disagree the repo wins — that
precedence is the point, not a conflict this design failed to resolve.

**What is deliberately left out, and why leaving it out matters as much as the
list itself.** Geometry that changes as the browser is actually used —
devtools viewport dimensions, toolbox panel sizes and the split-console flag —
is absent on purpose: a permanent `user.js` freezes whatever it lists, so
pinning any of these would revert a resize or a panel drag at the very next
restart, which is a worse experience than not managing them at all.
`browser.uiCustomization.state` is excluded for the same reason and one more:
the live profile's blob still lists `search_kagi_com-browser-action` in
`unified-extensions-area` and `seen`, for an extension that has already been
removed. Pinning that blob would not just freeze the toolbar — it would
actively resurrect a dead extension's button on every single startup and
guarantee it can never clear itself. Two more lines that read like settings
are not: `privacy.globalprivacycontrol.was_ever_enabled` only records that
Global Privacy Control has been *seen*, not that it is on — the actual switch,
`privacy.globalprivacycontrol.enabled`, is a real decision left out of scope
here — and `browser.settings-redesign.promo.dismissed` is nothing more than a
dismissed-promo marker. Managing either would be managing bookkeeping the
browser writes about itself, not a preference anyone chose. A third category
is absent for a reason that is not geometry or bookkeeping at all:
`identity.fxaccounts.*`, the per-install telemetry client IDs, and
`browser.download.lastDir` identify this machine or this account rather than
choosing how it behaves, and this repo's rule that nothing secret lives in
the tree does not stop at credentials — committing an fxaccounts UID or a
telemetry client ID into `.chezmoitemplates/zen-user-js` would put a durable,
cross-machine identifier in git history for as long as the repo exists, and
pinning `browser.download.lastDir` would carry one machine's filesystem
layout into every other machine's browser. Anyone extending this list should
treat an identity- or account-linked value as needing this sentence's
reasoning, not the "would revert a resize" reasoning above.

**Creating a profile on a machine that has never launched Zen.** `chezmoi
apply` runs before Zen ever has, on a genuinely fresh machine, so resolution
can legitimately find nothing. The script's fallback runs `zen-browser
-CreateProfile "<name> <path>"` and re-resolves. Probing that command directly
found it exits 0 and creates the profile, silently and without opening a
window, whenever a display is present — but exits 1 with `Error: no DISPLAY
environment variable specified` and creates nothing when one is not. A
`chezmoi apply` from a bare TTY, over SSH, or in CI has no display, so that
failure is routine rather than exceptional, and it is why the creation branch
reports and exits 0 instead of failing outright: a non-zero exit from a
`run_after` script stops every later script in the apply chain, and a missing
Zen profile is not worth taking the rest of the machine's provisioning down
with it. On such a machine the fresh-install path just costs one extra apply,
after Zen has been launched by hand once.

## Graphify

Graphify (CLI `pipx:graphifyy`, pinned in `home/dot_config/mise/config.toml.tmpl`)
turns a codebase into a queryable knowledge graph. It is set up code-only: local
AST parsing, no API key and no token cost. Doc, PDF and image extraction would
need an LLM key, which is deliberately not configured.

The skill is vendored into `home/dot_claude/skills/graphify/`. `graphify install`
writes straight into `$HOME` over chezmoi-managed files, so it is never run.
Upgrading means bumping the mise pin, running the install into a scratch HOME and
`chezmoi add`-ing the result.

The skill's own Python detection fails here: it reads the shebang of
`which graphify`, but that is a mise shim, a binary without a shebang. Point it at
the venv's `python3` directly.

**Evaluated on the dotfiles repo, 2026-07-30 — kept installed but not used
here.** Three reasons, so nobody redo the experiment:

- `.sh.tmpl` is not a detected extension, so every chezmoi script template —
  where the real logic lives — is invisible to it.
- Shell gets no cross-file AST edges (no imports), so each script becomes its own
  2-3 node island. 13 of 26 communities were exactly that.
- All real structure came from an LLM reading the 11 markdown files (110k
  tokens), and the "surprising connections" it surfaced were pairs of docs
  saying the same thing.

It earns its keep on a big Python/TypeScript codebase, not on 26 files of shell.
One true finding worth acting on: secrets are documented in four places (the
global `home/dot_claude/CLAUDE.md`, root `CLAUDE.md`, `README.md` and this file).
