#!/bin/bash

export VAGRANT_DOTFILE_PATH="${VAGRANT_DOTFILE_PATH:-$HOME/.vagrant-dots/aivagrantsandbox}"

# --allow-domain DOMAIN (repeatable; a value may also be a comma-separated list) lets the
# agent reach that domain and its subdomains through the guest's allowlisting proxy.
# --disable-external-access refuses every other outbound connection for the session; the
# agent then needs the Anthropic API among the allowed domains to work at all. Both are
# handled in the guest by agent-session; see the Vagrantfile. The allowlist starts out as
# the domains Claude Code itself needs; --allow-domain adds to it.
# --expose-azurite forwards the Azurite emulator's ports on the host (10000-10002: blob,
# queue and table storage) into the guest; they are not forwarded otherwise.
disable_external_access=0
expose_azurite=0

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
# anthropic.com and its subdomains cover the API (api.), login (console.), telemetry
# (statsig.) and MCP connectors configured on claude.ai (mcp-proxy.); platform.claude.com
# and claude.ai cover login too; octopus.com and octopus.app (Octopus Cloud instances)
# are for Octopus Deploy.
allow_domains=(anthropic.com platform.claude.com claude.ai octopus.com octopus.app)

while [ $# -gt 0 ]; do
  case $1 in
    --disable-external-access)
      disable_external_access=1
      shift
      ;;
    --expose-azurite)
      expose_azurite=1
      shift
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
    *)
      echo "claude.sh: unknown argument: $1 (expected --allow-domain DOMAIN, --forward-port PORT, --forward-guest-port PORT, --expose-azurite, or --disable-external-access)" >&2
      exit 1
      ;;
  esac
done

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

echo "Project Directory: $start_rel_q"

session_args=
if [ "$disable_external_access" = 1 ]; then
  echo "External network access disabled for the agent (loopback, ssh and the domain proxy only)"
  session_args="$session_args --disable-external-access"
fi
if [ "${#allow_domains[@]}" -gt 0 ]; then
  echo "Domains reachable through the proxy: ${allow_domains[*]}"
  for domain in "${allow_domains[@]}"; do
    session_args="$session_args --allow-domain $(printf '%q' "$domain")"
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
seen_ports="  "
shown_ports=
for port in ${forward_guest_ports[@]+"${forward_guest_ports[@]}"}; do
  case $seen_ports in *" $port "*) continue ;; esac
  seen_ports="$seen_ports$port "
  shown_ports="$shown_ports $port"
  extra_forwards+=(-L "127.0.0.1:$port:127.0.0.1:$port")
done
[ -z "$shown_ports" ] || echo "Guest ports forwarded to the host:$shown_ports"

vagrant ssh -c "exec sudo /usr/local/sbin/agent-session$session_args -- claude-agent --dir $start_rel_q" -- -t \
  ${extra_forwards[@]+"${extra_forwards[@]}"}
