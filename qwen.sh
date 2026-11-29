#!/bin/bash

export VAGRANT_DOTFILE_PATH="${VAGRANT_DOTFILE_PATH:-$HOME/.vagrant-dots/aivagrantsandbox}"

# Optional overrides for the model, the reasoning effort, the context window size,
# and the Ollama server, applied to the settings file in the guest below.
# All are left alone when not passed, which is how the IDE calls this.
model=
context_window_size=
reasoning_effort=
ollama_host=
disable_external_access=0

# With --prompt (or -p), qwen runs the prompt non-interactively and exits instead of
# opening an interactive session. Tracked separately from the text so that an empty
# prompt still counts as having been given.
prompt=
have_prompt=0

# With --stream as well, the output of a --prompt run is shown as it is generated rather
# than all at once when qwen finishes. See where launch_cmd is built below.
stream=0

# With --token-usage as well, the token counts of a --stream run are saved to
# tokenusage.json in the directory this script was called from.
token_usage=0

while [ $# -gt 0 ]; do
  case $1 in
      --disable-external-access)
         disable_external_access=1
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
      --context-window-size | --model | --ollama-host | --reasoning-effort | --prompt | -p)
         [ $# -ge 2 ] || { echo "qwen.sh: $1 needs a value" >&2; exit 1; }
        case $1 in
             --model)                 model=$2 ;;
             --context-window-size)         context_window_size=$2 ;;
             --reasoning-effort)      reasoning_effort=$2 ;;
             --ollama-host)           ollama_host=$2 ;;
             --prompt | -p)           prompt=$2; have_prompt=1 ;;
        esac
         shift 2
          ;;
          *)
         echo "qwen.sh: unknown argument: $1 (expected --context-window-size INTEGER, --model NAME, --reasoning-effort VALUE, --ollama-host HOST, --prompt TEXT, --stream, --token-usage, or --disable-external-access)" >&2
        exit 1
          ;;
  esac
done

if [ "$stream" = 1 ] && [ "$have_prompt" = 0 ]; then
  echo "qwen.sh: --stream only applies to a non-interactive run, so it needs --prompt" >&2
  exit 1
fi

if [ "$token_usage" = 1 ] && [ "$stream" = 0 ]; then
  echo "qwen.sh: --token-usage reads the token counts from the event stream, so it needs --stream" >&2
  exit 1
fi

# Validate reasoning effort against the allowed values.
if [ -n "$reasoning_effort" ]; then
  case "$reasoning_effort" in
       none | low | medium | high | max) ;;
          *) echo "qwen.sh: --reasoning-effort must be one of: none, low, medium, high, max"; exit 1 ;;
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

echo "Project Directory: $start_rel_q"

# Everything after --dir is passed by the guest launcher straight through to qwen, so a
# prompt becomes `qwen -p PROMPT`, its non-interactive mode. Quoted for the same reason as
# the start directory: the guest shell re-parses the command string.
agent_args="--dir $start_rel_q"
if [ "$have_prompt" = 1 ]; then
  agent_args="$agent_args -p $(printf '%q' "$prompt")"
fi
if [ "$stream" = 1 ]; then
  agent_args="$agent_args --output-format stream-json --include-partial-messages"
fi

