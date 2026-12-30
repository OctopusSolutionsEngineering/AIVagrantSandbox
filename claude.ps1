#!/usr/bin/env pwsh

if (-not $env:VAGRANT_DOTFILE_PATH) { $env:VAGRANT_DOTFILE_PATH = Join-Path $HOME '.vagrant-dots/aivagrantsandbox' }

# --allow-domain DOMAIN (repeatable; a value may also be a comma-separated list) lets the
# agent reach that domain and its subdomains through the guest's allowlisting proxy.
# Every other outbound connection is refused for the session by default, so the agent
# needs the Anthropic API among the allowed domains to work at all; --enable-external-access
# lifts that and leaves the network open. Both are handled in the guest by agent-session
# (which takes --disable-external-access); see the Vagrantfile. The allowlist starts out as
# the domains Claude Code itself needs; --allow-domain adds to it.
# --expose-azurite forwards the Azurite emulator's ports on the host (10000-10002: blob,
# queue and table storage) into the guest; they are not forwarded otherwise.
$enableExternalAccess = $false
# With --expose-dockerhub, the guest's rootless dockerd can pull images from Docker Hub
# while external access is disabled (the agent itself still cannot reach it). It pulls
# through a mirror that refuses pushes, so it is not a way to send data out. See qwen.sh
# and the Vagrantfile.
# With --expose-mcr, the same goes for Microsoft Container Registry (mcr.microsoft.com,
# e.g. mcr.microsoft.com/mssql/server:2022-latest). Its hosts are let through the
# guest's Docker proxy; MCR is read-only to everyone but Microsoft. See MCR_FILTER in
# the Vagrantfile.
# With --expose-ghcr, the same goes for GitHub Container Registry (ghcr.io), through the
# Docker proxy like MCR. Unlike MCR it is NOT pull-only: GHCR accepts pushes from any
# token with write:packages, so a warning is printed at startup. See GHCR_FILTER in the
# Vagrantfile.
$exposeDockerHub = $false
$exposeMcr = $false
$exposeGhcr = $false
$exposeAzurite = $false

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
$credentialGroupFlags = @('--expose-octopus-creds', '--expose-azure-creds', '--expose-github-creds', '--expose-github-package-creds',
    '--expose-git-service-creds', '--expose-mailtrap-creds', '--expose-dockerhub-creds', '--expose-irc-creds')
$exposeCreds = @()

# With --prompt (or -p), Claude Code runs the prompt non-interactively (`claude -p`),
# prints the result and exits instead of opening an interactive session. $null means no
# prompt was given; '' is a given, empty one.
$prompt = $null

# --append-system-prompt TEXT adds instructions to the end of Claude Code's default system
# prompt for this session (`claude --append-system-prompt`), in an interactive session or a
# --prompt run alike. $null means none was given; '' is a given, empty one. See claude.sh.
$appendSystemPrompt = $null

# --model NAME overrides the model Claude Code would otherwise use, for this session only
# (`claude --model NAME`). NAME is anything claude accepts: an alias such as opus or
# sonnet, or a full model ID. Left alone when not passed, or passed empty.
$model = ''

# --resume [SESSION] resumes an earlier conversation (`claude --resume`). With a session
# ID (or name) it goes straight to that one; without, claude shows its picker of the
# project's past sessions, which needs an interactive session. The value is optional, so
# the next argument is only taken as one when it does not start with "-".
$resume = $false
$resumeSession = ''

# With --capture-session, the ID of the session is saved to session.json in the directory
# this script was called from when claude exits, as {"session": {"id": "<id>"}}, so that a
# later run can pick it up again with --resume. See claude.sh and the end of this script.
$captureSession = $false

# With --stream as well, the output of a --prompt run is shown as it is generated rather
# than all at once when claude finishes. See where $launchCmd is built below.
$stream = $false

# With --token-usage as well, the token counts of a --stream run are saved to
# tokenusage.json in the directory this script was called from, in the same form
# qwen.ps1 writes them.
$tokenUsage = $false

# With --capture-output, the final result of a --prompt run (the text of claude's last
# reply, without its thinking or tool calls) is saved to output.txt in the directory this
# script was called from. See claude.sh and the end of this script.
$captureOutput = $false

