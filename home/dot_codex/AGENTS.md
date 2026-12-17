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
