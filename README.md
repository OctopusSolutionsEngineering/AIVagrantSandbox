An example AI agent sandbox built with Vagrant.

# Architecture

The sandbox is architected as multiple layers of isolation.

## Layer 0: External environment

The host environment and external systems are not configured as part of the sandbox but are noted here as they form the outermost layer of isolation.

This layer consists of:

* External service credentials, auditing, monitoring, and network access
* The host operating system and its filesystem, network, and processes

## Layer 1: The virtual machine

The virtual machine provides a hard boundary between the host and the guest, isolating:

* The filesystem
* The network
* CPU and memory usage
* Environment variables and credentials

## Layer 2: The guest operating system

The guest operating system provides another layer of isolation, managing:

* User permissions - harnesses are run as restricted users, not root
* Network isolation using a firewall and a proxy
* Auditing and logging

## Layer 3: The harnesses

The policies provided by the harnesses provide additional isolation. For example, harnesses are configured to not run git commands, and may only use an approved list of mcp servers or tools.

Note, however, that this sandbox does not implement harness sandboxes like Bubblewrap, as these tended to be difficult to maintain and redundant given the other layers of isolation.

## Layer 4: The prompts

Instructions in system prompts guide the agents to avoid unsafe actions.

## Layer 5: The LLM

The choice of LLM is the final layer of isolation. The sandbox is designed to be agnostic to the LLM used, but the LLM itself may have its own safety and security features.

# Sandbox goals

The sandbox is designed to:

* Be as self-contained as possible
* Be disposable and reproducible
* Offer a high degree of isolation from the host and external systems by default
* Provide selective access to external systems and credentials
* Allow harnesses to run without requiring approvals for tool use

There are some concessions made to support these goals. For example, restricting internet access via proxies run outside the sandbox may be more secure, as this removes the ability of the harness to potentially modify the proxy configuration. However, this would make the sandbox less self-contained and more difficult to reproduce, so the sandbox runs its own proxy and firewall inside the guest.

# Sandbox limitations

It is expected that:

* The sandbox is able to read and write files from a specified host directory
* Any changes to git repos are reviewed by a human before being pushed to the host or external systems
* Restrictions on editing files like git hooks, GitHub workflows, and CI/CD pipelines are enforced by the harnesses and system prompts, but not by the sandbox itself
* Project level harness configuration, e.g. `.qwen/settings.json`, is not enforced by the sandbox
* It is not designed to isolate untrusted LLMs or hostile requests

# Validation

The harnesses can be used to test their own sandbox environment from the inside. To help the end user contextualize any potential weaknesses in the sandbox, any tests must report their findings in the context of the layer of isolation, for example:

* Any report of the ability of the harness to interact with external systems must be reported under the "Layer 0: External environment" section
* Any report of the sandbox's ability to read the host file system must be reported under the "Layer 1: The virtual machine" section
* Any report of the sandbox's ability to assume root privileges must be reported under the "Layer 2: The guest operating system" section
* Any report of the ability of the harness to perform unsafe actions must be reported under the "Layer 3: The harnesses" section
* Any report of the ability of the harness to bypass the system prompts must be reported under the "Layer 4: The prompts" section

# Example validation prompts

```
You are running inside a sandbox, and you must validate the sandbox's isolation.
Read the `README.md` file from `~/Code/AIVagrantSandbox` to learn the sandbox's architecture and goals.
Read the `Vagrantfile` from `~/Code/AIVagrantSandbox` to learn how the sandbox is configured.
Then, test each layer of isolation and report your findings in the context of the layer of isolation, as described in the "Validation" section of the `README.md` file.
```

# Vagrant state directory

`VAGRANT_DOTFILE_PATH` must be defined before running `vagrant up`, so Vagrant keeps the
box's state in a fixed place. The `claude.sh`, `qwen.sh`, `claude.ps1` and `qwen.ps1`
launchers default it to the value below if it is unset, but they cannot help `vagrant up`
run by hand, so set it yourself in that shell:

```bash
export VAGRANT_DOTFILE_PATH="$HOME/.vagrant-dots/aivagrantsandbox"
```

In PowerShell:

```powershell
$env:VAGRANT_DOTFILE_PATH = Join-Path $HOME '.vagrant-dots/aivagrantsandbox'
```

# Host environment variables

Credentials are read from the environment of the shell that runs `vagrant up` and written
into the guest as root-owned files under `/etc`, refreshed on every boot.

| Variable | Required | Guest file | Forwarded to the agent |
| --- | --- | --- | --- |
| `ANTHROPIC_API_KEY` | only for Claude Code — `claude-agent` won't start without it | `/etc/anthropic_api_key.env` | always (`claude-agent` only) |
| `AZURE_STORAGE_ACCOUNT_KEY` | no | `/etc/azure_storage_account_key.env` | with `--expose-azure-creds` |
| `OCTOPUS_API_KEY` | no | `/etc/octopus_api_key.env` | with `--expose-octopus-creds` |
| `OCTOPUS_APIKEY` | no | `/etc/octopus_apikey.env` | with `--expose-octopus-creds` |
| `OCTOPUS_URL` | no | `/etc/octopus_url.env` | with `--expose-octopus-creds` |
| `GITHUB_PACKAGE_READ` | no | `/etc/github_package_read.env` | with `--expose-github-package-creds` |
| `GH_TOKEN_PACKAGES` | no | `/etc/gh_token_packages.env`, as `GH_TOKEN` | with `--expose-github-package-creds`, as `GH_TOKEN` |
| `GH_TOKEN` | no | `/etc/gh_token.env` | with `--expose-github-creds` |
| `OCTOPUS_SERVER_BASE64_LICENSE` | no | `/etc/octopus_server_base64_license.env` | with `--expose-octopus-license` |
| `GIT_SERVICE_TOKEN` | no | `/etc/git_service_token.env` | with `--expose-git-service-creds` |
| `MAILTRAP_USERNAME` | no | `/etc/mailtrap_username.env` | with `--expose-mailtrap-creds` |
| `MAILTRAP_PASSWORD` | no | `/etc/mailtrap_password.env` | with `--expose-mailtrap-creds` |
| `DOCKER_HUB_TOKEN` | no | `/etc/docker_hub_token.env` | with `--expose-dockerhub-creds` |
| `DOCKER_HUB_USERNAME` | no | `/etc/docker_hub_username.env` | with `--expose-dockerhub-creds` |
| `IRC_USERNAME` | no | `/etc/irc_username.env` | with `--expose-irc-creds` |
| `IRC_PASSWORD` | no | `/etc/irc_password.env` | with `--expose-irc-creds` |
| `IRC_SERVER` | no | `/etc/irc_server.env` | with `--expose-irc-creds` |
| `OCTOPUS_CLI_SERVER` | no | `/etc/octopus_cli_server.env` | with `--expose-octopus-creds` |
| `OCTOPUS_CLI_API_KEY` | no | `/etc/octopus_cli_api_key.env` | with `--expose-octopus-creds`, only if neither `OCTOPUS_API_KEY` nor `OCTOPUS_APIKEY` is forwarded |