# Host ports to forward into the guest, from each --forward-port (repeatable; a value may
# also be a comma-separated list). Each becomes -R PORT:127.0.0.1:PORT, so a service on the
# host's loopback is reachable on the same port on the guest's.
$forwardPorts = @()
# Guest ports to forward to the host, from each --forward-guest-port (same format). Each
# becomes -L 127.0.0.1:PORT:127.0.0.1:PORT, so a service on the guest's loopback is
# reachable on the same port on the host's loopback (and not from other machines).
$forwardGuestPorts = @()
function Add-ForwardPorts([string] $flag, [string] $value) {
    foreach ($p in $value.Split(',')) {
        $p = $p.Trim()
        if ($p -eq '') { continue }
        if ($p -notmatch '^[0-9]{1,5}$' -or [int] $p -lt 1 -or [int] $p -gt 65535) {
            [Console]::Error.WriteLine("claude.ps1: ${flag}: '$p' is not a port number (1-65535)")
            exit 1
        }
        if ($flag -eq '--forward-port') { $script:forwardPorts += [int] $p }
        else { $script:forwardGuestPorts += [int] $p }
    }
}
# MCP servers claude may start, from each --allow-mcp-server (repeatable; a value may also
# be a comma-separated list). They become allowedMcpServers in the guest's root-owned
# /etc/claude-code/managed-settings.json, updated for every session. See claude.sh.
$allowedMcpServers = @()
function Add-AllowedMcpServers([string] $value) {
    foreach ($s in $value.Split(',')) {
        $s = $s.Trim()
        if ($s -eq '') { continue }
        if ($s -cnotmatch '^[A-Za-z0-9_-]+$') {
            [Console]::Error.WriteLine("claude.ps1: --allow-mcp-server: '$s' is not an MCP server name (letters, digits, '-' and '_')")
            exit 1
        }
        $script:allowedMcpServers += $s
    }
}

# Services on other machines to reach from the guest, from each --forward-remote
# (repeatable; a value may also be a comma-separated list), as [GUEST_PORT:]HOST:PORT.
# Each becomes -R GUEST_PORT:HOST:PORT, so GUEST_PORT (PORT when left out) on the guest's
# loopback reaches PORT on HOST. The connection to HOST is made by ssh on the host, not
# from the guest, so it works with external access disabled. See qwen.sh.
$forwardRemotes = @()
function Add-ForwardRemotes([string] $value) {
    foreach ($r in $value.Split(',')) {
        $r = $r.Trim()
        if ($r -eq '') { continue }
        if ($r -notmatch '^(([0-9]{1,5}):)?([A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?):([0-9]{1,5})$') {
            [Console]::Error.WriteLine("claude.ps1: --forward-remote: '$r' is not [GUEST_PORT:]HOST:PORT")
            exit 1
        }
        $port = [int] $Matches[5]
        $guestPort = if ($Matches[2]) { [int] $Matches[2] } else { $port }
        $remoteHost = $Matches[3]
        foreach ($p in @($guestPort, $port)) {
            if ($p -lt 1 -or $p -gt 65535) {
                [Console]::Error.WriteLine("claude.ps1: --forward-remote: '$p' in '$r' is not a port number (1-65535)")
                exit 1
            }
        }
        $script:forwardRemotes += "${guestPort}:${remoteHost}:${port}"
    }
}
# anthropic.com and its subdomains cover the API (api.), login (console.), telemetry
# (statsig.) and MCP connectors configured on claude.ai (mcp-proxy.); platform.claude.com
# and claude.ai cover login too. --expose-octopus adds octopus.com and octopus.app
# (Octopus Cloud instances), for Octopus Deploy; they are not allowed otherwise.
$allowDomains = @('anthropic.com', 'platform.claude.com', 'claude.ai')
# --allow-cidr CIDR (repeatable; a value may also be a comma-separated list) lets the
# agent, and the containers it starts, connect directly to that IPv4 or IPv6 address
# range (or a single address) while external access is disabled, bypassing the proxy.
# DNS still only resolves the allowed domains. Has no effect with
# --enable-external-access.
$allowCidrs = @()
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
$persistDomains = @()
$persistDocker = @()
# --persist-claude saves the hostnames Claude Code itself needs (anthropic.com,
# platform.claude.com, claude.ai) in the guest, so every later session allows them too.
# For concurrent access: a session started by a script that does not allow them (qwen's)
# replaces the shared allowlist and would otherwise cut off a running Claude session.
$clearPersisted = $false
function Add-ExposedDomains([string] $flag, [string[]] $domains) {
    $script:allowDomains += $domains
    if ($flag.StartsWith('--persist-expose-')) { $script:persistDomains += $domains }
}

