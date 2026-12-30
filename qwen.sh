#!/bin/bash

export VAGRANT_DOTFILE_PATH="${VAGRANT_DOTFILE_PATH:-$HOME/.vagrant-dots/aivagrantsandbox}"

# Optional overrides for the model, the reasoning effort, the context window size,
# and the Ollama server, applied to the settings file in the guest below.
# All are left alone when not passed, which is how the IDE calls this.
model=
context_window_size=
reasoning_effort=
thinking=
parallel_tool_calls=
ollama_host=
enable_external_access=0

# Domains the agent may reach through the guest's allowlisting proxy, from each
# --allow-domain (repeatable; a value may also be a comma-separated list). A domain also
# allows its subdomains. See agent-session in the Vagrantfile. --expose-octopus adds
# octopus.com and octopus.app (Octopus Cloud instances), for Octopus Deploy; nothing is
# allowed otherwise.
allow_domains=()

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

# With --prompt (or -p), qwen runs the prompt non-interactively and exits instead of
# opening an interactive session. Tracked separately from the text so that an empty
# prompt still counts as having been given.
prompt=
have_prompt=0

# --append-system-prompt TEXT adds instructions to the end of qwen's system prompt for this
# run (`qwen --append-system-prompt`), in an interactive session or a --prompt run alike.
# Tracked separately from the text, like the prompt, so that an empty one is still passed.
append_system_prompt=
have_append_system_prompt=0

# --resume [SESSION] resumes an earlier conversation (`qwen --resume`). With a session ID
# it goes straight to that one; without, qwen shows its picker of the project's past
# sessions, which needs an interactive session. The value is optional, so the next
# argument is only taken as one when it does not start with "-".
resume=0
resume_session=

# With --stream as well, the output of a --prompt run is shown as it is generated rather
# than all at once when qwen finishes. See where launch_cmd is built below.
stream=0

# With --token-usage as well, the token counts of a --stream run are saved to
# tokenusage.json in the directory this script was called from.
token_usage=0

# With --capture-output, the final result of a --prompt run (the text of qwen's last reply,
# without its thinking or tool calls) is saved to output.txt in the directory this script
# was called from. See the end of this script.
capture_output=0

# With --capture-session, the ID of the session is saved to session.json in the directory
# this script was called from when qwen exits, as {"session": {"id": "<id>"}}, so that a
# later run can pick it up again with --resume. See the end of this script.
capture_session=0

# With --expose-azurite, the Azurite emulator's ports on the host (10000-10002: blob, queue
# and table storage) are forwarded into the guest. Off by default, so the agent can only
# reach the host services it is given.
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

# With --expose-strata [PORT], the host's Strata port (8080, or PORT) is forwarded into the
# guest. Off by default, like Azurite's.
expose_strata=0
strata_port=8080

