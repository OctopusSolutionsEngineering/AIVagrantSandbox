#!/usr/bin/env pwsh

if (-not $env:VAGRANT_DOTFILE_PATH) { $env:VAGRANT_DOTFILE_PATH = Join-Path $HOME '.vagrant-dots/aivagrantsandbox' }

# --allow-domain DOMAIN (repeatable; a value may also be a comma-separated list) lets the
# agent reach that domain and its subdomains through the guest's allowlisting proxy.
# --disable-external-access refuses every other outbound connection for the session; the
# agent then needs the Anthropic API among the allowed domains to work at all. Both are
# handled in the guest by agent-session; see the Vagrantfile. The allowlist starts out as
# the domains Claude Code itself needs; --allow-domain adds to it.
$disableExternalAccess = $false
# anthropic.com and its subdomains cover the API (api.), login (console.), telemetry
# (statsig.) and MCP connectors configured on claude.ai (mcp-proxy.); platform.claude.com
# and claude.ai cover login too; octopus.com and octopus.app (Octopus Cloud instances)
# are for Octopus Deploy.
$allowDomains = @('anthropic.com', 'platform.claude.com', 'claude.ai', 'octopus.com', 'octopus.app')

$i = 0
while ($i -lt $args.Count) {
    $arg = [string] $args[$i]
    if ($arg -eq '--disable-external-access') {
        $disableExternalAccess = $true
        $i += 1
    }
    elseif ($arg -eq '--allow-domain') {
        if ($i + 1 -ge $args.Count) {
            [Console]::Error.WriteLine("claude.ps1: $arg needs a value")
            exit 1
        }
        $allowDomains += [string] $args[$i + 1]
        $i += 2
    }
    else {
        [Console]::Error.WriteLine("claude.ps1: unknown argument: $arg (expected --allow-domain DOMAIN or --disable-external-access)")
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
    [Console]::Error.WriteLine("claude.ps1: $startDir is outside $codeRoot, which is the only directory " +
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
    [Console]::Error.WriteLine("claude.ps1: $($_.Exception.Message)")
    exit 1
}

Write-Host "Project Directory: $startRelQ"

$sessionArgs = ''
if ($disableExternalAccess) {
    Write-Host 'External network access disabled for the agent (loopback, ssh and the domain proxy only)'
    $sessionArgs += ' --disable-external-access'
}
if ($allowDomains.Count -gt 0) {
    Write-Host "Domains reachable through the proxy: $($allowDomains -join ' ')"
    foreach ($domain in $allowDomains) {
        $sessionArgs += ' --allow-domain ' + (ConvertTo-ShellQuoted $domain)
    }
}

vagrant ssh -c "exec sudo /usr/local/sbin/agent-session$sessionArgs -- claude-agent --dir $startRelQ" -- -t `
  -R 64518:127.0.0.1:64518 `
  -R 10000:127.0.0.1:10000 `
  -R 10001:127.0.0.1:10001 `
  -R 10002:127.0.0.1:10002
exit $LASTEXITCODE