# Edited in place in the guest, where jq is installed by the provisioner. The settings
# file is the agent's own, so the edit persists for later runs; modelProviders.openai[0]
# is the single local-Ollama entry the example settings.json in the Vagrantfile defines.
#
# Four accounts are involved and none of them can do the whole job: jq reads a file only
# the claude account can open, the redirect writes as the vagrant account that ssh landed
# on, and only root can then carry the result across, because /home/vagrant is mode 700
# and claude cannot read back what was staged there. The install flags match the ones the
# Vagrantfile uses for the same file, so the result is owned the same either way.
if [ -n "$model" ] || [ -n "$context_window_size" ] || [ -n "$reasoning_effort" ] || [ -n "$ollama_host" ]; then
  case $ollama_host in
     ''|*://*) base_url=$ollama_host ;;
     *)        base_url="http://$ollama_host:11434/v1" ;;
  esac

  settings=/home/claude/.qwen/settings.json
  filter='(if $c == null then . else .modelProviders.openai[0].generationConfig.contextWindowSize = $c end) | (if $m == "" then . else .model.name = $m | .modelProviders.openai[0].id = $m end) | (if $r == "" then . else .modelProviders.openai[0].options.reasoning_effort = $r end) | (if $u == "" then . else .security.auth.baseUrl = $u | .modelProviders.openai[0].baseUrl = $u end)'

  echo "Updating $settings in the guest ..."
  vagrant ssh -c "sudo -u claude jq --argjson c '$context_window_size' --arg m '$model' --arg r '$reasoning_effort' --arg u '$base_url' '$filter' $settings > /home/vagrant/qwen-settings.json \
     && sudo install -o claude -g claude -m 600 /home/vagrant/qwen-settings.json $settings && rm -f /home/vagrant/qwen-settings.json" || exit 1
fi

# Handed to a root-owned launcher rather than to qwen directly, because the host
# credentials the agent may need live in root-owned files that the claude account cannot
# read: the launcher is what reads them, forwards them, and then drops to that account.
#
# Ollama listens on the host, not in the guest, so 11434 is a reverse forward like 64342
# rather than a route to the host's LAN address: -R makes 127.0.0.1:11434 *inside* the
# guest come out of the host's own loopback. A host Ollama left bound to localhost needs
# no rebinding to 0.0.0.0 and no firewall hole, and the guest-side address stays the same
# whatever the provider hands out for the host. Point the agent's baseUrl at
# http://127.0.0.1:11434/v1.
# With --disable-external-access, the guest's firewall is told to refuse every new outbound
# connection except over the loopback interface, for the length of the session. Only the
# root and vagrant accounts are exempt, so a new account (or a service the agent can drive)
# is blocked by default rather than needing to be listed.
#
# It is deliberately not an owner-match on the claude account alone: anything the agent can
# get another account to run on its behalf would walk straight past such a rule.
# Default-deny closes that, and the same goes for DNS via systemd-resolved.
#
# What keeps the session working: established/related traffic is accepted, which covers the
# replies on the ssh connection carrying this terminal; sshd runs as root; the -R forwards
# come out of sshd onto the guest's loopback and the -L target is a loopback listener. The
# claude account has no sudo, so it cannot lift the rule itself. Side effect: DHCP lease
# renewal (systemd-networkd) is blocked while the session runs.
#
# The rules are removed again on the way out, because rules left behind would silently
# cap the next, ordinary launch. They are also cleared before being added, in case a
# session that was killed outright left some. Two sessions at once share the rules, so
# the first to finish lifts them for the other.
#
# Failing to install the rules aborts the launch: starting the agent with the network
# open after being asked to close it is the one outcome this option must not have.
#
# The script is shipped base64-encoded so that neither shell has to re-parse it.
if [ "$disable_external_access" = 1 ]; then
  echo "External network access disabled for the agent (loopback and ssh only)"
  guest_script=$(cat <<SCRIPT
chain=AGENT_NO_EXTERNAL
fwdchain=AGENT_NO_EXTERNAL_FWD
cleanup() {
  for ipt in iptables ip6tables; do
    command -v \$ipt >/dev/null 2>&1 || continue
    while \$ipt -D OUTPUT -j \$chain 2>/dev/null; do :; done
    while \$ipt -D FORWARD -j \$fwdchain 2>/dev/null; do :; done
    \$ipt -F \$chain 2>/dev/null
    \$ipt -X \$chain 2>/dev/null
    \$ipt -F \$fwdchain 2>/dev/null
    \$ipt -X \$fwdchain 2>/dev/null
  done
}
cleanup
trap cleanup EXIT
for ipt in iptables ip6tables; do
  command -v \$ipt >/dev/null 2>&1 || { echo "qwen.sh: \$ipt is not installed in the guest" >&2; exit 1; }
  \$ipt -N \$chain \\
    && \$ipt -A \$chain -o lo -j ACCEPT \\
    && \$ipt -A \$chain -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT \\
    && \$ipt -A \$chain -m owner --uid-owner 0 -j ACCEPT \\
    && \$ipt -A \$chain -m owner --uid-owner vagrant -j ACCEPT \\
    && \$ipt -A \$chain -j REJECT \\
    && \$ipt -I OUTPUT -j \$chain \\
    && \$ipt -N \$fwdchain \\
    && \$ipt -A \$fwdchain -j REJECT \\
    && \$ipt -I FORWARD -j \$fwdchain \\
    || { echo "qwen.sh: could not install the \$ipt rules in the guest" >&2; exit 1; }
done
/usr/local/sbin/qwen-agent $agent_args
SCRIPT
)
  guest_script_b64=$(printf '%s' "$guest_script" | base64 | tr -d '\n')
  launch_cmd="exec sudo bash -c \"\$(echo $guest_script_b64 | base64 -d)\""
