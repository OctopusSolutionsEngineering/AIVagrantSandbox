#!/usr/bin/env pwsh

if (-not $env:VAGRANT_DOTFILE_PATH) { $env:VAGRANT_DOTFILE_PATH = Join-Path $HOME '.vagrant-dots/aivagrantsandbox' }

# Optional overrides for the model, the reasoning effort, and the Ollama server,
# applied to the settings file in the guest below. All are left alone when not
# passed, which is how the IDE calls this.
$model = ''
$reasoningEffort = ''
$contextWindowSize = ''
$ollamaHost = ''
$disableExternalAccess = $false

# With --prompt (or -p), qwen runs the prompt non-interactively and exits instead of
# opening an interactive session. $null means no prompt was given; '' is a given, empty one.
$prompt = $null

# With --stream as well, the output of a --prompt run is shown as it is generated rather
# than all at once when qwen finishes. See where $launchCmd is built below.
$stream = $false

# With --token-usage as well, the token counts of a --stream run are saved to
# tokenusage.json in the directory this script was called from.
$tokenUsage = $false

$i = 0
while ($i -lt $args.Count) {
     $arg = [string] $args[$i]
     if ($arg -eq '--disable-external-access') {
         $disableExternalAccess = $true
         $i += 1
         continue
     }
     if ($arg -eq '--stream') {
         $stream = $true
         $i += 1
         continue
     }
     if ($arg -eq '--token-usage') {
         $tokenUsage = $true
         $i += 1
         continue
     }
     if ($arg -eq '--model' -or $arg -eq '--reasoning-effort' -or $arg -eq '--ollama-host' -or $arg -eq '--context-window-size' -or $arg -eq '--prompt' -or $arg -eq '-p') {
         if ($i + 1 -ge $args.Count) {
             [Console]::Error.WriteLine("qwen.ps1: $arg needs a value")
             exit 1
         }
         if ($arg -eq '--model') { $model = [string] $args[$i + 1] }
         elseif ($arg -eq '--reasoning-effort') { $reasoningEffort = [string] $args[$i + 1] }
         elseif ($arg -eq '--context-window-size') { $contextWindowSize = [string] $args[$i + 1] }
         elseif ($arg -eq '--prompt' -or $arg -eq '-p') { $prompt = [string] $args[$i + 1] }
         else { $ollamaHost = [string] $args[$i + 1] }
         $i += 2
     }
     else {
         [Console]::Error.WriteLine("qwen.ps1: unknown argument: $arg (expected --model NAME, --reasoning-effort VALUE, --context-window-size INTEGER, --ollama-host HOST, --prompt TEXT, --stream, --token-usage, or --disable-external-access)")
         exit 1
     }
}

if ($stream -and $null -eq $prompt) {
    [Console]::Error.WriteLine('qwen.ps1: --stream only applies to a non-interactive run, so it needs --prompt')
    exit 1
}

if ($tokenUsage -and -not $stream) {
    [Console]::Error.WriteLine('qwen.ps1: --token-usage reads the token counts from the event stream, so it needs --stream')
    exit 1
}

# Validate reasoning effort against the allowed values.
if ($reasoningEffort -ne '') {
    $validEfforts = @('none', 'low', 'medium', 'high', 'max')
    if ($validEfforts -notcontains $reasoningEffort) {
        [Console]::Error.WriteLine("qwen.ps1: --reasoning-effort must be one of: none, low, medium, high, max")
        exit 1
    }
}

# The working directory is set to the project currently open in the IDE.
Write-Host "Host project directory: $PWD"

# ── Where the agent starts ───────────────────────────────────────────────────
# Captured before the Set-Location below, which is not optional: `vagrant ssh` only
# finds the box from the directory holding the Vagrantfile, so this script cannot stay
# where it was called from.
#
# Only one host directory is synced into the guest, and it lands at a different
# prefix (/home/claude/Code), so the one description of "here" that means the same
# thing on both sides is the path relative to that root. That is what gets sent; the
# guest resolves it against its own prefix.
#
# Anywhere on the host outside that directory has no guest equivalent at all. Rather
# than invent one, the agent starts at the root of the synced tree and the mismatch is
# reported instead of being silently absorbed — a session that quietly began
# somewhere other than where you were standing is the confusing outcome.
#
# Which directory that is has to be the same answer the Vagrantfile gave when the box
# came up, so the default and the AGENT_CODE_DIR override are spelled the same way in
# both places.
$startDir = (Get-Location).ProviderPath
$codeRoot = if ($env:AGENT_CODE_DIR) { $env:AGENT_CODE_DIR } else { Join-Path $HOME 'Code' }

