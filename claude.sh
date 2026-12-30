#!/bin/bash

export VAGRANT_DOTFILE_PATH="${VAGRANT_DOTFILE_PATH:-$HOME/.vagrant-dots/aivagrantsandbox}"

# --allow-domain DOMAIN (repeatable; a value may also be a comma-separated list) lets the
# agent reach that domain and its subdomains through the guest's allowlisting proxy.
# Every other outbound connection is refused for the session by default, so the agent
# needs the Anthropic API among the allowed domains to work at all; --enable-external-access
# lifts that and leaves the network open. Both are handled in the guest by agent-session
# (which takes --disable-external-access); see the Vagrantfile. The allowlist starts out as
# the domains Claude Code itself needs; --allow-domain adds to it.
# --expose-azurite forwards the Azurite emulator's ports on the host (10000-10002: blob,
# queue and table storage) into the guest; they are not forwarded otherwise.
enable_external_access=0
# With --expose-dockerhub, the guest's rootless dockerd can pull images from Docker Hub
# while external access is disabled (the agent itself still cannot reach it). It pulls
# through a mirror that refuses pushes, so it is not a way to send data out. See
# DOCKER_HUB_MIRROR_PORT in the Vagrantfile.
# With --expose-mcr, the same goes for Microsoft Container Registry (mcr.microsoft.com,
# e.g. mcr.microsoft.com/mssql/server:2022-latest). Its hosts are let through the
# guest's Docker proxy; MCR is read-only to everyone but Microsoft. See MCR_FILTER in
# the Vagrantfile.
# With --expose-ghcr, the same goes for GitHub Container Registry (ghcr.io), through the
# Docker proxy like MCR. Unlike MCR it is NOT pull-only: GHCR accepts pushes from any
# token with write:packages, so a warning is printed at startup. See GHCR_FILTER in the
# Vagrantfile.
expose_dockerhub=0
expose_mcr=0
expose_ghcr=0
expose_azurite=0

# --expose-GROUP-creds forwards one group of the optional credentials the host pushed into
# the guest at `vagrant up` to the agent, for this session only:
#   --expose-octopus-creds      OCTOPUS_API_KEY OCTOPUS_URL OCTOPUS_APIKEY
#                               OCTOPUS_CLI_SERVER
#                               OCTOPUS_CLI_API_KEY (only if neither OCTOPUS_API_KEY
#                               nor OCTOPUS_APIKEY is forwarded)
#   --expose-octopus-license    OCTOPUS_SERVER_BASE64_LICENSE
#   --expose-azure-creds        AZURE_STORAGE_ACCOUNT_KEY
#   --expose-github-creds       GH_TOKEN (the host GH_TOKEN)
#   --expose-github-package-creds GITHUB_PACKAGE_READ GH_TOKEN (from GH_TOKEN_PACKAGES, read:packages only)
#                               the two github groups are mutually exclusive
#   --expose-git-service-creds  GIT_SERVICE_TOKEN
#   --expose-mailtrap-creds     MAILTRAP_USERNAME MAILTRAP_PASSWORD
#   --expose-dockerhub-creds    DOCKER_HUB_TOKEN DOCKER_HUB_USERNAME
#   --expose-irc-creds          IRC_USERNAME IRC_PASSWORD IRC_SERVER
# None of them reach the agent otherwise. ANTHROPIC_API_KEY is not affected. See
# HOST_CREDENTIAL_GROUPS in the Vagrantfile.
expose_creds=()

# With --prompt (or -p), Claude Code runs the prompt non-interactively (`claude -p`),
# prints the result and exits instead of opening an interactive session. Tracked
# separately from the text so that an empty prompt still counts as having been given.
prompt=
have_prompt=0

# --append-system-prompt TEXT adds instructions to the end of Claude Code's default system
# prompt for this session (`claude --append-system-prompt`), in an interactive session or a
# --prompt run alike. Tracked separately from the text, like the prompt, so that an empty
# one is still passed.
append_system_prompt=
have_append_system_prompt=0

# --model NAME overrides the model Claude Code would otherwise use, for this session only
# (`claude --model NAME`). NAME is anything claude accepts: an alias such as opus or
# sonnet, or a full model ID. Left alone when not passed, or passed empty.
model=

# --resume [SESSION] resumes an earlier conversation (`claude --resume`). With a session
# ID (or name) it goes straight to that one; without, claude shows its picker of the
# project's past sessions, which needs an interactive session. The value is optional, so
# the next argument is only taken as one when it does not start with "-".
resume=0
resume_session=

# With --capture-session, the ID of the session is saved to session.json in the directory
# this script was called from when claude exits, as {"session": {"id": "<id>"}}, so that a
# later run can pick it up again with --resume. See the end of this script.
capture_session=0

# With --stream as well, the output of a --prompt run is shown as it is generated rather
# than all at once when claude finishes. See where launch_cmd is built below.
stream=0