$i = 0
while ($i -lt $args.Count) {
    $arg = [string] $args[$i]
    if ($arg -eq '--enable-external-access') {
        $enableExternalAccess = $true
        $i += 1
    }
    elseif ($arg -eq '--expose-dockerhub') {
        $exposeDockerHub = $true
        $i += 1
    }
    elseif ($arg -eq '--expose-mcr') {
        $exposeMcr = $true
        $i += 1
    }
    elseif ($arg -eq '--persist-expose-dockerhub') {
        $exposeDockerHub = $true
        $persistDocker += 'dockerhub'
        $i += 1
    }
    elseif ($arg -eq '--persist-expose-mcr') {
        $exposeMcr = $true
        $persistDocker += 'mcr'
        $i += 1
    }
    elseif ($arg -eq '--expose-ghcr') {
        $exposeGhcr = $true
        $i += 1
    }
    elseif ($arg -eq '--persist-claude') {
        $persistDomains += @('anthropic.com', 'platform.claude.com', 'claude.ai')
        $i += 1
    }
    elseif ($arg -eq '--clear-persisted-exposures') {
        $clearPersisted = $true
        $i += 1
    }
    elseif (@('--expose-octopus', '--persist-expose-octopus') -contains $arg) {
        Add-ExposedDomains $arg @('octopus.com', 'octopus.app')
        $i += 1
    }
    elseif (@('--expose-github', '--persist-expose-github') -contains $arg) {
        Add-ExposedDomains $arg @('github.com', 'proxy.golang.org', 'sum.golang.org')
        $i += 1
    }
    elseif (@('--expose-go', '--persist-expose-go') -contains $arg) {
        Add-ExposedDomains $arg @('go.dev', 'golang.org', 'dl.google.com', 'storage.googleapis.com')
        $i += 1
    }
    elseif (@('--expose-nuget', '--persist-expose-nuget') -contains $arg) {
        Add-ExposedDomains $arg @('api.nuget.org')
        $i += 1
    }
    elseif (@('--expose-npm', '--persist-expose-npm') -contains $arg) {
        Add-ExposedDomains $arg @('registry.npmjs.org', 'registry.yarnpkg.com')
        $i += 1
    }
    elseif (@('--expose-maven', '--persist-expose-maven') -contains $arg) {
        Add-ExposedDomains $arg @('repo.maven.apache.org', 'repo1.maven.org', 'oss.sonatype.org', 'central.sonatype.com', 'jitpack.io')
        $i += 1
    }
    elseif (@('--expose-feedz', '--persist-expose-feedz') -contains $arg) {
        Add-ExposedDomains $arg @('f.feedz.io')
        $i += 1
    }
    elseif (@('--expose-terraform', '--persist-expose-terraform') -contains $arg) {
        Add-ExposedDomains $arg @('registry.terraform.io')
        $i += 1
    }
    elseif (@('--expose-pypi', '--persist-expose-pypi') -contains $arg) {
        Add-ExposedDomains $arg @('pypi.org', 'files.pythonhosted.org')
        $i += 1
    }
    elseif ($arg -eq '--expose-octopus-license') {
        $exposeCreds += 'octopus-license'
        $i += 1
    }
    elseif ($credentialGroupFlags -contains $arg) {
        $exposeCreds += $arg.ToLowerInvariant() -replace '^--expose-', '' -replace '-creds$', ''
        $i += 1
    }
    elseif ($arg -eq '--expose-azurite') {
        $exposeAzurite = $true
        $i += 1
    }
    elseif ($arg -eq '--allow-mcp-server') {
        if ($i + 1 -ge $args.Count) {
            [Console]::Error.WriteLine("claude.ps1: $arg needs a value")
            exit 1
        }
        Add-AllowedMcpServers ([string] $args[$i + 1])
        $i += 2
    }
    elseif ($arg -eq '--forward-remote') {
        if ($i + 1 -ge $args.Count) {
            [Console]::Error.WriteLine("claude.ps1: $arg needs a value")
            exit 1
        }
        Add-ForwardRemotes ([string] $args[$i + 1])
        $i += 2
    }
    elseif ($arg -eq '--forward-port' -or $arg -eq '--forward-guest-port') {
        if ($i + 1 -ge $args.Count) {
            [Console]::Error.WriteLine("claude.ps1: $arg needs a value")
            exit 1
        }
        Add-ForwardPorts $arg ([string] $args[$i + 1])
        $i += 2
    }
    elseif ($arg -eq '--stream') {
        $stream = $true
        $i += 1
    }
    elseif ($arg -eq '--token-usage') {
        $tokenUsage = $true
        $i += 1
    }
    elseif ($arg -eq '--capture-session') {
        $captureSession = $true
        $i += 1
    }
    elseif ($arg -eq '--capture-output') {
        $captureOutput = $true
        $i += 1
    }
    elseif ($arg -eq '--prompt' -or $arg -eq '-p') {
        if ($i + 1 -ge $args.Count) {
            [Console]::Error.WriteLine("claude.ps1: $arg needs a value")
            exit 1
        }
        $prompt = [string] $args[$i + 1]
        $i += 2
    }
    elseif ($arg -eq '--append-system-prompt') {
        if ($i + 1 -ge $args.Count) {
            [Console]::Error.WriteLine("claude.ps1: $arg needs a value")
            exit 1
        }
        $appendSystemPrompt = [string] $args[$i + 1]
        $i += 2
    }
    elseif ($arg -eq '--model') {
        if ($i + 1 -ge $args.Count) {
            [Console]::Error.WriteLine("claude.ps1: $arg needs a value")
            exit 1
        }
        $model = [string] $args[$i + 1]
        $i += 2
    }
    elseif ($arg -eq '--resume' -or $arg -eq '-r') {
        $resume = $true
        $next = if ($i + 1 -lt $args.Count) { [string] $args[$i + 1] } else { '' }
        if ($next -ne '' -and -not $next.StartsWith('-')) {
            $resumeSession = $next
            $i += 2
        }
        else {
            $i += 1
        }
    }
    elseif ($arg -eq '--allow-domain') {
        if ($i + 1 -ge $args.Count) {
            [Console]::Error.WriteLine("claude.ps1: $arg needs a value")
            exit 1
        }
        $allowDomains += [string] $args[$i + 1]
        $i += 2
    }
    elseif ($arg -eq '--allow-cidr') {
        if ($i + 1 -ge $args.Count) {
            [Console]::Error.WriteLine("claude.ps1: $arg needs a value")
            exit 1
        }
        $allowCidrs += [string] $args[$i + 1]
        $i += 2
    }
    else {
        [Console]::Error.WriteLine("claude.ps1: unknown argument: $arg (expected --allow-domain DOMAIN, --allow-cidr CIDR, --allow-mcp-server NAME, --model NAME, --resume [SESSION], --prompt TEXT, --append-system-prompt TEXT, --stream, --token-usage, --capture-session, --capture-output, --forward-port PORT, --forward-guest-port PORT, --forward-remote [GUEST_PORT:]HOST:PORT, --expose-dockerhub, --expose-mcr, --expose-ghcr, --expose-octopus, --expose-github, --expose-go, --expose-nuget, --expose-npm, --expose-maven, --expose-feedz, --expose-terraform, --expose-pypi, --persist-expose-octopus, --persist-expose-github, --persist-expose-go, --persist-expose-nuget, --persist-expose-npm, --persist-expose-maven, --persist-expose-feedz, --persist-expose-terraform, --persist-expose-pypi, --persist-expose-dockerhub, --persist-expose-mcr, --persist-claude, --clear-persisted-exposures, --expose-octopus-creds, --expose-octopus-license, --expose-azure-creds, --expose-github-creds, --expose-github-package-creds, --expose-git-service-creds, --expose-mailtrap-creds, --expose-dockerhub-creds, --expose-irc-creds, --expose-azurite, or --enable-external-access)")
        exit 1
    }
}