# With --expose-ollama, the host's Ollama port (11434) is forwarded into the guest. Off by
# default, like Azurite's and Strata's.
expose_ollama=0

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
      echo "qwen.sh: $flag: '$p' is not a port number (1-65535)" >&2
      exit 1
    fi
    if [ "$flag" = --forward-port ]; then
      forward_ports+=($((10#$p)))
    else
      forward_guest_ports+=($((10#$p)))
    fi
  done
}
# Services on other machines to reach from the guest, from each --forward-remote
# (repeatable; a value may also be a comma-separated list), as [GUEST_PORT:]HOST:PORT.
# Each becomes -R GUEST_PORT:HOST:PORT, so GUEST_PORT (PORT when left out) on the guest's
# loopback reaches PORT on HOST, e.g. --forward-remote 192.168.1.147:11434 for an Ollama
# elsewhere on the LAN. The connection to HOST is made by ssh on the host, not from the
# guest, so it works with external access disabled, and HOST is resolved by the host.
# MCP servers qwen may start, from each --allow-mcp-server (repeatable; a value may also be
# a comma-separated list). They become mcp.allowed in the guest's root-owned
# /etc/qwen-code/settings.json, which is rewritten for every session, so with none given
# no MCP server starts. A name may be a glob such as "*puppeteer*", as qwen allows.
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
    if ! [[ $s =~ ^[A-Za-z0-9_.*-]+$ ]]; then
      echo "qwen.sh: --allow-mcp-server: '$s' is not an MCP server name (letters, digits, '_', '.', '-' and '*')" >&2
      exit 1
    fi
    allowed_mcp_servers+=("$s")
  done
}

forward_remotes=()
add_forward_remotes() {
  local parts r gport host port p
  local re='^(([0-9]{1,5}):)?([A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?):([0-9]{1,5})$'
  IFS=, read -r -a parts <<< "$1"
  for r in ${parts[@]+"${parts[@]}"}; do
    r=$(printf '%s' "$r" | tr -d '[:space:]')
    [ -n "$r" ] || continue
    if ! [[ $r =~ $re ]]; then
      echo "qwen.sh: --forward-remote: '$r' is not [GUEST_PORT:]HOST:PORT" >&2
      exit 1
    fi
    gport=${BASH_REMATCH[2]:-${BASH_REMATCH[5]}}
    host=${BASH_REMATCH[3]}
    port=${BASH_REMATCH[5]}
    for p in "$gport" "$port"; do
      if [ $((10#$p)) -lt 1 ] || [ $((10#$p)) -gt 65535 ]; then
        echo "qwen.sh: --forward-remote: '$p' in '$r' is not a port number (1-65535)" >&2
        exit 1
      fi
    done
    forward_remotes+=("$((10#$gport)):$host:$((10#$port))")
  done
}

while [ $# -gt 0 ]; do
  case $1 in
      --enable-external-access)
         enable_external_access=1
         shift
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
      --expose-strata)
         expose_strata=1
         if [ $# -ge 2 ] && [ -n "$2" ] && [ "${2#-}" = "$2" ]; then
           if ! [[ $2 =~ ^[0-9]{1,5}$ ]] || [ $((10#$2)) -lt 1 ] || [ $((10#$2)) -gt 65535 ]; then
             echo "qwen.sh: --expose-strata: '$2' is not a port number (1-65535)" >&2
             exit 1
           fi
           strata_port=$((10#$2))
           shift 2
         else
           shift
         fi
          ;;
      --disable-parallel-tool-calls | --enable-parallel-tool-calls)
         case $1 in
              --enable-*) value=true ;;
              *)          value=false ;;
         esac
         if [ -n "$parallel_tool_calls" ] && [ "$parallel_tool_calls" != "$value" ]; then
           echo "qwen.sh: --disable-parallel-tool-calls and --enable-parallel-tool-calls are mutually exclusive" >&2
           exit 1
         fi
         parallel_tool_calls=$value
         shift
          ;;
      --expose-ollama)
         expose_ollama=1
         shift
          ;;
      --resume | -r)
         resume=1
         if [ $# -ge 2 ] && [ -n "$2" ] && [ "${2#-}" = "$2" ]; then
           resume_session=$2
           shift 2
         else
           shift
         fi
          ;;
      --allow-mcp-server)
         [ $# -ge 2 ] || { echo "qwen.sh: $1 needs a value" >&2; exit 1; }
         add_allowed_mcp_servers "$2"
         shift 2
          ;;
      --forward-remote)
         [ $# -ge 2 ] || { echo "qwen.sh: $1 needs a value" >&2; exit 1; }
         add_forward_remotes "$2"
         shift 2
          ;;
      --forward-port | --forward-guest-port)
         [ $# -ge 2 ] || { echo "qwen.sh: $1 needs a value" >&2; exit 1; }
         add_forward_ports "$1" "$2"
         shift 2
          ;;
      --context-window-size | --model | --ollama-host | --reasoning-effort | --thinking | --prompt | -p | --append-system-prompt | --allow-domain | --allow-cidr)
         [ $# -ge 2 ] || { echo "qwen.sh: $1 needs a value" >&2; exit 1; }
        case $1 in
             --model)                 model=$2 ;;
             --context-window-size)         context_window_size=$2 ;;
             --reasoning-effort)      reasoning_effort=$2 ;;
             --thinking)              thinking=$2 ;;
             --ollama-host)           ollama_host=$2 ;;
             --prompt | -p)           prompt=$2; have_prompt=1 ;;
             --append-system-prompt)  append_system_prompt=$2; have_append_system_prompt=1 ;;
             --allow-domain)          allow_domains+=("$2") ;;
             --allow-cidr)            allow_cidrs+=("$2") ;;
        esac
         shift 2
          ;;
          *)
         echo "qwen.sh: unknown argument: $1 (expected --context-window-size INTEGER, --model NAME, --reasoning-effort VALUE, --thinking VALUE, --disable-parallel-tool-calls, --enable-parallel-tool-calls, --ollama-host HOST, --prompt TEXT, --append-system-prompt TEXT, --resume [SESSION], --allow-domain DOMAIN, --allow-cidr CIDR, --allow-mcp-server NAME, --forward-port PORT, --forward-guest-port PORT, --forward-remote [GUEST_PORT:]HOST:PORT, --stream, --token-usage, --capture-session, --capture-output, --expose-dockerhub, --expose-mcr, --expose-ghcr, --expose-octopus, --expose-github, --expose-go, --expose-nuget, --expose-npm, --expose-maven, --expose-feedz, --expose-terraform, --expose-pypi, --persist-expose-octopus, --persist-expose-github, --persist-expose-go, --persist-expose-nuget, --persist-expose-npm, --persist-expose-maven, --persist-expose-feedz, --persist-expose-terraform, --persist-expose-pypi, --persist-expose-dockerhub, --persist-expose-mcr, --persist-claude, --clear-persisted-exposures, --expose-octopus-creds, --expose-octopus-license, --expose-azure-creds, --expose-github-creds, --expose-github-package-creds, --expose-git-service-creds, --expose-mailtrap-creds, --expose-dockerhub-creds, --expose-irc-creds, --expose-azurite, --expose-strata [PORT], --expose-ollama, or --enable-external-access)" >&2
        exit 1
          ;;
  esac