# With --token-usage as well, the token counts of a --stream run are saved to
# tokenusage.json in the directory this script was called from, in the same form qwen.sh
# writes them.
token_usage=0

# With --capture-output, the final result of a --prompt run (the text of claude's last
# reply, without its thinking or tool calls) is saved to output.txt in the directory this
# script was called from. See the end of this script.
capture_output=0

# Host ports to forward into the guest, from each --forward-port (repeatable; a value may
# also be a comma-separated list). Each becomes -R PORT:127.0.0.1:PORT, so a service on the
# host's loopback is reachable on the same port on the guest's.
forward_ports=()
# Guest ports to forward to the host, from each --forward-guest-port (same format). Each
# becomes -L 127.0.0.1:PORT:127.0.0.1:PORT, so a service on the guest's loopback is
# reachable on the same port on the host's loopback (and not from other machines).
forward_guest_ports=()
add_forward_ports() {
  local flag=$1 parts p
  IFS=, read -r -a parts <<< "$2"
  for p in ${parts[@]+"${parts[@]}"}; do
    p=$(printf '%s' "$p" | tr -d '[:space:]')
    [ -n "$p" ] || continue
    if ! [[ $p =~ ^[0-9]{1,5}$ ]] || [ $((10#$p)) -lt 1 ] || [ $((10#$p)) -gt 65535 ]; then
      echo "claude.sh: $flag: '$p' is not a port number (1-65535)" >&2
      exit 1
    fi
    if [ "$flag" = --forward-port ]; then
      forward_ports+=($((10#$p)))
    else
      forward_guest_ports+=($((10#$p)))
    fi
  done
}
# MCP servers claude may start, from each --allow-mcp-server (repeatable; a value may also
# be a comma-separated list). They become allowedMcpServers in the guest's root-owned
# /etc/claude-code/managed-settings.json, which is updated for every session, so with none
# given no MCP server starts. claude allows only letters, digits, "-" and "_" in a name.
allowed_mcp_servers=()
add_allowed_mcp_servers() {
  # Split with read rather than an unquoted $1, which would also expand a glob such as
  # "*puppeteer*" against the files in the current directory.
  local s parts=()
  IFS=, read -r -a parts <<< "$1"
  for s in ${parts[@]+"${parts[@]}"}; do
    s=${s#"${s%%[![:space:]]*}"}
    s=${s%"${s##*[![:space:]]}"}
    [ -n "$s" ] || continue
    if ! [[ $s =~ ^[A-Za-z0-9_-]+$ ]]; then
      echo "claude.sh: --allow-mcp-server: '$s' is not an MCP server name (letters, digits, '-' and '_')" >&2
      exit 1
    fi
    allowed_mcp_servers+=("$s")
  done
}

# Services on other machines to reach from the guest, from each --forward-remote
# (repeatable; a value may also be a comma-separated list), as [GUEST_PORT:]HOST:PORT.
# Each becomes -R GUEST_PORT:HOST:PORT, so GUEST_PORT (PORT when left out) on the guest's
# loopback reaches PORT on HOST, e.g. --forward-remote 192.168.1.147:11434 for an Ollama
# elsewhere on the LAN. The connection to HOST is made by ssh on the host, not from the
# guest, so it works with external access disabled, and HOST is resolved by the host.
forward_remotes=()
add_forward_remotes() {
  local parts r gport host port p
  local re='^(([0-9]{1,5}):)?([A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?):([0-9]{1,5})$'
  IFS=, read -r -a parts <<< "$1"
  for r in ${parts[@]+"${parts[@]}"}; do
    r=$(printf '%s' "$r" | tr -d '[:space:]')
    [ -n "$r" ] || continue
    if ! [[ $r =~ $re ]]; then
      echo "claude.sh: --forward-remote: '$r' is not [GUEST_PORT:]HOST:PORT" >&2
      exit 1
    fi
    gport=${BASH_REMATCH[2]:-${BASH_REMATCH[5]}}
    host=${BASH_REMATCH[3]}
    port=${BASH_REMATCH[5]}
    for p in "$gport" "$port"; do
      if [ $((10#$p)) -lt 1 ] || [ $((10#$p)) -gt 65535 ]; then
        echo "claude.sh: --forward-remote: '$p' in '$r' is not a port number (1-65535)" >&2
        exit 1
      fi
    done
    forward_remotes+=("$((10#$gport)):$host:$((10#$port))")
  done
}
# anthropic.com and its subdomains cover the API (api.), login (console.), telemetry
# (statsig.) and MCP connectors configured on claude.ai (mcp-proxy.); platform.claude.com
# and claude.ai cover login too. --expose-octopus adds octopus.com and octopus.app
# (Octopus Cloud instances), for Octopus Deploy; they are not allowed otherwise.
allow_domains=(anthropic.com platform.claude.com claude.ai)
# --allow-cidr CIDR (repeatable; a value may also be a comma-separated list) lets the
# agent, and the containers it starts, connect directly to that IPv4 or IPv6 address
# range (or a single address) while external access is disabled, bypassing the proxy.
# DNS still only resolves the allowed domains. Has no effect with
# --enable-external-access.
allow_cidrs=()
# Domains the --persist-expose-SERVICE options ask to keep: they are allowed for this
# session like --expose-SERVICE ones, and also saved in the guest (--persist-domain), so
# every later session allows them too, until --clear-persisted-exposures removes them all.
# They exist to allow concurrent access to the sandbox. Sessions share one allowlist and
# one set of firewall rules, so a plain --expose-SERVICE session can disable network
# access for another session halfway through: the last to start replaces the allowlist
# (dropping the other's domains), and the first to finish lifts the firewall for all.
# Persisted domains are in every session's allowlist, so no session can take them away.
# --persist-expose-dockerhub and --persist-expose-mcr are --expose-dockerhub and --expose-mcr
# that are also saved in the guest (--persist-docker), so every later session lets dockerd
# reach them too. Like the domain ones, they allow concurrent access to the sandbox: the last
# session to start sets which registries dockerd may reach, so a plain --expose- session can
# cut off another one's pulls halfway through.
persist_domains=()
clear_persisted=0
persist_docker=()
# --persist-claude saves the hostnames Claude Code itself needs (anthropic.com,
# platform.claude.com, claude.ai) in the guest, so every later session allows them too.
# For concurrent access: a session started by a script that does not allow them (qwen's)
# replaces the shared allowlist and would otherwise cut off a running Claude session.
# add_exposed_domains FLAG DOMAIN...: allows the domains, and persists them when FLAG is a
# --persist-expose-* one.
add_exposed_domains() {
  local flag=$1
  shift
  allow_domains+=("$@")
  case $flag in
    --persist-expose-*) persist_domains+=("$@") ;;
  esac
}

while [ $# -gt 0 ]; do
  case $1 in
    --enable-external-access)
      enable_external_access=1
      shift
      ;;
    --expose-dockerhub)
      expose_dockerhub=1
      shift
      ;;
    --expose-mcr)
      expose_mcr=1
      shift
      ;;
    --persist-expose-dockerhub)
      expose_dockerhub=1
      persist_docker+=(dockerhub)
      shift
      ;;
    --persist-expose-mcr)
      expose_mcr=1
      persist_docker+=(mcr)
      shift
      ;;
    --expose-ghcr)
      expose_ghcr=1
      shift
      ;;
    --persist-claude)
      persist_domains+=(anthropic.com platform.claude.com claude.ai)
      shift
      ;;
    --clear-persisted-exposures)
      clear_persisted=1
      shift
      ;;
    --expose-octopus | --persist-expose-octopus)
      add_exposed_domains "$1" octopus.com octopus.app
      shift
      ;;
    --expose-github | --persist-expose-github)
      add_exposed_domains "$1" github.com proxy.golang.org sum.golang.org
      shift
      ;;
    --expose-go | --persist-expose-go)
      add_exposed_domains "$1" go.dev golang.org dl.google.com storage.googleapis.com
      shift
      ;;
    --expose-nuget | --persist-expose-nuget)
      add_exposed_domains "$1" api.nuget.org
      shift
      ;;
    --expose-npm | --persist-expose-npm)
      add_exposed_domains "$1" registry.npmjs.org registry.yarnpkg.com
      shift
      ;;
    --expose-maven | --persist-expose-maven)
      add_exposed_domains "$1" repo.maven.apache.org repo1.maven.org oss.sonatype.org central.sonatype.com jitpack.io
      shift
      ;;
    --expose-feedz | --persist-expose-feedz)
      add_exposed_domains "$1" f.feedz.io
      shift
      ;;
    --expose-terraform | --persist-expose-terraform)
      add_exposed_domains "$1" registry.terraform.io
      shift
      ;;
    --expose-pypi | --persist-expose-pypi)
      add_exposed_domains "$1" pypi.org files.pythonhosted.org
      shift
      ;;
    --expose-octopus-license)
      expose_creds+=(octopus-license)
      shift
      ;;
    --expose-octopus-creds | --expose-azure-creds | --expose-github-creds | --expose-github-package-creds | --expose-git-service-creds | --expose-mailtrap-creds | --expose-dockerhub-creds | --expose-irc-creds)
      group=${1#--expose-}
      expose_creds+=("${group%-creds}")
      shift
      ;;
    --expose-azurite)
      expose_azurite=1
      shift
      ;;
    --allow-mcp-server)
      [ $# -ge 2 ] || { echo "claude.sh: $1 needs a value" >&2; exit 1; }
      add_allowed_mcp_servers "$2"
      shift 2
      ;;
    --forward-remote)
      [ $# -ge 2 ] || { echo "claude.sh: $1 needs a value" >&2; exit 1; }
      add_forward_remotes "$2"
      shift 2
      ;;
    --forward-port | --forward-guest-port)
      [ $# -ge 2 ] || { echo "claude.sh: $1 needs a value" >&2; exit 1; }
      add_forward_ports "$1" "$2"
      shift 2
      ;;
    --allow-domain)
      [ $# -ge 2 ] || { echo "claude.sh: $1 needs a value" >&2; exit 1; }
      allow_domains+=("$2")
      shift 2
      ;;
    --allow-cidr)
      [ $# -ge 2 ] || { echo "claude.sh: $1 needs a value" >&2; exit 1; }
      allow_cidrs+=("$2")
      shift 2
      ;;
    --stream)
      stream=1
      shift
      ;;
    --token-usage)
      token_usage=1
      shift
      ;;
    --capture-session)
      capture_session=1
      shift
      ;;
    --capture-output)
      capture_output=1
      shift
      ;;
    --prompt | -p)
      [ $# -ge 2 ] || { echo "claude.sh: $1 needs a value" >&2; exit 1; }
      prompt=$2
      have_prompt=1
      shift 2
      ;;
    --append-system-prompt)
      [ $# -ge 2 ] || { echo "claude.sh: $1 needs a value" >&2; exit 1; }
      append_system_prompt=$2
      have_append_system_prompt=1
      shift 2
      ;;
    --model)
      [ $# -ge 2 ] || { echo "claude.sh: $1 needs a value" >&2; exit 1; }
      model=$2
      shift 2
      ;;
    --resume | -r)
      resume=1
      if [ $# -ge 2 ] && [ -n "$2" ] && [[ $2 != -* ]]; then
        resume_session=$2
        shift 2
      else
        shift
      fi
      ;;
    *)
      echo "claude.sh: unknown argument: $1 (expected --allow-domain DOMAIN, --allow-cidr CIDR, --allow-mcp-server NAME, --model NAME, --resume [SESSION], --prompt TEXT, --append-system-prompt TEXT, --stream, --token-usage, --capture-session, --capture-output, --forward-port PORT, --forward-guest-port PORT, --forward-remote [GUEST_PORT:]HOST:PORT, --expose-dockerhub, --expose-mcr, --expose-ghcr, --expose-octopus, --expose-github, --expose-go, --expose-nuget, --expose-npm, --expose-maven, --expose-feedz, --expose-terraform, --expose-pypi, --persist-expose-octopus, --persist-expose-github, --persist-expose-go, --persist-expose-nuget, --persist-expose-npm, --persist-expose-maven, --persist-expose-feedz, --persist-expose-terraform, --persist-expose-pypi, --persist-expose-dockerhub, --persist-expose-mcr, --persist-claude, --clear-persisted-exposures, --expose-octopus-creds, --expose-octopus-license, --expose-azure-creds, --expose-github-creds, --expose-github-package-creds, --expose-git-service-creds, --expose-mailtrap-creds, --expose-dockerhub-creds, --expose-irc-creds, --expose-azurite, or --enable-external-access)" >&2
      exit 1
      ;;
  esac