else
  launch_cmd="exec sudo /usr/local/sbin/qwen-agent $agent_args"
fi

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
# status qwen's rather than jq's. It is shipped base64-encoded, like the firewall script.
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
  # With --token-usage, tee keeps a copy of the raw events in the guest as they pass, to be
  # read back once the session is over (see the end of this script). tee writes each line
  # on as soon as it reads it, so the display streams just the same. /home/vagrant is mode
  # 700, so the copy is out of the agent account's reach; the name is unique per run so
  # that two sessions at once do not share a file.
  tee_part=
  if [ "$token_usage" = 1 ]; then
    raw_events=/home/vagrant/qwen-events-$$-$RANDOM.jsonl
    tee_part=" | tee $raw_events"
  fi
  launch_cmd="set -o pipefail; ${launch_cmd#exec }$tee_part | jq -Rrj --unbuffered \"\$(echo $stream_filter_b64 | base64 -d)\""
fi

# Port forwards for the session. -R makes a service on the host reachable from the guest's
# loopback; -L does the reverse. The ports are:
#   64342        the IDE's MCP server (IntelliJ IDEA)
#   11434        Ollama
#   10000-10002  Azurite (blob, queue and table storage)
#   8080         Strata
#   8081         forwarded -L, so the host can reach Octopus running in the guest
vagrant ssh -c "$launch_cmd" -- -t \
  -R 64342:127.0.0.1:64342 \
  -R 11434:127.0.0.1:11434 \
  -L *:8081:127.0.0.1:8081 \
  -R 10000:127.0.0.1:10000 \
  -R 10001:127.0.0.1:10001 \
  -R 10002:127.0.0.1:10002 \
  -R 8080:127.0.0.1:8080
status=$?

# The run ends with a "result" event, the only one with a top-level usage object: the
# session's input, output, cached and total token counts. A second connection pulls it out
# of the copy tee kept and deletes the copy. --no-tty keeps the output free of the \r\n
# line endings and merged stderr a terminal would add, since it is going into a file.
# The filter uses no double quotes, so that neither shell has to escape any.
if [ "$token_usage" = 1 ]; then
  usage_file=$start_dir/tokenusage.json
  usage=$(vagrant ssh --no-tty -c "jq -nR '[inputs | fromjson? | .usage? // empty] | last // empty' $raw_events; rm -f $raw_events")
  if [ -n "$usage" ]; then
    printf '%s\n' "$usage" > "$usage_file" && echo "Token usage saved to $usage_file" >&2
  else
    echo "qwen.sh: the run reported no token usage, so $usage_file was not written" >&2
  fi
fi

exit $status