done

if [ "$stream" = 1 ] && [ "$have_prompt" = 0 ]; then
  echo "qwen.sh: --stream only applies to a non-interactive run, so it needs --prompt" >&2
  exit 1
fi

if [ "$resume" = 1 ] && [ -z "$resume_session" ] && [ "$have_prompt" = 1 ]; then
  echo "qwen.sh: --resume without a session ID opens qwen's session picker, which a --prompt run has no terminal for; pass the session ID" >&2
  exit 1
fi

if [ "$token_usage" = 1 ] && [ "$stream" = 0 ]; then
  echo "qwen.sh: --token-usage reads the token counts from the event stream, so it needs --stream" >&2
  exit 1
fi

if [ "$capture_output" = 1 ] && [ "$have_prompt" = 0 ]; then
  echo "qwen.sh: --capture-output saves the result of a non-interactive run, so it needs --prompt" >&2
  exit 1
fi

# Validate reasoning effort against the allowed values.
if [ -n "$reasoning_effort" ]; then
  case "$reasoning_effort" in
       none | low | medium | high | max) ;;
          *) echo "qwen.sh: --reasoning-effort must be one of: none, low, medium, high, max"; exit 1 ;;
  esac
fi

# Validate thinking (the default reasoning effort written to capabilities.reasoning).
if [ -n "$thinking" ]; then
  case "$thinking" in
       low | medium | high | xhigh) ;;
          *) echo "qwen.sh: --thinking must be one of: low, medium, high, xhigh"; exit 1 ;;
  esac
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
    echo "qwen.sh: $start_dir is outside $code_root, which is the only directory" \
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
  echo "qwen.sh: no Vagrantfile in $PWD — this script has to stay beside it" >&2
  exit 1
fi

# Start the VM if it is not already running. vagrant's output goes to stderr so it
# cannot mix into output captured from a --prompt run.
if ! vagrant status --machine-readable 2>/dev/null | grep -q ',state,running'; then
  echo "qwen.sh: the Vagrant VM is not running, running vagrant up" >&2
  vagrant up >&2 || exit 1
fi

echo "Project Directory: $start_rel_q"

# Everything after --dir is passed by the guest launcher straight through to qwen, so a
# prompt becomes `qwen -p PROMPT`, its non-interactive mode, and a resume
# `qwen --resume [SESSION]`. Quoted for the same reason as
# the start directory: the guest shell re-parses the command string.
agent_args="--dir $start_rel_q"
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
# A new session is given its ID up front (`qwen --session-id`), so it is known exactly.
# A resumed one keeps the ID it already had, which the host cannot know when --resume was
# given no ID, so that one is looked up when the run is over. Lowercased because macOS's
# uuidgen prints upper case.
session_id=
if [ "$capture_session" = 1 ] && [ "$resume" = 0 ]; then
  session_id=$( (uuidgen 2>/dev/null || cat /proc/sys/kernel/random/uuid) | tr '[:upper:]' '[:lower:]')
  agent_args="$agent_args --session-id $session_id"