done

if [ "$stream" = 1 ] && [ "$have_prompt" = 0 ]; then
  echo "claude.sh: --stream only applies to a non-interactive run, so it needs --prompt" >&2
  exit 1
fi

if [ "$resume" = 1 ] && [ -z "$resume_session" ] && [ "$have_prompt" = 1 ]; then
  echo "claude.sh: --resume without a session ID opens claude's session picker, which a --prompt run has no terminal for; pass the session ID" >&2
  exit 1
fi

if [ "$token_usage" = 1 ] && [ "$stream" = 0 ]; then
  echo "claude.sh: --token-usage reads the token counts from the event stream, so it needs --stream" >&2
  exit 1
fi

if [ "$capture_output" = 1 ] && [ "$have_prompt" = 0 ]; then
  echo "claude.sh: --capture-output saves the result of a non-interactive run, so it needs --prompt" >&2
  exit 1
fi

# The working directory is set to the project currently open in the IDE.
echo "Host project directory: $PWD"

# ── Where the agent starts ───────────────────────────────────────────────────
# Captured before the cd below, which is not optional: `vagrant ssh` only finds the
# box from the directory holding the Vagrantfile, so this script cannot stay where
# it was called from.
#
# Only one host directory is synced into the guest, and it lands at a different
# prefix (/home/claude/Code), so the one description of "here" that means the same
# thing on both sides is the path relative to that root. That is what gets sent;
# the guest resolves it against its own prefix.
#
# Anywhere on the host outside that directory has no guest equivalent at all. Rather
# than invent one, the agent starts at the root of the synced tree and the mismatch is
# reported instead of being silently absorbed — a session that quietly began
# somewhere other than where you were standing is the confusing outcome.
#
# Which directory that is has to be the same answer the Vagrantfile gave when the box
# came up, so the default and the AGENT_CODE_DIR override are spelled the same way in
# both places. The trailing slash goes because the tests below compare against
# "$code_root/", which a doubled slash would not match.
start_dir=$PWD
code_root=${AGENT_CODE_DIR:-$HOME/Code}
code_root=${code_root%/}