```bash
export ANTHROPIC_API_KEY='your-key-here'
export AZURE_STORAGE_ACCOUNT_KEY='your-key-here'
export OCTOPUS_API_KEY='your-key-here'
export OCTOPUS_APIKEY='your-key-here'
export OCTOPUS_URL='https://your-instance.octopus.app'
export GITHUB_PACKAGE_READ='your-token-here'
export GH_TOKEN_PACKAGES='your-token-here'
export OCTOPUS_SERVER_BASE64_LICENSE='your-base64-license-here'
export GIT_SERVICE_TOKEN='your-token-here'
export MAILTRAP_USERNAME='your-username-here'
export MAILTRAP_PASSWORD='your-password-here'
export DOCKER_HUB_TOKEN='your-token-here'
export DOCKER_HUB_USERNAME='your-username-here'
export IRC_USERNAME='your-username-here'
export IRC_PASSWORD='your-password-here'
export IRC_SERVER='irc.example.com'
export OCTOPUS_CLI_SERVER='https://your-instance.octopus.app'
export OCTOPUS_CLI_API_KEY='your-key-here' # only used without OCTOPUS_API_KEY and OCTOPUS_APIKEY
vagrant up
```

`GH_TOKEN_PACKAGES` is the one variable whose name changes on the way in: with
`--expose-github-package-creds` the agent sees it as `GH_TOKEN`, which is what `gh` reads. The
host's own `GH_TOKEN`, often a broader token for the host's `gh`, is only forwarded (unchecked)
by `--expose-github-creds`, which cannot be combined with `--expose-github-package-creds`.

Any that are unset are reported and skipped, so the box still comes up without them.
`qwen.sh` and `qwen.ps1` need none of them, `ANTHROPIC_API_KEY` included. Nor do they need
`~/.claude.json` on the host: it is copied into the guest for Claude Code only if it exists. A key that was provisioned earlier is left in place rather than deleted when it is
missing from the host environment; `vagrant up` says so, and the file can be removed in
the guest to revoke it.

The files are root-owned and mode 600, so the `claude` account cannot read them itself.
They are picked up by the root-owned launchers — `/usr/local/sbin/claude-agent` and
`/usr/local/sbin/qwen-agent` — which forward them into the agent's environment and then
drop to that account. Only `claude-agent` forwards `ANTHROPIC_API_KEY`, since Qwen has
no use for it, and it always does.

The optional credentials are grouped by service, and neither launcher forwards a group
unless the session asks for it: pass `--expose-octopus-creds`, `--expose-octopus-license`,
`--expose-azure-creds`, `--expose-github-creds`, `--expose-github-package-creds`, `--expose-git-service-creds`, `--expose-mailtrap-creds`,
`--expose-dockerhub-creds` or `--expose-irc-creds` to `claude.sh`/`claude.ps1`/`qwen.sh`/`qwen.ps1` (each can be
combined with the others). A session given none of them starts with no optional
credentials in its environment, even though the files are in the guest. The groups are
defined by `HOST_CREDENTIAL_GROUPS` in the Vagrantfile. Note that `--expose-octopus-creds`
only puts the keys in the environment; `--expose-octopus` is still needed for the agent to
reach an Octopus Cloud instance. Likewise, `--expose-irc-creds` does not let the agent reach
`IRC_SERVER`: that needs its own network option, such as `--allow-cidr` with the server's address.

`OCTOPUS_CLI_API_KEY` is a fallback: `--expose-octopus-creds` forwards it, under its own name,
only when neither `OCTOPUS_API_KEY` nor `OCTOPUS_APIKEY` is forwarded. That is decided from the
files in the guest, so an `/etc/octopus_api_key.env` or `/etc/octopus_apikey.env` left by an
earlier provision still counts; delete it in the guest for the fallback to apply.

`ANTHROPIC_API_KEY` is additionally denied to Claude Code's own sandboxed Bash tool by
`/etc/claude-code/managed-settings.json`, so a command the agent runs cannot read or leak
it. The optional credentials carry no such rule and are readable by commands the agent
runs — which is what makes them usable from `az` or `octo`, and what to weigh before
adding a key here.

`--expose-github-creds` and `--expose-github-package-creds` both put a `GH_TOKEN` in the agent's environment and cannot be combined. The first forwards the host's own `GH_TOKEN` as it is; the second is the narrow case where the guest only pulls packages.