fi
# --capture-output without --stream still needs the event stream, since the final result is
# only marked out in its closing "result" event, so qwen emits it without the partial
# messages; see where launch_cmd is built below for how it is shown.
if [ "$stream" = 1 ]; then
  agent_args="$agent_args --output-format stream-json --include-partial-messages"
elif [ "$capture_output" = 1 ]; then
  agent_args="$agent_args --output-format stream-json"
fi

# Edited in place in the guest, where jq is installed by the provisioner. The settings
# file is the agent's, though root-owned and read-only to it (see qwen-settings-paths in
# the Vagrantfile), so the edit persists for later runs; modelProviders.openai[0]
# is the single local-Ollama entry the example settings.json in the Vagrantfile defines.
#
# Four accounts are involved and none of them can do the whole job: jq reads a file only
# the claude account can open, the redirect writes as the vagrant account that ssh landed
# on, and only root can then carry the result across, because /home/vagrant is mode 700
# and claude cannot read back what was staged there. The install flags match the ones the
# Vagrantfile uses for the same file, so the result is owned the same either way.
#
# The harden-agent-settings provisioner marks the file immutable, which stops even root's
# install from replacing it. When the flag is set it is cleared just for the install and
# put back whether or not the install worked; failing to put it back is an error, since
# the agent could then replace the file. When it is not set, nothing changes.
if [ -n "$model" ] || [ -n "$context_window_size" ] || [ -n "$reasoning_effort" ] || [ -n "$thinking" ] || [ -n "$parallel_tool_calls" ] || [ -n "$ollama_host" ]; then
  case $ollama_host in
     ''|*://*) base_url=$ollama_host ;;
     *)        base_url="http://$ollama_host:11434/v1" ;;
  esac

  settings=/home/claude/.qwen/settings.json
  # jq's --argjson needs valid JSON; null is what the filter treats as "not given".
  context_window_json=${context_window_size:-null}
  parallel_json=${parallel_tool_calls:-null}
  filter='(if $c == null then . else .modelProviders.openai[0].generationConfig.contextWindowSize = $c end) | (if $p == null then . else .modelProviders.openai[0].generationConfig.extra_body.parallel_tool_calls = $p end) | (if $m == "" then . else .model.name = $m | .modelProviders.openai[0].id = $m end) | (if $r == "" then . else .modelProviders.openai[0].options.reasoning_effort = $r end) | (if $u == "" then . else .security.auth.baseUrl = $u | .modelProviders.openai[0].baseUrl = $u end) | (if $t == "" then . else .modelProviders.openai[0].capabilities.reasoning |= ((. // {}) | .profile //= "openai-effort" | .efforts //= ["low", "medium", "high", "xhigh"] | .defaultEffort = $t) end)'

  echo "Updating $settings in the guest ..."
  vagrant ssh -c "sudo -u claude jq --argjson c '$context_window_json' --argjson p '$parallel_json' --arg m '$model' --arg r '$reasoning_effort' --arg t '$thinking' --arg u '$base_url' '$filter' $settings > /home/vagrant/qwen-settings.json \
     && if sudo lsattr $settings 2>/dev/null | grep -q '^[^ ]*i'; then \
          sudo chattr -i $settings && { sudo install -o root -g root -m 444 /home/vagrant/qwen-settings.json $settings; s=\$?; \
            sudo chattr +i $settings || { echo 'could not make $settings immutable again' >&2; s=1; }; [ \$s = 0 ]; }; \
        else sudo install -o root -g root -m 444 /home/vagrant/qwen-settings.json $settings; fi \
     && rm -f /home/vagrant/qwen-settings.json" || exit 1
fi