case $start_dir in
  "$code_root")
    start_rel=.
    ;;
  "$code_root"/*)
    start_rel=${start_dir#"$code_root"/}
    ;;
  *)
    echo "claude.sh: $start_dir is outside $code_root, which is the only directory" \
         "synced into the guest — starting the agent at the root of the synced tree" >&2
    start_rel=.
    ;;
esac

# The relative path is spliced into a command string that a shell in the guest
# re-parses, so it has to survive that second round of word splitting intact.
start_rel_q=$(printf '%q' "$start_rel")

# `vagrant ssh` only finds the box from the directory holding the Vagrantfile, which is
# the directory holding this script. Taken from $BASH_SOURCE rather than written out, so
# a clone anywhere on the host works, including one outside the synced tree.
cd -- "$(dirname -- "${BASH_SOURCE[0]}")" || exit 1

if [ ! -f Vagrantfile ]; then
  echo "claude.sh: no Vagrantfile in $PWD — this script has to stay beside it" >&2
  exit 1
fi

# Start the VM if it is not already running. vagrant's output goes to stderr so it
# cannot mix into output captured from a --prompt run.
if ! vagrant status --machine-readable 2>/dev/null | grep -q ',state,running'; then
  echo "claude.sh: the Vagrant VM is not running, running vagrant up" >&2
  vagrant up >&2 || exit 1
fi

echo "Project Directory: $start_rel_q"

session_args=
if [ "$enable_external_access" = 0 ]; then
  echo "External network access disabled for the agent (loopback, ssh and the domain proxy only)"
  session_args="$session_args --disable-external-access"
fi
if [ "$expose_dockerhub" = 1 ]; then
  if [ "$enable_external_access" = 1 ]; then
    echo "$(basename "$0"): --expose-dockerhub has no effect with --enable-external-access, which already lets Docker pull from anywhere" >&2
  else
    echo "Docker Hub reachable by the guest's dockerd, for image pulls only"
    session_args="$session_args --expose-dockerhub"
  fi
fi
if [ "$expose_mcr" = 1 ]; then
  if [ "$enable_external_access" = 1 ]; then
    echo "$(basename "$0"): --expose-mcr has no effect with --enable-external-access, which already lets Docker pull from anywhere" >&2
  else
    echo "Microsoft Container Registry reachable by the guest's dockerd, for image pulls only"
    session_args="$session_args --expose-mcr"
  fi
fi
if [ "$expose_ghcr" = 1 ]; then
  if [ "$enable_external_access" = 1 ]; then
    echo "$(basename "$0"): --expose-ghcr has no effect with --enable-external-access, which already lets Docker pull from anywhere" >&2
  else
    echo "GitHub Container Registry reachable by the guest's dockerd"
    echo "$(basename "$0"): WARNING: --expose-ghcr is not pull-only. GHCR accepts pushes, and the guest cannot tell them apart from pulls, so the agent can push packages (and with them, data) using any token with write:packages, including one supplied in a prompt. GH_TOKEN itself is checked to be read:packages only." >&2
    session_args="$session_args --expose-ghcr"
  fi
fi
if [ "${#allow_cidrs[@]}" -gt 0 ]; then
  if [ "$enable_external_access" = 1 ]; then
    echo "$(basename "$0"): --allow-cidr has no effect with --enable-external-access, which already leaves the network open" >&2
  else
    echo "Address ranges reachable directly, past the firewall: ${allow_cidrs[*]}"
    for cidr in "${allow_cidrs[@]}"; do
      session_args="$session_args --allow-cidr $(printf '%q' "$cidr")"
    done
  fi
fi
if [ "${#allow_domains[@]}" -gt 0 ]; then
  echo "Domains reachable through the proxy: ${allow_domains[*]}"
  for domain in "${allow_domains[@]}"; do
    session_args="$session_args --allow-domain $(printf '%q' "$domain")"
  done
fi
for registry in ${persist_docker[@]+"${persist_docker[@]}"}; do
  echo "Docker $registry kept reachable for later sessions too"
  session_args="$session_args --persist-docker $registry"
done
if [ "${#persist_domains[@]}" -gt 0 ]; then
  echo "Domains kept reachable for later sessions too: ${persist_domains[*]}"
  for domain in "${persist_domains[@]}"; do
    session_args="$session_args --persist-domain $(printf '%q' "$domain")"
  done
fi
if [ "$clear_persisted" = 1 ]; then
  echo "Domains kept from earlier sessions cleared"
  session_args="$session_args --clear-persisted-domains --clear-persisted-docker"
fi

# Expanded with ${...+...} so an empty list is safe under macOS's bash 3.2.
if [[ " ${expose_creds[*]-} " == *" github "* && " ${expose_creds[*]-} " == *" github-package "* ]]; then
  echo "$(basename "$0"): --expose-github-creds and --expose-github-package-creds are mutually exclusive" >&2
  exit 2
fi
if [ "${#expose_creds[@]}" -gt 0 ]; then
  echo "Credential groups forwarded to the agent: ${expose_creds[*]}"
  for group in ${expose_creds[@]+"${expose_creds[@]}"}; do
    session_args="$session_args --expose-creds $(printf '%q' "$group")"
  done
fi

# Ports forwarded on request: host ports (-R) from --expose-azurite (Azurite's) and
# --forward-port, guest ports (-L) from --forward-guest-port. A port that is already
# forwarded in the same direction is skipped, since ssh would only warn that the second
# forward failed. Expanded with ${...+...} so an empty list is safe under macOS's bash 3.2.
if [ "$expose_azurite" = 1 ]; then
  forward_ports+=(10000 10001 10002)
fi
extra_forwards=()
seen_ports="  "
shown_ports=
for port in ${forward_ports[@]+"${forward_ports[@]}"}; do
  case $seen_ports in *" $port "*) continue ;; esac
  seen_ports="$seen_ports$port "
  shown_ports="$shown_ports $port"
  extra_forwards+=(-R "$port:127.0.0.1:$port")
done
[ -z "$shown_ports" ] || echo "Host ports forwarded to the guest:$shown_ports"
# --forward-remote forwards share the guest's port space with the ones above, so a guest
# port already taken is skipped, with a warning since the two would reach different places.
for remote in ${forward_remotes[@]+"${forward_remotes[@]}"}; do
  port=${remote%%:*}
  case $seen_ports in
    *" $port "*)
      echo "claude.sh: guest port $port is already forwarded, skipping --forward-remote $remote" >&2
      continue
      ;;
  esac
  seen_ports="$seen_ports$port "
  echo "Guest port $port forwarded to ${remote#*:} (connected from the host)"
  extra_forwards+=(-R "$remote")
done
seen_ports="  "
shown_ports=
for port in ${forward_guest_ports[@]+"${forward_guest_ports[@]}"}; do
  case $seen_ports in *" $port "*) continue ;; esac
  seen_ports="$seen_ports$port "
  shown_ports="$shown_ports $port"
  extra_forwards+=(-L "127.0.0.1:$port:127.0.0.1:$port")
done
[ -z "$shown_ports" ] || echo "Guest ports forwarded to the host:$shown_ports"

# Everything after --dir is passed by the guest launcher straight through to claude, so a
# prompt becomes `claude -p PROMPT`, a model `claude --model NAME` and a resume
# `claude --resume [SESSION]`. Quoted for the same reason as the start directory:
# the guest shell re-parses the command string.
agent_args="--dir $start_rel_q"
if [ -n "$model" ]; then
  echo "Model: $model"
  agent_args="$agent_args --model $(printf '%q' "$model")"
fi
if [ "$resume" = 1 ]; then
  if [ -n "$resume_session" ]; then
    echo "Resuming session: $resume_session"
    agent_args="$agent_args --resume $(printf '%q' "$resume_session")"
  else
    agent_args="$agent_args --resume"
  fi
fi
# The prompt and the appended system prompt are free text, so they travel base64-encoded
# and are decoded by the guest shell. printf %q is not safe for them: bash 3.2 (macOS's
# /bin/bash) quotes a multibyte character by putting a backslash before each of its
# bytes, which leaves the command string invalid UTF-8 and makes vagrant's option parser
# fail with "invalid byte sequence in UTF-8" before the session even starts.
guest_text() {
  printf '"$(echo %s | base64 -d)"' "$(printf '%s' "$1" | base64 | tr -d '\n')"
}
if [ "$have_prompt" = 1 ]; then
  agent_args="$agent_args -p $(guest_text "$prompt")"
fi
if [ "$have_append_system_prompt" = 1 ]; then
  agent_args="$agent_args --append-system-prompt $(guest_text "$append_system_prompt")"
fi
# A new session is given its ID up front (`claude --session-id`), so it is known exactly.
# A resumed one keeps the ID it already had, which the host cannot know when --resume was
# given a session name or none at all, so that one is looked up when the run is over.
# Lowercased because macOS's uuidgen prints upper case.
session_id=
if [ "$capture_session" = 1 ] && [ "$resume" = 0 ]; then
  session_id=$( (uuidgen 2>/dev/null || cat /proc/sys/kernel/random/uuid) | tr '[:upper:]' '[:lower:]')
  agent_args="$agent_args --session-id $session_id"
fi
# claude only emits stream-json from a -p run with --verbose.
if [ "$stream" = 1 ]; then
  agent_args="$agent_args --output-format stream-json --verbose --include-partial-messages"
fi
launch_cmd="exec sudo /usr/local/sbin/agent-session$session_args -- claude-agent $agent_args"

# With --token-usage or --capture-output, tee keeps a copy of what claude prints in the
# guest as it passes, to be read back once the session is over (see the end of this
# script): the raw events of a --stream run, or the text of any other. /home/vagrant is
# mode 700, so the copy is out of the agent account's reach; the name is unique per run.
guest_copy=
if [ "$token_usage" = 1 ] || [ "$capture_output" = 1 ]; then
  guest_copy=/home/vagrant/claude-output-$$-$RANDOM
fi

# In text mode claude holds all of its output back until the run is over, so --stream has
# it emit stream-json instead (the same event format qwen uses) and turns that back into
# readable output with jq, which runs in the guest so that the host needs no jq of its own.
# The filter prints the main agent's text as it arrives, a line for each tool call, and the
# error a failed run ends with. -R plus fromjson? skips any line that is not JSON;
# --unbuffered flushes after every event; pipefail makes the exit status claude's rather
# than jq's. It is shipped base64-encoded so that neither shell has to re-parse it.
if [ "$stream" = 1 ]; then
  stream_filter='fromjson? |
if .type == "stream_event" and .parent_tool_use_id == null then
  if .event.type == "content_block_delta" and .event.delta.type == "text_delta" then .event.delta.text
  elif .event.type == "message_stop" then "\n"
  else empty end
elif .type == "assistant" and .parent_tool_use_id == null then
  .message.content[]? | select(.type == "tool_use") | "[tool] \(.name) \(.input | tostring | .[0:200])\n"
elif .type == "result" and .is_error then
  "[error] \(.result // .subtype)\n"
else empty end'
  stream_filter_b64=$(printf '%s' "$stream_filter" | base64 | tr -d '\n')
  tee_part=
  [ -z "$guest_copy" ] || tee_part=" | tee $guest_copy"
  launch_cmd="set -o pipefail; ${launch_cmd#exec }$tee_part | jq -Rrj --unbuffered \"\$(echo $stream_filter_b64 | base64 -d)\""
elif [ -n "$guest_copy" ]; then
  # In text mode claude prints nothing but the final result, so the copy is that result.
  launch_cmd="set -o pipefail; ${launch_cmd#exec } | tee $guest_copy"
fi

# The session's MCP policy, set before claude starts. Only allowedMcpServers is replaced;
# the rest of the managed settings is the provisioner's. The list travels base64-encoded
# and jq, installed in the guest by the provisioner, reads it from stdin. The result is
# written to a temporary name and moved into place, so claude never reads half a file.
# Sessions share the file: a session started while another is running changes the policy
# the first one sees if it reloads its settings.
mcp_allowed_json=
for s in ${allowed_mcp_servers[@]+"${allowed_mcp_servers[@]}"}; do
  mcp_allowed_json="$mcp_allowed_json${mcp_allowed_json:+, }{\"serverName\": \"$s\"}"
done
if [ "${#allowed_mcp_servers[@]}" -gt 0 ]; then
  echo "MCP servers allowed: ${allowed_mcp_servers[*]}"
else
  echo "MCP servers allowed: none (see --allow-mcp-server)"
fi
mcp_allowed_b64=$(printf '[%s]' "$mcp_allowed_json" | base64 | tr -d '\n')
claude_policy=/etc/claude-code/managed-settings.json
launch_cmd="echo $mcp_allowed_b64 | base64 -d | jq --slurpfile a /dev/stdin '.allowedMcpServers = \$a[0]' $claude_policy \
  | sudo tee $claude_policy.new >/dev/null \
  && sudo chmod 444 $claude_policy.new && sudo mv -f $claude_policy.new $claude_policy \
  || { echo 'claude.sh: could not update $claude_policy' >&2; exit 1; }; $launch_cmd"

# Transcripts the run writes are newer than this, give or take clock drift between the
# host and the guest, which the few seconds of slack cover.
session_since=$(( $(date +%s) - 5 ))

# An interactive session gets a terminal (-t). A --prompt run gets none (-T) and reads
# stdin from /dev/null: `claude -p` otherwise waits for piped input whenever stdin is not
# a terminal, as it is under a CI or deployment agent, and its output stays free of the
# \r\n line endings and merged stderr a terminal adds.
if [ "$have_prompt" = 1 ]; then
  vagrant ssh -c "$launch_cmd" -- -T \
    ${extra_forwards[@]+"${extra_forwards[@]}"} < /dev/null
else
  vagrant ssh -c "$launch_cmd" -- -t \
    ${extra_forwards[@]+"${extra_forwards[@]}"}
fi
status=$?

# The run ends with a "result" event, the only one with a top-level usage object. Claude
# reports fresh, cache-write and cache-read input separately and gives no total, so the
# counts are converted to qwen.sh's form: input_tokens covers all input, cached included,
# and total_tokens is input plus output. cache_creation_input_tokens is kept as well, and
# so is the event's total_cost_usd: claude's own estimate of the session's cost in US
# dollars at list price (not billing data, and not what a subscription pays), left out
# when the event has none. A second connection pulls the usage out of the copy tee kept
# and deletes the copy, unless --capture-output still needs it. The filter is shipped
# base64-encoded, like the stream filter.
if [ "$token_usage" = 1 ]; then
  usage_file=$start_dir/tokenusage.json
  usage_filter='[inputs | fromjson? | select(.usage? != null)] | last // empty
| .total_cost_usd as $cost | .usage
| ((.input_tokens // 0) + (.cache_creation_input_tokens // 0) + (.cache_read_input_tokens // 0)) as $in
| {input_tokens: $in, output_tokens: (.output_tokens // 0),
   cache_read_input_tokens: (.cache_read_input_tokens // 0),
   cache_creation_input_tokens: (.cache_creation_input_tokens // 0),
   total_tokens: ($in + (.output_tokens // 0))}
| if $cost != null then . + {total_cost_usd: $cost} else . end'
  usage_filter_b64=$(printf '%s' "$usage_filter" | base64 | tr -d '\n')
  usage_cleanup="; rm -f $guest_copy"
  [ "$capture_output" = 0 ] || usage_cleanup=
  usage=$(vagrant ssh --no-tty -c "jq -nR \"\$(echo $usage_filter_b64 | base64 -d)\" $guest_copy$usage_cleanup" < /dev/null)
  if [ -n "$usage" ]; then
    printf '%s\n' "$usage" > "$usage_file" && echo "Token usage saved to $usage_file" >&2
  else
    echo "claude.sh: the run reported no token usage, so $usage_file was not written" >&2
  fi
fi

# Claude keeps each session's transcript in ~/.claude/projects/<dir>/<session ID>.jsonl in
# the guest, where <dir> is the session's working directory with every character other
# than a letter or digit replaced by "-". A new session's ID is reported only once its
# transcript exists, since claude does not save a session that was left without a single
# message; for a resumed one, the ID is that of the newest transcript the run wrote to. The
# agent account's home is not readable by vagrant, hence the sudo. The lookup is shipped
# base64-encoded, like the jq filters, and its arguments are quoted for the guest shell.
if [ "$capture_session" = 1 ]; then
  session_file=$start_dir/session.json
  if [ "$start_rel" = . ]; then guest_dir=/home/claude/Code; else guest_dir=/home/claude/Code/$start_rel; fi
  read -r -d '' session_lookup <<'LOOKUP' || true
enc=$(printf '%s' "$1" | sed 's/[^a-zA-Z0-9]/-/g')
dir=/home/claude/.claude/projects/$enc
if [ -n "$2" ]; then
  sudo -u claude test -f "$dir/$2.jsonl" && printf '%s\n' "$2"
else
  sudo -u claude find "$dir" -maxdepth 1 -name '*.jsonl' -newermt "@$3" -printf '%T@ %f\n' 2>/dev/null \
    | sort -n | tail -n 1 | sed 's/^[^ ]* //; s/[.]jsonl$//'
fi
LOOKUP
  session_lookup_b64=$(printf '%s' "$session_lookup" | base64 | tr -d '\n')
  captured=$(vagrant ssh --no-tty -c "bash -c \"\$(echo $session_lookup_b64 | base64 -d)\" session-lookup $(printf '%q' "$guest_dir") $(printf '%q' "$session_id") $session_since" < /dev/null | tr -d '\r')
  if [[ $captured =~ ^[0-9a-fA-F-]{36}$ ]]; then
    printf '{"session": {"id": "%s"}}\n' "$captured" > "$session_file" && echo "Session ID $captured saved to $session_file" >&2
  else
    echo "claude.sh: no session was saved by this run, so $session_file was not written" >&2
  fi
fi

# The final output is the result claude ends the run with: the text of its last reply,
# without the thinking or the tool calls that led up to it. In text mode that is all claude
# prints, so the copy is used as it is; from a --stream run it is the "result" field of the
# closing "result" event, which is left out when the run failed. Nothing is saved from a run
# that exited with an error. The output comes back base64-encoded, so that it reaches the
# file byte for byte, and the copy is deleted.
if [ "$capture_output" = 1 ]; then
  output_file=$start_dir/output.txt
  if [ "$stream" = 1 ]; then
    output_filter='[inputs | fromjson? | select(.type == "result")] | last // empty
| select(.is_error | not) | .result // empty | select(. != "") | . + "\n"'
    output_filter_b64=$(printf '%s' "$output_filter" | base64 | tr -d '\n')
    read_output="jq -njR \"\$(echo $output_filter_b64 | base64 -d)\" $guest_copy | base64 -w0"
  else
    read_output="base64 -w0 $guest_copy"
  fi
  output_b64=$(vagrant ssh --no-tty -c "$read_output; rm -f $guest_copy" < /dev/null | tr -d '\r\n')
  if [ "$status" = 0 ] && [ -n "$output_b64" ]; then
    printf '%s' "$output_b64" | base64 --decode > "$output_file" && echo "Final output saved to $output_file" >&2
  else
    echo "claude.sh: the run produced no final output, so $output_file was not written" >&2
  fi
fi

exit $status