if ($stream -and $null -eq $prompt) {
    [Console]::Error.WriteLine('claude.ps1: --stream only applies to a non-interactive run, so it needs --prompt')
    exit 1
}

if ($resume -and $resumeSession -eq '' -and $null -ne $prompt) {
    [Console]::Error.WriteLine("claude.ps1: --resume without a session ID opens claude's session picker, which a --prompt run has no terminal for; pass the session ID")
    exit 1
}

if ($tokenUsage -and -not $stream) {
    [Console]::Error.WriteLine('claude.ps1: --token-usage reads the token counts from the event stream, so it needs --stream')
    exit 1
}

if ($captureOutput -and $null -eq $prompt) {
    [Console]::Error.WriteLine('claude.ps1: --capture-output saves the result of a non-interactive run, so it needs --prompt')
    exit 1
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

# Start the VM if it is not already running. vagrant's output goes to stderr so it
# cannot mix into output captured from a --prompt run.
if (-not ((vagrant status --machine-readable 2>$null) -match ',state,running')) {
    [Console]::Error.WriteLine("claude.ps1: the Vagrant VM is not running, running vagrant up")
    vagrant up 2>&1 | ForEach-Object { [Console]::Error.WriteLine($_) }
    if ($LASTEXITCODE -ne 0) { exit 1 }
}

Write-Host "Project Directory: $startRelQ"

$sessionArgs = ''
if (-not $enableExternalAccess) {
    Write-Host 'External network access disabled for the agent (loopback, ssh and the domain proxy only)'
    $sessionArgs += ' --disable-external-access'
}
if ($exposeDockerHub) {
    if ($enableExternalAccess) {
        [Console]::Error.WriteLine("claude.ps1: --expose-dockerhub has no effect with --enable-external-access, which already lets Docker pull from anywhere")
    }
    else {
        Write-Host 'Docker Hub reachable by the guest''s dockerd, for image pulls only'
        $sessionArgs += ' --expose-dockerhub'
    }
}
if ($exposeMcr) {
    if ($enableExternalAccess) {
        [Console]::Error.WriteLine("claude.ps1: --expose-mcr has no effect with --enable-external-access, which already lets Docker pull from anywhere")
    }
    else {
        Write-Host 'Microsoft Container Registry reachable by the guest''s dockerd, for image pulls only'
        $sessionArgs += ' --expose-mcr'
    }
}
if ($exposeGhcr) {
    if ($enableExternalAccess) {
        [Console]::Error.WriteLine("claude.ps1: --expose-ghcr has no effect with --enable-external-access, which already lets Docker pull from anywhere")
    }
    else {
        Write-Host 'GitHub Container Registry reachable by the guest''s dockerd'
        [Console]::Error.WriteLine("claude.ps1: WARNING: --expose-ghcr is not pull-only. GHCR accepts pushes, and the guest cannot tell them apart from pulls, so the agent can push packages (and with them, data) using any token with write:packages, including one supplied in a prompt. GH_TOKEN itself is checked to be read:packages only.")
        $sessionArgs += ' --expose-ghcr'
    }
}
if ($allowCidrs.Count -gt 0) {
    if ($enableExternalAccess) {
        [Console]::Error.WriteLine("claude.ps1: --allow-cidr has no effect with --enable-external-access, which already leaves the network open")
    }
    else {
        Write-Host "Address ranges reachable directly, past the firewall: $($allowCidrs -join ' ')"
        foreach ($cidr in $allowCidrs) {
            $sessionArgs += ' --allow-cidr ' + (ConvertTo-ShellQuoted $cidr)
        }
    }
}
if ($allowDomains.Count -gt 0) {
    Write-Host "Domains reachable through the proxy: $($allowDomains -join ' ')"
    foreach ($domain in $allowDomains) {
        $sessionArgs += ' --allow-domain ' + (ConvertTo-ShellQuoted $domain)
    }
}
foreach ($registry in $persistDocker) {
    Write-Host "Docker $registry kept reachable for later sessions too"
    $sessionArgs += ' --persist-docker ' + $registry
}
if ($persistDomains.Count -gt 0) {
    Write-Host "Domains kept reachable for later sessions too: $($persistDomains -join ' ')"
    foreach ($domain in $persistDomains) {
        $sessionArgs += ' --persist-domain ' + (ConvertTo-ShellQuoted $domain)
    }
}
if ($clearPersisted) {
    Write-Host "Domains kept from earlier sessions cleared"
    $sessionArgs += ' --clear-persisted-domains --clear-persisted-docker'
}
if (($exposeCreds -contains 'github') -and ($exposeCreds -contains 'github-package')) {
    [Console]::Error.WriteLine("claude.ps1: --expose-github-creds and --expose-github-package-creds are mutually exclusive")
    exit 2
}
if ($exposeCreds.Count -gt 0) {
    Write-Host "Credential groups forwarded to the agent: $($exposeCreds -join ' ')"
    foreach ($group in $exposeCreds) {
        $sessionArgs += ' --expose-creds ' + (ConvertTo-ShellQuoted $group)
    }
}

# Ports forwarded on request: host ports (-R) from --expose-azurite (Azurite's) and
# --forward-port, guest ports (-L) from --forward-guest-port. A port that is already
# forwarded in the same direction is skipped, since ssh would only warn that the second
# forward failed. An empty array splats to no arguments.
if ($exposeAzurite) { $forwardPorts += @(10000, 10001, 10002) }
$extraForwards = @()
$seenPorts = @(64518)
$shownPorts = @()
foreach ($port in $forwardPorts) {
    if ($seenPorts -contains $port) { continue }
    $seenPorts += $port
    $shownPorts += $port
    $extraForwards += @('-R', "${port}:127.0.0.1:${port}")
}
if ($shownPorts.Count -gt 0) { Write-Host "Host ports forwarded to the guest: $($shownPorts -join ' ')" }
# --forward-remote forwards share the guest's port space with the ones above, so a guest
# port already taken is skipped, with a warning since the two would reach different places.
foreach ($remote in $forwardRemotes) {
    $port = [int] $remote.Split(':')[0]
    if ($seenPorts -contains $port) {
        [Console]::Error.WriteLine("claude.ps1: guest port $port is already forwarded, skipping --forward-remote $remote")
        continue
    }
    $seenPorts += $port
    Write-Host "Guest port $port forwarded to $($remote.Substring($remote.IndexOf(':') + 1)) (connected from the host)"
    $extraForwards += @('-R', $remote)
}
$seenPorts = @()
$shownPorts = @()
foreach ($port in $forwardGuestPorts) {
    if ($seenPorts -contains $port) { continue }
    $seenPorts += $port
    $shownPorts += $port
    $extraForwards += @('-L', "127.0.0.1:${port}:127.0.0.1:${port}")
}
if ($shownPorts.Count -gt 0) { Write-Host "Guest ports forwarded to the host: $($shownPorts -join ' ')" }

# Everything after --dir is passed by the guest launcher straight through to claude, so a
# prompt becomes `claude -p PROMPT`, a model `claude --model NAME` and a resume
# `claude --resume [SESSION]`. Quoted because the guest shell re-parses the command.
$agentArgs = "--dir $startRelQ"
if ($model -ne '') {
    Write-Host "Model: $model"
    $agentArgs += ' --model ' + (ConvertTo-ShellQuoted $model)
}
if ($resume) {
    if ($resumeSession -ne '') {
        Write-Host "Resuming session: $resumeSession"
        $agentArgs += ' --resume ' + (ConvertTo-ShellQuoted $resumeSession)
    }
    else {
        $agentArgs += ' --resume'
    }
}
if ($null -ne $prompt) {
    $agentArgs += ' -p ' + (ConvertTo-ShellQuoted $prompt)
}
if ($null -ne $appendSystemPrompt) {
    $agentArgs += ' --append-system-prompt ' + (ConvertTo-ShellQuoted $appendSystemPrompt)
}
# A new session is given its ID up front (`claude --session-id`); a resumed one keeps its
# own, which is looked up when the run is over. See claude.sh.
$sessionId = ''
if ($captureSession -and -not $resume) {
    $sessionId = [guid]::NewGuid().ToString()
    $agentArgs += " --session-id $sessionId"
}
# claude only emits stream-json from a -p run with --verbose.
if ($stream) {
    $agentArgs += ' --output-format stream-json --verbose --include-partial-messages'
}
$launchCmd = "exec sudo /usr/local/sbin/agent-session$sessionArgs -- claude-agent $agentArgs"

# --stream turns claude's stream-json back into readable output with jq in the guest, and
# --token-usage and --capture-output keep a copy of what claude prints there (the raw events
# of a --stream run, the text of any other) to read back afterwards. See claude.sh for the
# details; the filters must stay the same in both scripts.
$guestCopy = ''
if ($tokenUsage -or $captureOutput) {
    $guestCopy = "/home/vagrant/claude-output-$([guid]::NewGuid().ToString('N'))"
}
if ($stream) {
    # Single-quoted so that PowerShell leaves jq's syntax alone.
    $streamFilter = @'
fromjson? |
if .type == "stream_event" and .parent_tool_use_id == null then
  if .event.type == "content_block_delta" and .event.delta.type == "text_delta" then .event.delta.text
  elif .event.type == "message_stop" then "\n"
  else empty end
elif .type == "assistant" and .parent_tool_use_id == null then
  .message.content[]? | select(.type == "tool_use") | "[tool] \(.name) \(.input | tostring | .[0:200])\n"
elif .type == "result" and .is_error then
  "[error] \(.result // .subtype)\n"
else empty end
'@
    $streamFilter = $streamFilter.Replace("`r`n", "`n").TrimEnd("`n")
    $streamFilterB64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($streamFilter))
    $teePart = if ($guestCopy -ne '') { " | tee $guestCopy" } else { '' }
    $launchCmd = "set -o pipefail; $($launchCmd -replace '^exec ', '')$teePart | jq -Rrj --unbuffered `"`$(echo $streamFilterB64 | base64 -d)`""
}
elseif ($guestCopy -ne '') {
    # In text mode claude prints nothing but the final result, so the copy is that result.
    $launchCmd = "set -o pipefail; $($launchCmd -replace '^exec ', '') | tee $guestCopy"
}