# Normalise both sides before comparing: the IDE may hand over a path with a
# different case or trailing separator than the one Join-Path builds, and on
# Windows the separator itself differs from the one the guest expects.
function Get-NormalizedPath([string] $Path) {
     $resolved = try { (Resolve-Path -LiteralPath $Path -ErrorAction Stop).ProviderPath } catch { $Path }
    return $resolved.Replace('\', '/').TrimEnd('/')
}

$startNorm = Get-NormalizedPath $startDir
$rootNorm = Get-NormalizedPath $codeRoot

# Windows paths are case-insensitive; everywhere else pwsh runs they are not.
# $IsWindows only exists in PowerShell 6+, and the shell that lacks it (5.1) is
# Windows-only, so an unset value means Windows too.
$onWindows = $IsWindows -or ($null -eq $IsWindows)
$comparison = if ($onWindows) { 'OrdinalIgnoreCase' } else { 'Ordinal' }

if ($startNorm.Equals($rootNorm, $comparison)) {
     $startRel = '.'
}
elseif ($startNorm.StartsWith("$rootNorm/", $comparison)) {
     $startRel = $startNorm.Substring($rootNorm.Length + 1)
}
else {
     [Console]::Error.WriteLine("qwen.ps1: $startDir is outside $codeRoot, which is the only directory " +
                                'synced into the guest — starting the agent at the root of the synced tree')
     $startRel = '.'
}

# The relative path is spliced into a command string that a shell in the guest
# re-parses, so it has to survive that second round of word splitting intact.
# Single quotes stop the guest shell from touching the contents; an embedded single
# quote is closed, escaped literally, and reopened.
function ConvertTo-ShellQuoted([string] $Value) {
    return "'" + $Value.Replace("'", "'\''") + "'"
}
$startRelQ = ConvertTo-ShellQuoted $startRel

# `vagrant ssh` only finds the box from the directory holding the Vagrantfile, which is
# the directory holding this script. Taken from $PSScriptRoot rather than written out, so
# a clone anywhere on the host works, including one outside the synced tree.
try {
    Set-Location -LiteralPath $PSScriptRoot -ErrorAction Stop
    if (-not (Test-Path -LiteralPath 'Vagrantfile')) {
        throw "no Vagrantfile in $PSScriptRoot — this script has to stay beside it"
    }
}
catch {
     [Console]::Error.WriteLine("qwen.ps1: $($_.Exception.Message)")
    exit 1
}

Write-Host "Project Directory: $startRelQ"

# Everything after --dir is passed by the guest launcher straight through to qwen, so a
# prompt becomes `qwen -p PROMPT`, its non-interactive mode. Quoted for the same reason as
# the start directory: the guest shell re-parses the command string.
$agentArgs = "--dir $startRelQ"
if ($null -ne $prompt) {
    $agentArgs += ' -p ' + (ConvertTo-ShellQuoted $prompt)
}
if ($stream) {
    $agentArgs += ' --output-format stream-json --include-partial-messages'
}

# Edited in place in the guest, where jq is installed by the provisioner. The settings
# file is the agent's own, so the edit persists for later runs; modelProviders.openai[0]
# is the single local-Ollama entry the example settings.json in the Vagrantfile defines.
#
# Three accounts are involved and none of them can do the whole job: jq reads a file only
# the claude account can open, the redirect writes as the vagrant account that ssh landed
# on, and only root can then carry the result across, because /home/vagrant is mode 700
# and claude cannot read back what was staged there. The install flags match the ones the
# Vagrantfile uses for the same file, so the result is owned the same either way.
if ($model -ne '' -or $reasoningEffort -ne '' -or $contextWindowSize -ne '' -or $ollamaHost -ne '') {
     $baseUrl =
        if ($ollamaHost -eq '' -or $ollamaHost -match '://') { $ollamaHost }
        else { "http://${ollamaHost}:11434/v1" }

     $settings = '/home/claude/.qwen/settings.json'
      # Single-quoted so that PowerShell leaves jq's $c, $m, $r, and $u alone.
      $filter = '(if $c == null then . else .modelProviders.openai[0].generationConfig.contextWindowSize = $c end) | (if $m == "" then . else .model.name = $m | .modelProviders.openai[0].id = $m end) | (if $r == "" then . else .modelProviders.openai[0].options.reasoning_effort = $r end) | (if $u == "" then . else .security.auth.baseUrl = $u | .modelProviders.openai[0].baseUrl = $u end)'

    Write-Host "Updating $settings in the guest ..."
    vagrant ssh -c "sudo -u claude jq --argjson c '"$contextWindowSize"' --arg m '$model' --arg r '$reasoningEffort' --arg u '$baseUrl' '$filter' $settings > /home/vagrant/qwen-settings.json && sudo install -o claude -g claude -m 600 /home/vagrant/qwen-settings.json $settings && rm -f /home/vagrant/qwen-settings.json"
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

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
# connection except over loopback, for the length of the session. Only root and vagrant are
# exempt: default-deny rather than an owner-match on claude, so work the agent gets another
# account to do on its behalf is blocked too. SSH and the
# -R/-L forwards keep working (established traffic, sshd as root, loopback). See qwen.sh.
if ($disableExternalAccess) {
    Write-Host 'External network access disabled for the agent (loopback and ssh only)'
    $guestScript = @"
chain=AGENT_NO_EXTERNAL
fwdchain=AGENT_NO_EXTERNAL_FWD
cleanup() {
  for ipt in iptables ip6tables; do
    command -v `$ipt >/dev/null 2>&1 || continue
    while `$ipt -D OUTPUT -j `$chain 2>/dev/null; do :; done
    while `$ipt -D FORWARD -j `$fwdchain 2>/dev/null; do :; done
    `$ipt -F `$chain 2>/dev/null
    `$ipt -X `$chain 2>/dev/null
    `$ipt -F `$fwdchain 2>/dev/null
    `$ipt -X `$fwdchain 2>/dev/null
  done
}
cleanup
trap cleanup EXIT
for ipt in iptables ip6tables; do
  command -v `$ipt >/dev/null 2>&1 || { echo "qwen.ps1: `$ipt is not installed in the guest" >&2; exit 1; }
  `$ipt -N `$chain \
    && `$ipt -A `$chain -o lo -j ACCEPT \
    && `$ipt -A `$chain -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT \
    && `$ipt -A `$chain -m owner --uid-owner 0 -j ACCEPT \
    && `$ipt -A `$chain -m owner --uid-owner vagrant -j ACCEPT \
    && `$ipt -A `$chain -j REJECT \
    && `$ipt -I OUTPUT -j `$chain \
    && `$ipt -N `$fwdchain \
    && `$ipt -A `$fwdchain -j REJECT \
    && `$ipt -I FORWARD -j `$fwdchain \
    || { echo "qwen.ps1: could not install the `$ipt rules in the guest" >&2; exit 1; }
done
/usr/local/sbin/qwen-agent $agentArgs
"@
    $guestScript = $guestScript.Replace("`r`n", "`n")
    $guestScriptB64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($guestScript))
    $launchCmd = "exec sudo bash -c `"`$(echo $guestScriptB64 | base64 -d)`""
}
else {
    $launchCmd = "exec sudo /usr/local/sbin/qwen-agent $agentArgs"
}

# In text mode qwen holds all of its output back until the run is over, so --stream has it
# emit stream-json instead and turns that back into readable output with jq, which runs in
# the guest so that the host needs no jq of its own. The filter prints the main agent's text
# as it arrives, a line for each tool call, and the error a failed run ends with. See
# qwen.sh for the details; the filter must stay the same in both scripts.
if ($stream) {
    # Single-quoted so that PowerShell leaves jq's syntax alone.
    $streamFilter = @'
fromjson? |
if .type == "stream_event" and .parent_tool_use_id == null then
  if .event.type == "content_block_delta" and .event.delta.type == "text_delta" then .event.delta.text
  elif .event.type == "message_stop" then "\n"
  else empty end
elif .type == "assistant" then
  .message.content[]? | select(.type == "tool_use") | "[tool] \(.name) \(.input | tostring | .[0:200])\n"
elif .type == "result" and .is_error then
  "[error] \(.error.message)\n"
else empty end
'@
    $streamFilter = $streamFilter.Replace("`r`n", "`n")
    $streamFilterB64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($streamFilter))
    # With --token-usage, tee keeps a copy of the raw events in the guest, out of the agent
    # account's reach, to be read back after the session. See qwen.sh.
    $teePart = ''
    if ($tokenUsage) {
        $rawEvents = "/home/vagrant/qwen-events-$([guid]::NewGuid().ToString('N')).jsonl"
        $teePart = " | tee $rawEvents"
    }
    $launchCmd = "set -o pipefail; $($launchCmd -replace '^exec ', '')$teePart | jq -Rrj --unbuffered `"`$(echo $streamFilterB64 | base64 -d)`""
}

# Port forwards for the session. -R makes a service on the host reachable from the guest's
# loopback; -L does the reverse. The ports are:
#   64342        the IDE's MCP server (IntelliJ IDEA)
#   11434        Ollama
#   10000-10002  Azurite (blob, queue and table storage)
#   8080         Strata
#   8083         forwarded -L, so the host can reach Octopus running in the guest
vagrant ssh -c $launchCmd -- -t `
  -R 64342:127.0.0.1:64342 `
  -R 11434:127.0.0.1:11434 `
  -L 127.0.0.1:8083:127.0.0.1:8083 `
  -R 10000:127.0.0.1:10000 `
  -R 10001:127.0.0.1:10001 `
  -R 10002:127.0.0.1:10002 `
  -R 8080:127.0.0.1:8080
$status = $LASTEXITCODE

# The run ends with a "result" event, the only one with a top-level usage object. A second
# connection pulls it out of the copy tee kept and deletes the copy. See qwen.sh.
if ($tokenUsage) {
    $usageFile = Join-Path $startDir 'tokenusage.json'
    $usage = (vagrant ssh --no-tty -c "jq -nR '[inputs | fromjson? | .usage? // empty] | last // empty' $rawEvents; rm -f $rawEvents") -join "`n"
    if ($usage.Trim() -ne '') {
        # Written without a byte-order mark, which Windows PowerShell's UTF8 encoding adds.
        [IO.File]::WriteAllText($usageFile, "$usage`n", (New-Object Text.UTF8Encoding $false))
        [Console]::Error.WriteLine("Token usage saved to $usageFile")
    }
    else {
        [Console]::Error.WriteLine("qwen.ps1: the run reported no token usage, so $usageFile was not written")
    }
}

exit $status