# Handed to a root-owned launcher rather than to qwen directly, because the host
# credentials the agent may need live in root-owned files that the claude account cannot
# read: the launcher is what reads them, forwards them, and then drops to that account.
#
# Ollama listens on the host, not in the guest, so with --expose-ollama it is reached
# through a reverse forward rather than a route to the host's LAN address: -R makes
# 127.0.0.1:11434 *inside* the guest come out of the host's own loopback. It is not
# forwarded by default. A host Ollama left bound to localhost needs
# no rebinding to 0.0.0.0 and no firewall hole, and the guest-side address stays the same
# whatever the provider hands out for the host. Point the agent's baseUrl at
# http://127.0.0.1:11434/v1.
#
# Everything goes through agent-session, a root-owned wrapper the Vagrantfile installs in
# the guest, which sets up the session's network restrictions before handing over to the
# launcher, and takes them down again afterwards:
#   --allow-domain              starts the proxy with those domains allowed, and points
#                               the agent at it
#   --allow-cidr                lets those address ranges through the firewall below
#   --disable-external-access   refuses every new outbound connection except over
#                               loopback, for the length of the session; only root,
#                               vagrant and the proxy's own account are exempt, and DNS is
#                               answered by the proxy for the allowed domains alone;
#                               containers the agent starts (kind included) can reach
#                               each other and the guest's published ports but nothing
#                               off the guest, so images cannot be pulled meanwhile
# The launcher passes --disable-external-access unless it was given
# --enable-external-access, so external access is off by default.
# SSH and the -R/-L forwards keep working either way (established traffic, sshd as root,
# loopback). If either cannot be set up, the agent is not started. See the Vagrantfile for
# the details.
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
launch_cmd="exec sudo /usr/local/sbin/agent-session$session_args -- qwen-agent $agent_args"

# In text mode qwen holds all of its output back until the run is over, so --stream has it
# emit stream-json instead — one JSON event per line, with the text in small pieces as the
# model produces it — and turns that back into readable output with jq. jq runs in the guest
# (the provisioner installs it there) rather than on the host, which means one fewer host
# dependency, and there it reads qwen's stdout from a plain pipe, before ssh's -t has merged
# stderr into the same stream and turned the line endings into \r\n.
#
# The filter prints the main agent's text as it arrives, a line for each tool call, and the
# error a failed run ends with. -R plus fromjson? skips any line that is not JSON rather
# than stopping at it; --unbuffered flushes after every event; pipefail makes the exit
# status qwen's rather than jq's. It is shipped base64-encoded so that neither shell has to re-parse it.
if [ "$stream" = 1 ]; then
  stream_filter='fromjson? |
if .type == "stream_event" and .parent_tool_use_id == null then
  if .event.type == "content_block_delta" and .event.delta.type == "text_delta" then .event.delta.text
  elif .event.type == "message_stop" then "\n"
  else empty end
elif .type == "assistant" then
  .message.content[]? | select(.type == "tool_use") | "[tool] \(.name) \(.input | tostring | .[0:200])\n"
elif .type == "result" and .is_error then
  "[error] \(.error.message)\n"
else empty end'
  stream_filter_b64=$(printf '%s' "$stream_filter" | base64 | tr -d '\n')
fi
# --capture-output without --stream shows what text mode would: the main agent's text,
# here a whole message at a time, and the error a failed run ends with, but no tool calls.
if [ "$stream" = 0 ] && [ "$capture_output" = 1 ]; then
  stream_filter='fromjson? |
if .type == "assistant" and .parent_tool_use_id == null then
  [.message.content[]? | select(.type == "text") | .text] | join("") | select(. != "") | . + "\n"
elif .type == "result" and .is_error then
  "[error] \(.error.message)\n"
else empty end'
  stream_filter_b64=$(printf '%s' "$stream_filter" | base64 | tr -d '\n')
fi
if [ "$stream" = 1 ] || [ "$capture_output" = 1 ]; then
  # With --token-usage or --capture-output, tee keeps a copy of the raw events in the guest
  # as they pass, to be read back once the session is over (see the end of this script).
  # tee writes each line on as soon as it reads it, so the display streams just the same.
  # /home/vagrant is mode 700, so the copy is out of the agent account's reach; the name is
  # unique per run so that two sessions at once do not share a file.
  tee_part=
  if [ "$token_usage" = 1 ] || [ "$capture_output" = 1 ]; then
    raw_events=/home/vagrant/qwen-events-$$-$RANDOM.jsonl
    tee_part=" | tee $raw_events"
  fi
  launch_cmd="set -o pipefail; ${launch_cmd#exec }$tee_part | jq -Rrj --unbuffered \"\$(echo $stream_filter_b64 | base64 -d)\""