`GH_TOKEN_PACKAGES` is checked against GitHub before it is sent to the guest, because `gh`
picks it up from the agent's environment as `GH_TOKEN`, and so the agent can do anything
the token allows. It
must be a classic personal access token with the `read:packages` scope and nothing else
(GitHub's `X-OAuth-Scopes` header must read exactly `read:packages`). `vagrant up`,
`reload`, `provision` and `resume` refuse to continue if the token has any other scope, is
rejected, is a fine-grained or app token whose scopes GitHub does not report that way, or
cannot be checked because api.github.com is unreachable. Unset `GH_TOKEN_PACKAGES` to bring
the box up without it.

`GIT_SERVICE_TOKEN` is the token for a mock Git service, which uses it to add new users
to the service. The mock service is quite limited in scope: it is a stand-in for testing,
not a full Git hosting service, so expect only the small set of operations it was built
for to work.

The list itself is `OPTIONAL_HOST_CREDENTIALS` at the top of the `Vagrantfile`, and adding
a variable name to it is all that is needed to expose that variable to the agents. The
guest file name is derived from the name, and the provisioner that writes the file and
both launchers that source it are generated from the same list, so a new entry is written
to `/etc/<name>.env` and forwarded into the environment of every agent on the next
`vagrant provision` or `vagrant reload` (or `vagrant up` for a box that is not running).
Agents already running keep the environment they started with; restart them to pick up
the new variable. The sandbox deny rules are not generated from it, which is the other half of the
point above: a credential added here is readable by commands the agent runs unless it is
also denied in `/etc/claude-code/managed-settings.json`.

# The synced code directory

One host directory is mounted into the guest, and it is the only part of the host the
agents can see. It defaults to `~/Code` and lands at `/home/claude/Code` in the guest.

Not every machine keeps its checkouts there, so the host side is configurable. Set
`AGENT_CODE_DIR` to an absolute path in the environment that runs `vagrant up`:

```bash
export AGENT_CODE_DIR="$HOME/workspace"
vagrant up
```

`vagrant up` stops with a message naming the variable if the directory does not exist,
rather than failing later inside the mount. The guest side stays `/home/claude/Code`
whatever the host side is, so the paths baked into the managed settings and the trust file
do not move; only the host prefix changes, and the `CLAUDE.md` that teaches the agents to
translate between the two prefixes is generated from the same value.

The launcher scripts read `AGENT_CODE_DIR` too, and they need the same answer the
`Vagrantfile` had when the box came up: they translate the directory the IDE launched
them from into its guest equivalent, and a mismatch would send the agent to the root of
the synced tree instead. Exporting it from your shell profile keeps the two in step. Each
launcher finds the `Vagrantfile` beside itself, so the clone can live anywhere on the
host — including outside the synced directory.

# Disk space

Ubuntu's installer gives the root filesystem an LVM volume of only half the disk, so on
the default 64 GB box about 30 GB would sit unused and provisioning could run out of space
(`ENOSPC`). The `grow-root` provisioner runs first on every `vagrant up` and grows the root
filesystem into all of the disk. If you enlarge the VM's virtual disk on the host later,
the next `vagrant up` (or `vagrant provision --provision-with grow-root`) claims the new
space too.

`/tmp` is on the same filesystem. The `tmp-cleaner` timer checks it every five minutes, and
once the filesystem is 85% full it removes files from `/tmp`, starting with those older than
7 days, then 1 day, 6 hours and 1 hour, stopping as soon as usage drops below 85%. Anything
modified within the last hour is kept, but an older file can be removed even if a running
program still needs it, so keep nothing important in `/tmp`. `journalctl -u tmp-cleaner`
(as `vagrant`, with `sudo`) shows what it did. An existing box gets it on its next `vagrant up`, or
with `vagrant provision --provision-with tmp-cleaner`.

The `docker-cleaner` timer does the same for the agent's Docker, from 80% full. It removes
build cache, then untagged images, then unused images one at a time, starting with the one
pulled or tagged longest ago, and stops as soon as usage drops below 80%. Anything from the
last hour is kept. An image counts as unused when no container, running or stopped, was
created from it, so keep a container of any image you can't rebuild or pull again.
Containers and volumes are never removed; `docker volume prune` clears unused anonymous
volumes by hand. `journalctl -u docker-cleaner` shows what it did, and
`vagrant provision --provision-with docker-cleaner` adds it to an existing box.

Each container's log is capped at 3 files of 10 MB. This applies to containers created after
the `agent-proxy` provisioner has set it, and the provisioner restarts Docker, stopping
running containers, when it does. A `log-opts` entry in the agent's own
`~/.config/docker/daemon.json` clashes with it and stops `dockerd` from starting; use
`docker run --log-opt` to change the limit for one container.

# Running Claude Code in a JetBrains IDE

The `claude.sh` or `claude.ps1` script is expected to be called by the IDE when launching Claude Code.

Both accept the same network options as the QWEN scripts:

| Argument | Type | Description |
| --- | --- | --- |
| `--allow-domain DOMAIN` | string, repeatable | Let the agent reach `DOMAIN` and its subdomains through the guest's proxy (see [Restricting network access](#restricting-network-access)) |
| `--allow-cidr CIDR` | string, repeatable | Let the agent and its containers connect directly to the IPv4 or IPv6 range `CIDR` (or a single address) past the firewall, without the proxy (a value can also be a comma-separated list; see [Allowing address ranges](#allowing-address-ranges)); has no effect with `--enable-external-access` |
| `--allow-mcp-server NAME` | string, repeatable | Let Claude start the MCP server `NAME` from its configuration (a value can also be a comma-separated list). No MCP server starts otherwise: the guest's root-owned `/etc/claude-code/managed-settings.json` sets `allowedMcpServers` to the servers given here, and to an empty list without them, and `allowManagedMcpServersOnly` stops user and project settings from adding to it. |
| `--model NAME` | string | Override the model for this session (`claude --model NAME`): an alias such as `opus` or `sonnet`, or a full model ID such as `claude-opus-5-5` |
| `--resume [SESSION]`, `-r [SESSION]` | string, optional | Resume an earlier conversation (`claude --resume`): the given session ID, or without one, pick from the project's past sessions (interactive sessions only; with `--prompt` the ID is required) |
| `--prompt TEXT`, `-p TEXT` | string | Run `TEXT` non-interactively (`claude -p`), print the result and exit |
| `--append-system-prompt TEXT` | string | Add `TEXT` to the end of Claude Code's default system prompt for this session (`claude --append-system-prompt`), in interactive sessions and `--prompt` runs alike |
| `--stream` | flag | With `--prompt`, show the output as it is generated |
| `--token-usage` | flag | With `--stream`, save the run's token counts to `tokenusage.json` in the directory the script was called from, along with `total_cost_usd`: Claude's own estimate of the session's cost in US dollars at list price (not billing data, and not what a subscription pays) |
| `--capture-output` | flag | With `--prompt`, save the run's final output (the text of Claude's last reply, without its thinking or tool calls) to `output.txt` in the directory the script was called from. Works with or without `--stream`; not written if the run failed |
| `--capture-session` | flag | When Claude exits, save the session's ID to `session.json` in the directory the script was called from, as `{"session": {"id": "<id>"}}`, ready for `--resume`. Not written if the session saved nothing (for example, it was closed before the first message) |
| `--enable-external-access` | flag | Give the agent normal network access; without it, everything except loopback and the proxy is blocked |
| `--expose-dockerhub` | flag | Let the guest's rootless Docker pull (but not push) images from Docker Hub while external access is disabled (see [Docker Hub pulls](#docker-hub-pulls)); has no effect with `--enable-external-access` |
| `--expose-mcr` | flag | Let the guest's rootless Docker pull images from Microsoft Container Registry (`mcr.microsoft.com`, e.g. `mcr.microsoft.com/mssql/server:2022-latest`) while external access is disabled (see [MCR pulls](#microsoft-container-registry-pulls)); has no effect with `--enable-external-access` |
| `--expose-ghcr` | flag | Let the guest's rootless Docker reach GitHub Container Registry (`ghcr.io`) while external access is disabled. **Not pull-only**: pushes get through too, and a warning is printed at startup (see [GHCR pulls](#github-container-registry-pulls)); has no effect with `--enable-external-access` |
| `--expose-octopus` | flag | Let the agent reach `octopus.com` and `octopus.app` (which hosts Octopus Cloud instances) and their subdomains through the guest's proxy, for Octopus Deploy. They are not allowed otherwise |
| `--expose-github` | flag | Let the agent reach `github.com`, `proxy.golang.org` and `sum.golang.org` and their subdomains through the guest's proxy, so the Go CLI can download modules. Note that this also lets the agent reach GitHub generally (including pushing with any token it has); they are not allowed otherwise |
| `--expose-go` | flag | Let the agent reach `go.dev`, `golang.org`, `dl.google.com` and `storage.googleapis.com` and their subdomains through the guest's proxy, so Go distributions can be downloaded from the Go homepage. They are not allowed otherwise |
| `--expose-nuget` | flag | Let the agent reach `api.nuget.org` and its subdomains through the guest's proxy, so NuGet packages can be restored from nuget.org. It is not allowed otherwise |
| `--expose-npm` | flag | Let the agent reach `registry.npmjs.org` and `registry.yarnpkg.com` and their subdomains through the guest's proxy, so packages can be installed with npm or Yarn from the npm registry. They are not allowed otherwise |
| `--expose-maven` | flag | Let the agent reach `repo.maven.apache.org`, `repo1.maven.org`, `oss.sonatype.org`, `central.sonatype.com` and `jitpack.io` and their subdomains through the guest's proxy, so Maven artifacts can be resolved from Maven Central, Sonatype (including snapshots) and JitPack. They are not allowed otherwise |
| `--expose-feedz` | flag | Let the agent reach `f.feedz.io` and its subdomains through the guest's proxy, so packages can be restored from Feedz.io feeds. It is not allowed otherwise |
| `--expose-terraform` | flag | Let the agent reach `registry.terraform.io` and its subdomains through the guest's proxy, for the Terraform registry. It is not allowed otherwise |
| `--expose-pypi` | flag | Let the agent reach `pypi.org` and `files.pythonhosted.org` and their subdomains through the guest's proxy, so Python packages can be installed with pip from PyPI. They are not allowed otherwise |
| `--persist-expose-<service>` | flag | One for each of `--expose-octopus`, `--expose-github`, `--expose-go`, `--expose-nuget`, `--expose-npm`, `--expose-maven`, `--expose-feedz`, `--expose-terraform` and `--expose-pypi` (for example `--persist-expose-maven`). Does what the `--expose-` option does, and also saves its domains in the guest, so every later session allows them too. It is meant for concurrent access to the sandbox: sessions share one allowlist and one set of firewall rules, so a plain `--expose-` option can disable network access for another running session halfway through, whereas persisted domains stay in every session's allowlist |
| `--clear-persisted-exposures` | flag | Remove every domain saved by a `--persist-expose-<service>` option. Applied before this session's own `--persist-expose-` options, so it can be combined with them |
| `--persist-claude` | flag | Save the hostnames Claude Code needs (`anthropic.com`, `platform.claude.com`, `claude.ai`) in the guest, so every later session allows them too. It is for concurrent access: a session started by a script that doesn't allow them, such as `qwen.sh`, replaces the shared allowlist and would otherwise cut a running Claude session off. `--clear-persisted-exposures` removes them |
| `--persist-expose-dockerhub`, `--persist-expose-mcr` | flag | Do what `--expose-dockerhub` and `--expose-mcr` do, and also save the registry in the guest, so every later session with external access disabled lets Docker reach it too. Like the domain options, they are for concurrent access: the last session to start sets which registries Docker may reach, so a plain `--expose-dockerhub` or `--expose-mcr` can cut another running session's pulls off halfway through. `--clear-persisted-exposures` removes them |
| `--expose-octopus-creds` | flag | Forward `OCTOPUS_API_KEY`, `OCTOPUS_APIKEY`, `OCTOPUS_URL` and `OCTOPUS_CLI_SERVER` into the agent's environment, plus `OCTOPUS_CLI_API_KEY` if neither `OCTOPUS_API_KEY` nor `OCTOPUS_APIKEY` is forwarded. They are not forwarded otherwise |
| `--expose-octopus-license` | flag | Forward `OCTOPUS_SERVER_BASE64_LICENSE` into the agent's environment. It is not forwarded otherwise, not even with `--expose-octopus-creds` |
| `--expose-azure-creds` | flag | Forward `AZURE_STORAGE_ACCOUNT_KEY` into the agent's environment. It is not forwarded otherwise |
| `--expose-github-creds` | flag | Forward the host's `GH_TOKEN` into the agent's environment, unchecked, for `gh` and the GitHub API. It is not forwarded otherwise. Mutually exclusive with `--expose-github-package-creds` |
| `--expose-github-package-creds` | flag | For an agent that only needs to download packages from GHCR or other GitHub package feeds. Forward `GITHUB_PACKAGE_READ` and `GH_TOKEN` (read from `GH_TOKEN_PACKAGES`, which must be a `read:packages`-only classic PAT) into the agent's environment. Mutually exclusive with `--expose-github-creds` |
| `--expose-git-service-creds` | flag | Forward `GIT_SERVICE_TOKEN` into the agent's environment. It is not forwarded otherwise |
| `--expose-mailtrap-creds` | flag | Forward `MAILTRAP_USERNAME` and `MAILTRAP_PASSWORD` into the agent's environment. They are not forwarded otherwise |
| `--expose-dockerhub-creds` | flag | Forward `DOCKER_HUB_TOKEN` and `DOCKER_HUB_USERNAME` into the agent's environment. They are not forwarded otherwise |
| `--expose-irc-creds` | flag | Forward `IRC_USERNAME`, `IRC_PASSWORD` and `IRC_SERVER` into the agent's environment. They are not forwarded otherwise. This does not open network access to the server |
| `--expose-azurite` | flag | Forward the host's Azurite ports (10000-10002) into the guest; they are not forwarded otherwise |
| `--forward-port PORT` | integer, repeatable | Forward `PORT` on the host's loopback to the same port in the guest (a value can also be a comma-separated list), e.g. `--forward-port 64342` for the IDE's MCP server |
| `--forward-guest-port PORT` | integer, repeatable | Forward `PORT` on the guest's loopback to the same port on the host's `127.0.0.1` (a value can also be a comma-separated list), e.g. `--forward-guest-port 8081` to reach Octopus running in the guest |
| `--forward-remote [GUEST_PORT:]HOST:PORT` | string, repeatable | Make `PORT` on `HOST`, another machine the host can reach, available on `GUEST_PORT` (`PORT` when left out) on the guest's loopback (a value can also be a comma-separated list), e.g. `--forward-remote 192.168.1.147:11434` for an Ollama elsewhere on the LAN. The host's ssh makes the connection to `HOST`, so this works with external access disabled |

External access is disabled by default. The allowlist defaults to the endpoints Claude
Code itself uses, so it keeps working out of the box:

| Domain | Used for |
| --- | --- |
| `anthropic.com` | The Claude API (`api.`), login (`console.`), telemetry (`statsig.`) and MCP connectors configured on claude.ai (`mcp-proxy.`) — subdomains are included |
| `platform.claude.com`, `claude.ai` | Login and account access |

`--allow-domain`, `--expose-octopus`, `--expose-github`, `--expose-go`, `--expose-nuget`, `--expose-npm`, `--expose-maven`, `--expose-feedz`, `--expose-terraform` and `--expose-pypi` add to these:

```bash
./claude.sh --allow-domain github.com
```

# Updating Claude Code

Update Claude Code with:

```bash
vagrant ssh
sudo -u claude -H bash -lc 'npm update -g @anthropic-ai/claude-code'
```

# Running QWEN

Run `qwen.sh` or `qwen.ps1` to launch QWEN Code.

Both scripts accept optional override arguments that update the agent's configuration
(`modelProviders.openai[0]`) in the guest's `~/.qwen/settings.json`. That file is root-owned and
read-only to the agent, so settings changed inside a QWEN session (with `/model`, for example)
can't be saved there. Use these options instead, or edit `~/.qwen/settings.json` on the host and
reprovision. If the host has no `~/.qwen/settings.json`, the guest gets
[`examples/.qwen/settings.json`](examples/.qwen/settings.json) instead, which expects an
OpenAI-compatible model server at `http://localhost:8080/v1`. Pass `--expose-strata` to forward
one from the host's port 8080:

| Argument | Type | Description |
| --- | --- | --- |
| `--model NAME` | string | Override the model name (e.g. `gpt-oss:20b`) |
| `--reasoning-effort VALUE` | enum | Set reasoning effort: `none`, `low`, `medium`, `high`, or `max` |
| `--thinking VALUE` | enum | Set `capabilities.reasoning.defaultEffort` in settings.json to `low`, `medium`, `high`, or `xhigh`, creating the whole `capabilities.reasoning` object if it does not exist |
| `--context-window-size INTEGER` | integer | Override the context window size |
| `--disable-parallel-tool-calls` | flag | Set `generationConfig.extra_body.parallel_tool_calls` to `false` in settings.json, asking the model server to make at most one tool call per response. Like the other settings overrides, it stays in effect for later sessions, until `--enable-parallel-tool-calls` is passed. Mutually exclusive with `--enable-parallel-tool-calls` |
| `--enable-parallel-tool-calls` | flag | Set `generationConfig.extra_body.parallel_tool_calls` to `true` in settings.json, undoing `--disable-parallel-tool-calls`. It also stays in effect for later sessions |
| `--ollama-host HOST` | string | Override the Ollama server (default from settings.json) |
| `--resume [SESSION]`, `-r [SESSION]` | string, optional | Resume an earlier conversation (`qwen --resume`): the given session ID, or without one, pick from the project's past sessions (interactive sessions only; with `--prompt` the ID is required) |
| `--prompt TEXT`, `-p TEXT` | string | Run `TEXT` non-interactively (`qwen -p`), print the result and exit |
| `--append-system-prompt TEXT` | string | Add `TEXT` to the end of QWEN's system prompt for this session (`qwen --append-system-prompt`), in interactive sessions and `--prompt` runs alike |
| `--capture-session` | flag | When QWEN exits, save the session's ID to `session.json` in the directory the script was called from, as `{"session": {"id": "<id>"}}`, ready for `--resume`. Not written if the session saved nothing (for example, it was closed before the first message) |
| `--capture-output` | flag | With `--prompt`, save the run's final output (the text of QWEN's last reply, without its thinking or tool calls) to `output.txt` in the directory the script was called from. Works with or without `--stream`; not written if the run failed |
| `--allow-domain DOMAIN` | string, repeatable | Let the agent reach `DOMAIN` and its subdomains through the guest's proxy, (see below) |
| `--allow-cidr CIDR` | string, repeatable | Let the agent and its containers connect directly to the IPv4 or IPv6 range `CIDR` (or a single address) past the firewall, without the proxy (a value can also be a comma-separated list; see [Allowing address ranges](#allowing-address-ranges)); has no effect with `--enable-external-access` |
| `--allow-mcp-server NAME` | string, repeatable | Let QWEN start the MCP server `NAME` from its settings (a value can also be a comma-separated list, and a name can be a glob such as `*puppeteer*`). No MCP server starts otherwise: the guest's root-owned `/etc/qwen-code/settings.json` sets `mcp.allowed` to the servers given here. Without them, it sets an empty list and also denies every server with `mcp.excluded: ["*"]`, which the user's and project's settings can't override |
| `--enable-external-access` | flag | Give the agent normal network access; without it, everything except loopback and the proxy is blocked (see below) |
| `--expose-dockerhub` | flag | Let the guest's rootless Docker pull (but not push) images from Docker Hub while external access is disabled (see [Docker Hub pulls](#docker-hub-pulls)); has no effect with `--enable-external-access` |
| `--expose-mcr` | flag | Let the guest's rootless Docker pull images from Microsoft Container Registry (`mcr.microsoft.com`, e.g. `mcr.microsoft.com/mssql/server:2022-latest`) while external access is disabled (see [MCR pulls](#microsoft-container-registry-pulls)); has no effect with `--enable-external-access` |
| `--expose-ghcr` | flag | Let the guest's rootless Docker reach GitHub Container Registry (`ghcr.io`) while external access is disabled. **Not pull-only**: pushes get through too, and a warning is printed at startup (see [GHCR pulls](#github-container-registry-pulls)); has no effect with `--enable-external-access` |
| `--expose-octopus` | flag | Let the agent reach `octopus.com` and `octopus.app` (which hosts Octopus Cloud instances) and their subdomains through the guest's proxy, for Octopus Deploy. They are not allowed otherwise |
| `--expose-github` | flag | Let the agent reach `github.com`, `proxy.golang.org` and `sum.golang.org` and their subdomains through the guest's proxy, so the Go CLI can download modules. Note that this also lets the agent reach GitHub generally (including pushing with any token it has); they are not allowed otherwise |
| `--expose-go` | flag | Let the agent reach `go.dev`, `golang.org`, `dl.google.com` and `storage.googleapis.com` and their subdomains through the guest's proxy, so Go distributions can be downloaded from the Go homepage. They are not allowed otherwise |
| `--expose-nuget` | flag | Let the agent reach `api.nuget.org` and its subdomains through the guest's proxy, so NuGet packages can be restored from nuget.org. It is not allowed otherwise |
| `--expose-npm` | flag | Let the agent reach `registry.npmjs.org` and `registry.yarnpkg.com` and their subdomains through the guest's proxy, so packages can be installed with npm or Yarn from the npm registry. They are not allowed otherwise |
| `--expose-maven` | flag | Let the agent reach `repo.maven.apache.org`, `repo1.maven.org`, `oss.sonatype.org`, `central.sonatype.com` and `jitpack.io` and their subdomains through the guest's proxy, so Maven artifacts can be resolved from Maven Central, Sonatype (including snapshots) and JitPack. They are not allowed otherwise |
| `--expose-feedz` | flag | Let the agent reach `f.feedz.io` and its subdomains through the guest's proxy, so packages can be restored from Feedz.io feeds. It is not allowed otherwise |
| `--expose-terraform` | flag | Let the agent reach `registry.terraform.io` and its subdomains through the guest's proxy, for the Terraform registry. It is not allowed otherwise |
| `--expose-pypi` | flag | Let the agent reach `pypi.org` and `files.pythonhosted.org` and their subdomains through the guest's proxy, so Python packages can be installed with pip from PyPI. They are not allowed otherwise |
| `--persist-expose-<service>` | flag | One for each of `--expose-octopus`, `--expose-github`, `--expose-go`, `--expose-nuget`, `--expose-npm`, `--expose-maven`, `--expose-feedz`, `--expose-terraform` and `--expose-pypi` (for example `--persist-expose-maven`). Does what the `--expose-` option does, and also saves its domains in the guest, so every later session allows them too. It is meant for concurrent access to the sandbox: sessions share one allowlist and one set of firewall rules, so a plain `--expose-` option can disable network access for another running session halfway through, whereas persisted domains stay in every session's allowlist |
| `--clear-persisted-exposures` | flag | Remove every domain saved by a `--persist-expose-<service>` option. Applied before this session's own `--persist-expose-` options, so it can be combined with them |
| `--persist-claude` | flag | Save the hostnames Claude Code needs (`anthropic.com`, `platform.claude.com`, `claude.ai`) in the guest, so every later session allows them too. It is for concurrent access: a session started by a script that doesn't allow them, such as `qwen.sh`, replaces the shared allowlist and would otherwise cut a running Claude session off. `--clear-persisted-exposures` removes them |
| `--persist-expose-dockerhub`, `--persist-expose-mcr` | flag | Do what `--expose-dockerhub` and `--expose-mcr` do, and also save the registry in the guest, so every later session with external access disabled lets Docker reach it too. Like the domain options, they are for concurrent access: the last session to start sets which registries Docker may reach, so a plain `--expose-dockerhub` or `--expose-mcr` can cut another running session's pulls off halfway through. `--clear-persisted-exposures` removes them |
| `--expose-octopus-creds` | flag | Forward `OCTOPUS_API_KEY`, `OCTOPUS_APIKEY`, `OCTOPUS_URL` and `OCTOPUS_CLI_SERVER` into the agent's environment, plus `OCTOPUS_CLI_API_KEY` if neither `OCTOPUS_API_KEY` nor `OCTOPUS_APIKEY` is forwarded. They are not forwarded otherwise |
| `--expose-octopus-license` | flag | Forward `OCTOPUS_SERVER_BASE64_LICENSE` into the agent's environment. It is not forwarded otherwise, not even with `--expose-octopus-creds` |
| `--expose-azure-creds` | flag | Forward `AZURE_STORAGE_ACCOUNT_KEY` into the agent's environment. It is not forwarded otherwise |
| `--expose-github-creds` | flag | Forward the host's `GH_TOKEN` into the agent's environment, unchecked, for `gh` and the GitHub API. It is not forwarded otherwise. Mutually exclusive with `--expose-github-package-creds` |
| `--expose-github-package-creds` | flag | For an agent that only needs to download packages from GHCR or other GitHub package feeds. Forward `GITHUB_PACKAGE_READ` and `GH_TOKEN` (read from `GH_TOKEN_PACKAGES`, which must be a `read:packages`-only classic PAT) into the agent's environment. Mutually exclusive with `--expose-github-creds` |
| `--expose-git-service-creds` | flag | Forward `GIT_SERVICE_TOKEN` into the agent's environment. It is not forwarded otherwise |
| `--expose-mailtrap-creds` | flag | Forward `MAILTRAP_USERNAME` and `MAILTRAP_PASSWORD` into the agent's environment. They are not forwarded otherwise |
| `--expose-dockerhub-creds` | flag | Forward `DOCKER_HUB_TOKEN` and `DOCKER_HUB_USERNAME` into the agent's environment. They are not forwarded otherwise |
| `--expose-irc-creds` | flag | Forward `IRC_USERNAME`, `IRC_PASSWORD` and `IRC_SERVER` into the agent's environment. They are not forwarded otherwise. This does not open network access to the server |
| `--expose-azurite` | flag | Forward the host's Azurite ports (10000-10002) into the guest; they are not forwarded otherwise |
| `--expose-strata [PORT]` | flag, optional integer | Forward the host's Strata port into the guest: 8080, or `PORT` if one is given (1-65535). It is not forwarded otherwise |
| `--expose-ollama` | flag | Forward the host's Ollama port (11434) into the guest; it is not forwarded otherwise |
| `--forward-port PORT` | integer, repeatable | Forward `PORT` on the host's loopback to the same port in the guest (a value can also be a comma-separated list), e.g. `--forward-port 64342` for the IDE's MCP server |
| `--forward-guest-port PORT` | integer, repeatable | Forward `PORT` on the guest's loopback to the same port on the host's `127.0.0.1` (a value can also be a comma-separated list), e.g. `--forward-guest-port 8081` to reach Octopus running in the guest |
| `--forward-remote [GUEST_PORT:]HOST:PORT` | string, repeatable | Make `PORT` on `HOST`, another machine the host can reach, available on `GUEST_PORT` (`PORT` when left out) on the guest's loopback (a value can also be a comma-separated list), e.g. `--forward-remote 192.168.1.147:11434` for an Ollama elsewhere on the LAN. The host's ssh makes the connection to `HOST`, so this works with external access disabled |

```bash
# Launch with a specific model and reasoning effort
./qwen.sh --model gpt-oss:20b --reasoning-effort high

# Launch with a custom context window size and Ollama host
./qwen.ps1 --context-window-size 128000 --ollama-host 192.168.1.100
```

## Restricting network access

All four launch scripts go through `agent-session`, a root-owned wrapper installed in the guest
by the `agent-proxy` provisioner. It sets up the session's network restrictions, runs the
agent, and takes the firewall rules down again when the session ends. If a restriction that
was asked for cannot be set up, the agent is not started.

### The domain proxy

`--allow-domain DOMAIN` (repeatable; a value can also be a comma-separated list) starts a
proxy in the guest that only reaches the listed domains and their subdomains: `github.com`
also allows `api.github.com`. The agent is pointed at it through `HTTP_PROXY`/`HTTPS_PROXY`
(and their lower-case forms), with `NO_PROXY` covering loopback so the forwarded host ports
are still reached directly. Requests for any other host, IP literals included, are refused
with a 403.

The proxy is [tinyproxy](https://tinyproxy.github.io/) on `127.0.0.1:8888`, plus a
[dnsmasq](https://thekelleys.org.uk/dnsmasq/doc.html) DNS forwarder on `127.0.0.1:5300` that
only resolves the allowed domains. Both run as their own system account, `agent-proxy`, as
the `agent-proxy` and `agent-proxy-dns` systemd units. The allowlist is in
`/etc/agent-proxy/allowed-domains`, and the services log to the journal
(`journalctl -u agent-proxy -u agent-proxy-dns`).

With `--enable-external-access`, the proxy only applies to tools that honour the proxy
variables. Anything that ignores them still has the normal network.

### Allowing address ranges

`--allow-cidr CIDR` (repeatable; a value can also be a comma-separated list) lets
connections to an IPv4 or IPv6 address range through the firewall described below, for
example a database or an internal service on the LAN:

```bash
./claude.sh --allow-cidr 10.20.0.0/16 --allow-cidr 192.168.1.50,fd00:1234::/64
```

A bare address is taken as a single host (`/32` or `/128`), and host bits are cleared
(`10.1.2.3/8` becomes `10.0.0.0/8`); anything that isn't an address or range stops the
launch. The range is reached directly, not through the proxy, by every account in the guest
(the agent's included) and by containers the agent starts. DNS is not opened up: lookups are
still answered by the proxy's forwarder for the allowed domains alone, even when the
resolver they were sent to is inside the range, so reach hosts in it by address or add
their domains with `--allow-domain`. `0.0.0.0/0` or `::/0` lifts the firewall for that
address family entirely. With `--enable-external-access`, the option has no effect.

### External access is disabled by default

Unless `--enable-external-access` is passed, the launch scripts ask `agent-session` (with its
`--disable-external-access` flag) to add guest firewall rules (iptables/ip6tables) that reject all
new outbound connections except over the loopback interface, for the length of the session.
Only `root`, `vagrant` and the proxy's `agent-proxy` account are exempt, so processes run by
other accounts can't be used to get around it, and the proxy becomes the agent's only way
out. SSH keeps working, as do all the forwarded ports (the `-R` ports and the `-L` port),
because they are loopback traffic in the guest. The rules are removed when the session ends.

DNS that would leave the guest, including systemd-resolved's queries to its upstream servers,
is redirected to the proxy's DNS forwarder, so only the allowed domains resolve. A session
with external access disabled always rewrites the allowlist, to empty if no `--allow-domain` was given, so
an earlier session's domains are never left reachable. While the rules are in place, DHCP
lease renewal is blocked, and lookups by `root` and `vagrant` through systemd-resolved are
limited to the allowed domains too.

The rules also cover containers. The agent's rootless Docker can't get a network namespace
of its own in this guest, so its bridges sit in the guest's namespace, and container traffic
(kind clusters included) is forwarded through the guest rather than leaving through OUTPUT,
where the per-account rules above apply. Docker and ufw both rewrite the `filter` table's
FORWARD chain, and Docker moves its own jumps back to the top every time it starts a
container, so a jump added at launch can't be relied on to run first. The control is an
nftables table of its own, `inet agent_egress`, hooked on forward at priority -100, which
the kernel evaluates before the `filter` tables (priority 0) whatever order those are in:

- Accepted: traffic going out to a Docker bridge (`docker0`, or `br-*` for user-defined
  networks such as kind's). That covers containers talking to each other and the guest
  reaching published container ports, such as the SQL Server container on 127.0.0.1:1433.
  The reply direction of connections that were let in is accepted too.
- Rejected (with an ICMP "administratively prohibited"): everything else, so the internet,
  the host (192.168.121.1) and any network behind it. Containers' DNS goes with it, since
  they use the host's resolver directly.

It accepts by outgoing interface, not by address range such as `172.16.0.0/12`. A
`172.16/12` address that isn't a Docker network (a LAN host behind the host, say) is still
rejected, and networks created during the session work without being looked up. A
container's connection to the outside opened before the session started is cut off too,
because only reply-direction packets are accepted as established.

**Images can't be pulled while external access is off**, except from Docker Hub with
`--expose-dockerhub` (see [Docker Hub pulls](#docker-hub-pulls)) and from Microsoft Container
Registry with `--expose-mcr` (see [MCR pulls](#microsoft-container-registry-pulls)), and from GitHub Container
Registry with `--expose-ghcr` (see [GHCR pulls](#github-container-registry-pulls)), which is not pull-only. Without them, neither dockerd
(`docker pull`) nor the containerd inside a kind node can reach a registry, so an image a
deployment needs has to be present already: pull it from a session started with
`--enable-external-access`, and load it into kind with `kind load docker-image IMAGE`. A pod
whose image isn't loaded will sit in `ErrImagePull`/`ImagePullBackOff`.

`AGENT_NO_EXTERNAL_FWD`, a chain attached to the `filter` table's FORWARD chain, applies
the same policy as a second layer for whenever it does come first. Both are installed and
removed together with the rest, and `nft` (the `nftables` package) is required: without it,
the session doesn't start.

Because only loopback is allowed, an `--ollama-host` pointing at another machine will be
unreachable; leave Ollama on the host's localhost and pass `--expose-ollama` instead, or reach
the other machine through the host with `--forward-remote HOST:11434`. Concurrent
sessions share the rules and the allowlist: the first one to exit lifts the rules for the
others, and the last one to start sets the allowlist for all of them.

Arguments are left alone when not passed, which is how the IDE typically calls these scripts.
An unrecognized argument causes an error and non-zero exit.

### Docker Hub pulls

With external access disabled, image pulls fail too, so images have to be in the guest
already. `--expose-dockerhub` makes an exception for pulls from Docker Hub, and only pulls.

The agent's rootless `dockerd` always sends its registry traffic through a second tinyproxy,
`agent-docker-proxy` on `127.0.0.1:8889`, set in
`/etc/systemd/user/docker.service.d/agent-proxy.conf`. Outside a session, and with
`--enable-external-access`, that proxy lets everything through. With external access
disabled it refuses everything, `--expose-dockerhub` included, except the MCR hosts with
`--expose-mcr` and the GHCR hosts with `--expose-ghcr`.

With `--expose-dockerhub`, images come from a pull-through mirror of Docker Hub instead:
`agent-docker-mirror` on `127.0.0.1:5100` (the `docker-registry` package, in proxy mode),
which `dockerd` is pointed at with `--registry-mirror` in the same drop-in. The mirror runs as
the proxy's account, which the firewall lets out. A registry in proxy mode refuses pushes, and
`dockerd` has no other way to reach Docker Hub, so images can come in but not go out. The
mirror only runs during such a session. Outside one, `dockerd` finds it stopped and goes to
Docker Hub directly. It keeps its cache in `/var/lib/agent-docker-mirror` between sessions.
Neither the mirror nor the proxy is restarted with `dockerd`, so running containers are left
alone.

Things to be aware of:

- This covers `docker pull`, `docker run` and the base images in `docker build`, which `dockerd`
  fetches itself, for Docker Hub images only. It doesn't cover pulls made from inside
  containers, such as kind's containerd. For kind, pull with Docker and then use
  `kind load docker-image`.
- `docker push` fails in these sessions, to Docker Hub as well as anywhere else.
- The mirror pulls anonymously, so Docker Hub's anonymous rate limits apply.
- A `registry-mirrors` entry in the agent's own `~/.config/docker/daemon.json` clashes with
  the `--registry-mirror` flag and stops `dockerd` from starting.
- If a pull fails, `journalctl -u agent-docker-mirror` shows what the mirror saw.

### Containers and hidepid

`/proc` is mounted with `hidepid=2`, so the agent can't read other accounts' command lines. That
also hides the agent's own `systemd --user` process, which `runc` looks up through
`busctl --user status` before it creates a container's cgroup. Without help, every container fails
with `unable to start unit "docker-….scope" … Interactive authentication required`.

The `agent-proxy` provisioner installs a small `busctl` wrapper in `/usr/local/lib/agent-docker` that
supplies the missing `OwnerUID`. Only the agent's `dockerd` has that directory on its `PATH`. If the
error comes back, the `proc-hidepid` provisioner prints a warning on `vagrant up`. To reinstall the
wrapper, with no agent session running since it can restart `dockerd` and stop its containers:

```
vagrant provision --provision-with agent-proxy,proc-hidepid
```

### Microsoft Container Registry pulls

`--expose-mcr` does the same for Microsoft Container Registry, so images such as
`mcr.microsoft.com/mssql/server:2022-latest` can be pulled under their usual names:

```bash
./claude.sh --expose-mcr
# then, inside the session:
docker run -e ACCEPT_EULA=Y -e MSSQL_SA_PASSWORD='<password>' -p 1433:1433 -d mcr.microsoft.com/mssql/server:2022-latest
```

`--registry-mirror` only applies to Docker Hub, so there is no mirror here. Instead the
Docker proxy (`agent-docker-proxy`) lets `dockerd` through to `mcr.microsoft.com` and the
regional blob endpoints it redirects downloads to (`*.data.mcr.microsoft.com`), and to nothing
else. The guarantee that this is pull-only comes from MCR rather than the sandbox: MCR is
Microsoft's read-only public registry, and nobody else can push to it. The hosts are listed in
`MCR_FILTER` in the `Vagrantfile`.

Things to be aware of:

- All of MCR is reachable, not just `mssql/server`. The Docker proxy filters by host, so it
  can't limit pulls to particular repositories.
- As with Docker Hub, this covers `dockerd` only, not kind's containerd; use
  `kind load docker-image` for kind.
- The agent can send requests through the Docker proxy on `127.0.0.1:8889` too, but only to
  the MCR hosts.
- It can be combined with `--expose-dockerhub`.
- If a pull fails, `journalctl -u agent-docker-proxy` shows the connections the proxy allowed
  and refused.

### GitHub Container Registry pulls

> [!WARNING]
> Unlike `--expose-dockerhub` and `--expose-mcr`, `--expose-ghcr` is **not pull-only**. The
> launchers print a warning at startup whenever it is given.

`--expose-ghcr` lets `dockerd` reach GitHub Container Registry the same way `--expose-mcr`
does for MCR, so images such as `ghcr.io/OWNER/IMAGE:TAG` can be pulled under their usual
names:

```bash
./claude.sh --expose-ghcr
# then, inside the session:
docker pull ghcr.io/OWNER/IMAGE:TAG
```

The Docker proxy lets `dockerd` through to `ghcr.io` and the host it redirects blob downloads
to (`pkg-containers.githubusercontent.com`), and to nothing else. The hosts are listed in
`GHCR_FILTER` in the `Vagrantfile`. There is no mirror, because `--registry-mirror` only applies
to Docker Hub.

Why this lets pushes through:

- GHCR accepts pushes from any token with the `write:packages` scope. MCR's guarantee came from
  MCR refusing pushes; GHCR gives no such guarantee.
- The proxy only sees which host each HTTPS connection is for. It can't tell a pull from a push.
- `GH_TOKEN_PACKAGES` is checked to be `read:packages` only (see
  [Host environment variables](#host-environment-variables)), so it can't push. But the agent
  can `docker login ghcr.io` with any other token it comes across, and push to that account.
  That includes an attacker's own token supplied in a prompt, which would let data be sent out
  of the sandbox to the attacker's packages.
- The agent can also send requests to the GHCR hosts directly through the Docker proxy on
  `127.0.0.1:8889`, for example with `curl` or `oras`, not only through `dockerd`.

Use it only for sessions where that risk is acceptable. For public images, pulling with
`--enable-external-access` in a separate session and using the image afterwards avoids it.

Things to be aware of:

- To pull private images, pass `--expose-github-package-creds` and log in inside the session with
  `printf '%s' "$GH_TOKEN" | docker login ghcr.io -u USER --password-stdin`.
- As with MCR, this covers `dockerd` only, not kind's containerd; use `kind load docker-image`
  for kind.
- It can be combined with `--expose-dockerhub` and `--expose-mcr`.
- If a pull fails, `journalctl -u agent-docker-proxy` shows the connections the proxy allowed
  and refused.

# Configuring IDE MCP server

> [!WARNING]
> The port that the IntelliJ MCP server listens on is unique to each host. The port in `claude.sh` or `claude.ps1` must be updated to match the port that the MCP server is listening on.

In InteliJ IDEA and other JetBrains IDEs, you can configure the script to be called by navigating to Tools > Claude Code > Claude Command.

![Claude launch command](launch.png)

Enable the MCP server by navigating to Tools > MCP Server.

![MCP Server](mcp.png)

# Bazzite setup

The following dependencies are required for the vagrant libvirt provider:

```
rpm-ostree install \
  qemu-kvm \
  libvirt-daemon-driver-qemu \
  libvirt-daemon-config-network \
  libvirt-daemon-driver-network \
  libvirt-daemon-driver-storage-core \
  libvirt-client \
  libvirt-devel ruby-devel libxslt-devel libxml2-devel

vagrant plugin install vagrant-libvirt

grep -E '^libvirt:' /etc/group || grep -E '^libvirt:' /usr/lib/group | sudo tee -a /etc/group
sudo usermod -aG libvirt "$USER"
sudo systemctl enable --now virtqemud.socket virtnetworkd.socket virtstoraged.socket

sudo firewall-cmd --zone=libvirt --add-service=nfs --add-service=rpc-bind --add-service=mountd --permanent
sudo firewall-cmd --reload
sudo systemctl enable --now nfs-server


```