# The session's MCP policy, set before claude starts. See claude.sh; the commands must stay
# the same in both scripts.
$mcpAllowedJson = ($allowedMcpServers | ForEach-Object { "{`"serverName`": `"$_`"}" }) -join ', '
if ($allowedMcpServers.Count -gt 0) { Write-Host "MCP servers allowed: $($allowedMcpServers -join ' ')" }
else { Write-Host 'MCP servers allowed: none (see --allow-mcp-server)' }
$mcpAllowedB64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("[$mcpAllowedJson]"))
$claudePolicy = '/etc/claude-code/managed-settings.json'
$launchCmd = "echo $mcpAllowedB64 | base64 -d | jq --slurpfile a /dev/stdin '.allowedMcpServers = `$a[0]' $claudePolicy | sudo tee $claudePolicy.new >/dev/null && sudo chmod 444 $claudePolicy.new && sudo mv -f $claudePolicy.new $claudePolicy || { echo 'claude.ps1: could not update $claudePolicy' >&2; exit 1; }; $launchCmd"

# Transcripts the run writes are newer than this; the slack covers host/guest clock drift.
$sessionSince = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - 5

# An interactive session gets a terminal (-t). A --prompt run gets none (-T) and empty
# stdin: `claude -p` otherwise waits for piped input whenever stdin is not a terminal, as
# it is under a CI or deployment agent. See claude.sh.
if ($null -ne $prompt) {
    $null | vagrant ssh -c $launchCmd -- -T `
      -R 64518:127.0.0.1:64518 `
      @extraForwards
}
else {
    vagrant ssh -c $launchCmd -- -t `
      -R 64518:127.0.0.1:64518 `
      @extraForwards
}
$status = $LASTEXITCODE