fi

# Port forwards for the session. -R makes a service on the host reachable from the guest's
# loopback; -L does the reverse. The ports are:
#   10000-10002  Azurite (blob, queue and table storage), only with --expose-azurite
#   8080         Strata (or the PORT given), only with --expose-strata
#   11434        Ollama, only with --expose-ollama
#   --forward-port ports, forwarded -R to the same port (e.g. 64342 for the IDE's MCP server)
#   --forward-guest-port ports, forwarded -L to the same port on the host's 127.0.0.1
#   (e.g. 8081 to reach Octopus running in the guest)
#   --forward-remote services, forwarded -R from a guest port to HOST:PORT, which ssh on
#   the host connects to (e.g. 192.168.1.147:11434 for an Ollama elsewhere on the LAN)
# Ports forwarded on request: host ports (-R) from --expose-azurite (Azurite's),
# --expose-strata (Strata's), --expose-ollama (Ollama's) and --forward-port, guest ports (-L) from --forward-guest-port. A port that is already
# forwarded in the same direction is skipped, since ssh would only warn that the second
# forward failed. Expanded with ${...+...} so an empty list is safe under macOS's bash 3.2.
if [ "$expose_azurite" = 1 ]; then
  forward_ports+=(10000 10001 10002)
fi
if [ "$expose_strata" = 1 ]; then
  forward_ports+=("$strata_port")
fi
if [ "$expose_ollama" = 1 ]; then
  forward_ports+=(11434)
fi
extra_forwards=()
seen_ports=" "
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
      echo "qwen.sh: guest port $port is already forwarded, skipping --forward-remote $remote" >&2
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

# The session's MCP policy, written before qwen starts. Names were limited to a safe set
# of characters above, so they go into the JSON as they are; the whole file travels
# base64-encoded all the same, so that the glob's "*" never meets the guest shell. It is
# written to a temporary name and moved into place, so qwen never reads half a file.
# Sessions share the file: a session started while another is running changes the policy
# the first one sees if it reloads its MCP servers.
mcp_allowed_json=
for s in ${allowed_mcp_servers[@]+"${allowed_mcp_servers[@]}"}; do
  mcp_allowed_json="$mcp_allowed_json${mcp_allowed_json:+, }\"$s\""
done
if [ "${#allowed_mcp_servers[@]}" -gt 0 ]; then
  echo "MCP servers allowed: ${allowed_mcp_servers[*]}"
else
  echo "MCP servers allowed: none (see --allow-mcp-server)"
fi
# With no server allowed, mcp.excluded ["*"] also denies them all, so that names added to
# mcp.allowed by the user's or the workspace's settings (qwen concatenates the lists)
# cannot let one through. It would deny the allowed servers too, so it is left out then.
mcp_deny_all=
[ "${#allowed_mcp_servers[@]}" -gt 0 ] || mcp_deny_all=$',\n    "excluded": ["*"]'
# permissions.deny must match the Vagrantfile's, which is empty: the agent may run git.
qwen_policy_b64=$(printf '{\n  "permissions": {\n    "deny": []\n  },\n  "mcp": {\n    "allowed": [%s]%s\n  }\n}\n' "$mcp_allowed_json" "$mcp_deny_all" | base64 | tr -d '\n')
qwen_policy=/etc/qwen-code/settings.json
launch_cmd="sudo install -d -o root -g root -m 755 /etc/qwen-code \
  && echo $qwen_policy_b64 | base64 -d | sudo tee $qwen_policy.new >/dev/null \
  && sudo chmod 444 $qwen_policy.new && sudo mv -f $qwen_policy.new $qwen_policy \
  || { echo 'qwen.sh: could not write $qwen_policy' >&2; exit 1; }; $launch_cmd"

# Transcripts the run writes are newer than this, give or take clock drift between the
# host and the guest, which the few seconds of slack cover.
session_since=$(( $(date +%s) - 5 ))

vagrant ssh -c "$launch_cmd" -- -t \
  ${extra_forwards[@]+"${extra_forwards[@]}"}
status=$?

