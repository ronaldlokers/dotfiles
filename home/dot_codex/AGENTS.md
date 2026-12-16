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