# The run ends with a "result" event, the only one with a top-level usage object. Its counts
# are converted to qwen.ps1's form (input_tokens covers all input, cached included, and
# total_tokens is input plus output), and its total_cost_usd (claude's own estimate of the
# session's cost at list price) is kept when present. A second connection pulls it out of
# the copy tee kept and deletes the copy, unless --capture-output still needs it. See claude.sh.
if ($tokenUsage) {
    $usageFile = Join-Path $startDir 'tokenusage.json'
    $usageFilter = @'
[inputs | fromjson? | select(.usage? != null)] | last // empty
| .total_cost_usd as $cost | .usage
| ((.input_tokens // 0) + (.cache_creation_input_tokens // 0) + (.cache_read_input_tokens // 0)) as $in
| {input_tokens: $in, output_tokens: (.output_tokens // 0),
   cache_read_input_tokens: (.cache_read_input_tokens // 0),
   cache_creation_input_tokens: (.cache_creation_input_tokens // 0),
   total_tokens: ($in + (.output_tokens // 0))}
| if $cost != null then . + {total_cost_usd: $cost} else . end
'@
    $usageFilter = $usageFilter.Replace("`r`n", "`n").TrimEnd("`n")
    $usageFilterB64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($usageFilter))
    $usageCleanup = if ($captureOutput) { '' } else { "; rm -f $guestCopy" }
    $usage = ($null | vagrant ssh --no-tty -c "jq -nR `"`$(echo $usageFilterB64 | base64 -d)`" $guestCopy$usageCleanup") -join "`n"
    if ($usage.Trim() -ne '') {
        # Written without a byte-order mark, which Windows PowerShell's UTF8 encoding adds.
        [IO.File]::WriteAllText($usageFile, "$usage`n", (New-Object Text.UTF8Encoding $false))
        [Console]::Error.WriteLine("Token usage saved to $usageFile")
    }
    else {
        [Console]::Error.WriteLine("claude.ps1: the run reported no token usage, so $usageFile was not written")
    }
}

# The session's transcript is looked up in the guest and its ID saved only if it exists.
# See claude.sh; the lookup must stay the same in both scripts.
if ($captureSession) {
    $sessionFile = Join-Path $startDir 'session.json'
    $guestDir = if ($startRel -eq '.') { '/home/claude/Code' } else { "/home/claude/Code/$startRel" }
    $sessionLookup = @'
enc=$(printf '%s' "$1" | sed 's/[^a-zA-Z0-9]/-/g')
dir=/home/claude/.claude/projects/$enc
if [ -n "$2" ]; then
  sudo -u claude test -f "$dir/$2.jsonl" && printf '%s\n' "$2"
else
  sudo -u claude find "$dir" -maxdepth 1 -name '*.jsonl' -newermt "@$3" -printf '%T@ %f\n' 2>/dev/null \
    | sort -n | tail -n 1 | sed 's/^[^ ]* //; s/[.]jsonl$//'
fi
'@
    $sessionLookup = $sessionLookup.Replace("`r`n", "`n").TrimEnd("`n")
    $sessionLookupB64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($sessionLookup))
    $captured = (($null | vagrant ssh --no-tty -c "bash -c `"`$(echo $sessionLookupB64 | base64 -d)`" session-lookup $(ConvertTo-ShellQuoted $guestDir) $(ConvertTo-ShellQuoted $sessionId) $sessionSince") -join '').Trim()
    if ($captured -match '^[0-9a-fA-F-]{36}$') {
        # Written without a byte-order mark, which Windows PowerShell's UTF8 encoding adds.
        [IO.File]::WriteAllText($sessionFile, "{`"session`": {`"id`": `"$captured`"}}`n", (New-Object Text.UTF8Encoding $false))
        [Console]::Error.WriteLine("Session ID $captured saved to $sessionFile")
    }
    else {
        [Console]::Error.WriteLine("claude.ps1: no session was saved by this run, so $sessionFile was not written")
    }
}

# The final output is the result claude ends the run with, without its thinking or tool
# calls: the whole copy in text mode, the closing "result" event's result from a --stream
# run. It comes back base64-encoded so that it reaches the file byte for byte, and nothing is
# saved from a run that failed. See claude.sh; the filter must stay the same in both scripts.
if ($captureOutput) {
    $outputFile = Join-Path $startDir 'output.txt'
    if ($stream) {
        $outputFilter = @'
[inputs | fromjson? | select(.type == "result")] | last // empty
| select(.is_error | not) | .result // empty | select(. != "") | . + "\n"
'@
        $outputFilter = $outputFilter.Replace("`r`n", "`n").TrimEnd("`n")
        $outputFilterB64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($outputFilter))
        $readOutput = "jq -njR `"`$(echo $outputFilterB64 | base64 -d)`" $guestCopy | base64 -w0"
    }
    else {
        $readOutput = "base64 -w0 $guestCopy"
    }
    $outputB64 = (($null | vagrant ssh --no-tty -c "$readOutput; rm -f $guestCopy") -join '').Trim()
    if ($status -eq 0 -and $outputB64 -ne '') {
        [IO.File]::WriteAllBytes($outputFile, [Convert]::FromBase64String($outputB64))
        [Console]::Error.WriteLine("Final output saved to $outputFile")
    }
    else {
        [Console]::Error.WriteLine("claude.ps1: the run produced no final output, so $outputFile was not written")
    }
}

exit $status