# The run ends with a "result" event, the only one with a top-level usage object: the
# session's input, output, cached and total token counts. A second connection pulls it out
# of the copy tee kept and deletes the copy, unless --capture-output still needs it. --no-tty keeps the output free of the \r\n
# line endings and merged stderr a terminal would add, since it is going into a file.
# The filter uses no double quotes, so that neither shell has to escape any.
if [ "$token_usage" = 1 ]; then
  usage_file=$start_dir/tokenusage.json
  usage_cleanup="; rm -f $raw_events"
  [ "$capture_output" = 0 ] || usage_cleanup=
  usage=$(vagrant ssh --no-tty -c "jq -nR '[inputs | fromjson? | .usage? // empty] | last // empty' $raw_events$usage_cleanup")
  if [ -n "$usage" ]; then
    printf '%s\n' "$usage" > "$usage_file" && echo "Token usage saved to $usage_file" >&2
  else
    echo "qwen.sh: the run reported no token usage, so $usage_file was not written" >&2
  fi
fi

# The final output is the "result" field of the closing "result" event: the text of qwen's
# last reply, without the thinking or the tool calls that led up to it. A failed run's
# result event has none, and nothing is saved from a run that exited with an error. The
# output comes back base64-encoded, so that it reaches the file byte for byte, and the copy
# is deleted. The filter is shipped base64-encoded, like the stream filter.
if [ "$capture_output" = 1 ]; then
  output_file=$start_dir/output.txt
  output_filter='[inputs | fromjson? | select(.type == "result")] | last // empty
| select(.is_error | not) | .result // empty | select(. != "") | . + "\n"'
  output_filter_b64=$(printf '%s' "$output_filter" | base64 | tr -d '\n')
  output_b64=$(vagrant ssh --no-tty -c "jq -njR \"\$(echo $output_filter_b64 | base64 -d)\" $raw_events | base64 -w0; rm -f $raw_events" < /dev/null | tr -d '\r\n')
  if [ "$status" = 0 ] && [ -n "$output_b64" ]; then
    printf '%s' "$output_b64" | base64 --decode > "$output_file" && echo "Final output saved to $output_file" >&2
  else
    echo "qwen.sh: the run produced no final output, so $output_file was not written" >&2
  fi
fi

# Qwen keeps each session's transcript in ~/.qwen/projects/<dir>/chats/<session ID>.jsonl
# in the guest, where <dir> is the session's project root with every character other than
# a letter or digit replaced by "-". Every project's chats are searched rather than working
# out <dir>, since the project root qwen picks need not be the directory it started in. A
# new session's ID is reported only once its transcript exists, so a session closed before
# its first message is not; for a resumed one, the ID is that of the newest transcript the
# run wrote to. The agent account's home is not readable by vagrant, hence the sudo. The
# lookup is shipped base64-encoded, like the jq filters, and its arguments are quoted for
# the guest shell.
if [ "$capture_session" = 1 ]; then
  session_file=$start_dir/session.json
  read -r -d '' session_lookup <<'LOOKUP' || true
base=/home/claude/.qwen/projects
id_re='.*/chats/[0-9a-fA-F-]{36}[.]jsonl'
if [ -n "$1" ]; then
  sudo -u claude find "$base" -mindepth 3 -maxdepth 3 -regextype posix-extended -regex "$id_re" \
    -name "$1.jsonl" -print 2>/dev/null | grep -q . && printf '%s\n' "$1"
else
  sudo -u claude find "$base" -mindepth 3 -maxdepth 3 -regextype posix-extended -regex "$id_re" \
    -newermt "@$2" -printf '%T@ %f\n' 2>/dev/null | sort -n | tail -n 1 | sed 's/^[^ ]* //; s/[.]jsonl$//'
fi
LOOKUP
  session_lookup_b64=$(printf '%s' "$session_lookup" | base64 | tr -d '\n')
  captured=$(vagrant ssh --no-tty -c "bash -c \"\$(echo $session_lookup_b64 | base64 -d)\" session-lookup $(printf '%q' "$session_id") $session_since" < /dev/null | tr -d '\r')
  if [[ $captured =~ ^[0-9a-fA-F-]{36}$ ]]; then
    printf '{"session": {"id": "%s"}}\n' "$captured" > "$session_file" && echo "Session ID $captured saved to $session_file" >&2
  else
    echo "qwen.sh: no session was saved by this run, so $session_file was not written" >&2
  fi
fi

exit $status
