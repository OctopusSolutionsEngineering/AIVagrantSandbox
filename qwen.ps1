#!/usr/bin/env pwsh

if (-not $env:VAGRANT_DOTFILE_PATH) { $env:VAGRANT_DOTFILE_PATH = Join-Path $HOME '.vagrant-dots/aivagrantsandbox' }

# Optional overrides for the model, the reasoning effort, and the Ollama server,
# applied to the settings file in the guest below. All are left alone when not
# passed, which is how the IDE calls this.
$model = ''
$reasoningEffort = ''
$thinking = ''
$parallelToolCalls = ''
$contextWindowSize = ''
$ollamaHost = ''
$enableExternalAccess = $false

# Domains the agent may reach through the guest's allowlisting proxy, from each
# --allow-domain (repeatable; a value may also be a comma-separated list). A domain also
# allows its subdomains. See agent-session in the Vagrantfile. --expose-octopus adds
# octopus.com and octopus.app (Octopus Cloud instances), for Octopus Deploy; nothing is
# allowed otherwise.
$allowDomains = @()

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

# With --prompt (or -p), qwen runs the prompt non-interactively and exits instead of
# opening an interactive session. $null means no prompt was given; '' is a given, empty one.
$prompt = $null

# --append-system-prompt TEXT adds instructions to the end of qwen's system prompt for this
# run (`qwen --append-system-prompt`), in an interactive session or a --prompt run alike.
# $null means none was given; '' is a given, empty one. See qwen.sh.
$appendSystemPrompt = $null

# --resume [SESSION] resumes an earlier conversation (`qwen --resume`). With a session ID
# it goes straight to that one; without, qwen shows its picker of the project's past
# sessions, which needs an interactive session. The value is optional, so the next
# argument is only taken as one when it does not start with "-".
$resume = $false
$resumeSession = ''

# With --stream as well, the output of a --prompt run is shown as it is generated rather
# than all at once when qwen finishes. See where $launchCmd is built below.
$stream = $false

# With --token-usage as well, the token counts of a --stream run are saved to
# tokenusage.json in the directory this script was called from.
$tokenUsage = $false

# With --capture-output, the final result of a --prompt run (the text of qwen's last reply,
# without its thinking or tool calls) is saved to output.txt in the directory this script
# was called from. See qwen.sh and the end of this script.
$captureOutput = $false

# With --capture-session, the ID of the session is saved to session.json in the directory
# this script was called from when qwen exits, as {"session": {"id": "<id>"}}, so that a
# later run can pick it up again with --resume. See qwen.sh and the end of this script.
$captureSession = $false

# With --expose-azurite, the Azurite emulator's ports on the host (10000-10002: blob, queue
# and table storage) are forwarded into the guest. Off by default, so the agent can only
# reach the host services it is given.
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

# With --expose-strata [PORT], the host's Strata port (8080, or PORT) is forwarded into the
# guest. Off by default, like Azurite's.
$exposeStrata = $false
$strataPort = 8080

# With --expose-ollama, the host's Ollama port (11434) is forwarded into the guest. Off by
# default, like Azurite's and Strata's.
$exposeOllama = $false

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
            [Console]::Error.WriteLine("qwen.ps1: ${flag}: '$p' is not a port number (1-65535)")
            exit 1
        }
        if ($flag -eq '--forward-port') { $script:forwardPorts += [int] $p }
        else { $script:forwardGuestPorts += [int] $p }
    }
}
# Services on other machines to reach from the guest, from each --forward-remote
# (repeatable; a value may also be a comma-separated list), as [GUEST_PORT:]HOST:PORT.
# Each becomes -R GUEST_PORT:HOST:PORT, so GUEST_PORT (PORT when left out) on the guest's
# loopback reaches PORT on HOST. The connection to HOST is made by ssh on the host, not
# from the guest, so it works with external access disabled. See qwen.sh.
# MCP servers qwen may start, from each --allow-mcp-server (repeatable; a value may also be
# a comma-separated list). They become mcp.allowed in the guest's root-owned
# /etc/qwen-code/settings.json, rewritten for every session. See qwen.sh.
$allowedMcpServers = @()
function Add-AllowedMcpServers([string] $value) {
    foreach ($s in $value.Split(',')) {
        $s = $s.Trim()
        if ($s -eq '') { continue }
        if ($s -cnotmatch '^[A-Za-z0-9_.*-]+$') {
            [Console]::Error.WriteLine("qwen.ps1: --allow-mcp-server: '$s' is not an MCP server name (letters, digits, '_', '.', '-' and '*')")
            exit 1
        }
        $script:allowedMcpServers += $s
    }
}

$forwardRemotes = @()
function Add-ForwardRemotes([string] $value) {
    foreach ($r in $value.Split(',')) {
        $r = $r.Trim()
        if ($r -eq '') { continue }
        if ($r -notmatch '^(([0-9]{1,5}):)?([A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?):([0-9]{1,5})$') {
            [Console]::Error.WriteLine("qwen.ps1: --forward-remote: '$r' is not [GUEST_PORT:]HOST:PORT")
            exit 1
        }
        $port = [int] $Matches[5]
        $guestPort = if ($Matches[2]) { [int] $Matches[2] } else { $port }
        $remoteHost = $Matches[3]
        foreach ($p in @($guestPort, $port)) {
            if ($p -lt 1 -or $p -gt 65535) {
                [Console]::Error.WriteLine("qwen.ps1: --forward-remote: '$p' in '$r' is not a port number (1-65535)")
                exit 1
            }
        }
        $script:forwardRemotes += "${guestPort}:${remoteHost}:${port}"
    }
}

$i = 0
while ($i -lt $args.Count) {
     $arg = [string] $args[$i]
     if ($arg -eq '--enable-external-access') {
         $enableExternalAccess = $true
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
     if ($arg -eq '--capture-session') {
         $captureSession = $true
         $i += 1
         continue
     }
     if ($arg -eq '--capture-output') {
         $captureOutput = $true
         $i += 1
         continue
     }
     if ($arg -eq '--expose-dockerhub') {
         $exposeDockerHub = $true
         $i += 1
         continue
     }
     if ($arg -eq '--expose-mcr') {
         $exposeMcr = $true
         $i += 1
         continue
     }
     if ($arg -eq '--persist-expose-dockerhub') {
         $exposeDockerHub = $true
         $persistDocker += 'dockerhub'
         $i += 1
         continue
     }
     if ($arg -eq '--persist-expose-mcr') {
         $exposeMcr = $true
         $persistDocker += 'mcr'
         $i += 1
         continue
     }
     if ($arg -eq '--expose-ghcr') {
         $exposeGhcr = $true
         $i += 1
         continue
     }
     if ($arg -eq '--persist-claude') {
         $persistDomains += @('anthropic.com', 'platform.claude.com', 'claude.ai')
         $i += 1
         continue
     }
     if ($arg -eq '--clear-persisted-exposures') {
         $clearPersisted = $true
         $i += 1
         continue
     }
     if (@('--expose-octopus', '--persist-expose-octopus') -contains $arg) {
         Add-ExposedDomains $arg @('octopus.com', 'octopus.app')
         $i += 1
         continue
     }
     if (@('--expose-github', '--persist-expose-github') -contains $arg) {
         Add-ExposedDomains $arg @('github.com', 'proxy.golang.org', 'sum.golang.org')
         $i += 1
         continue
     }
     if (@('--expose-go', '--persist-expose-go') -contains $arg) {
         Add-ExposedDomains $arg @('go.dev', 'golang.org', 'dl.google.com', 'storage.googleapis.com')
         $i += 1
         continue
     }
     if (@('--expose-nuget', '--persist-expose-nuget') -contains $arg) {
         Add-ExposedDomains $arg @('api.nuget.org')
         $i += 1
         continue
     }
     if (@('--expose-npm', '--persist-expose-npm') -contains $arg) {
         Add-ExposedDomains $arg @('registry.npmjs.org', 'registry.yarnpkg.com')
         $i += 1
         continue
     }
     if (@('--expose-maven', '--persist-expose-maven') -contains $arg) {
         Add-ExposedDomains $arg @('repo.maven.apache.org', 'repo1.maven.org', 'oss.sonatype.org', 'central.sonatype.com', 'jitpack.io')
         $i += 1
         continue
     }
     if (@('--expose-feedz', '--persist-expose-feedz') -contains $arg) {
         Add-ExposedDomains $arg @('f.feedz.io')
         $i += 1
         continue
     }
     if (@('--expose-terraform', '--persist-expose-terraform') -contains $arg) {
         Add-ExposedDomains $arg @('registry.terraform.io')
         $i += 1
         continue
     }
     if (@('--expose-pypi', '--persist-expose-pypi') -contains $arg) {
         Add-ExposedDomains $arg @('pypi.org', 'files.pythonhosted.org')
         $i += 1
         continue
     }
     if ($arg -eq '--expose-octopus-license') {
         $exposeCreds += 'octopus-license'
         $i += 1
         continue
     }
     if ($credentialGroupFlags -contains $arg) {
         $exposeCreds += $arg.ToLowerInvariant() -replace '^--expose-', '' -replace '-creds$', ''
         $i += 1
         continue
     }
     if ($arg -eq '--expose-azurite') {
         $exposeAzurite = $true
         $i += 1
         continue
     }
     if ($arg -eq '--expose-strata') {
         $exposeStrata = $true
         $next = if ($i + 1 -lt $args.Count) { [string] $args[$i + 1] } else { '' }
         if ($next -ne '' -and -not $next.StartsWith('-')) {
             if ($next -notmatch '^[0-9]{1,5}$' -or [int] $next -lt 1 -or [int] $next -gt 65535) {
                 [Console]::Error.WriteLine("qwen.ps1: --expose-strata: '$next' is not a port number (1-65535)")
                 exit 1
             }
             $strataPort = [int] $next
             $i += 2
         }
         else {
             $i += 1
         }
         continue
     }
     if ($arg -eq '--disable-parallel-tool-calls' -or $arg -eq '--enable-parallel-tool-calls') {
         $value = if ($arg -eq '--enable-parallel-tool-calls') { 'true' } else { 'false' }
         if ($parallelToolCalls -ne '' -and $parallelToolCalls -ne $value) {
             [Console]::Error.WriteLine('qwen.ps1: --disable-parallel-tool-calls and --enable-parallel-tool-calls are mutually exclusive')
             exit 1
         }
         $parallelToolCalls = $value
         $i += 1
         continue
     }
     if ($arg -eq '--expose-ollama') {
         $exposeOllama = $true
         $i += 1
         continue
     }
     if ($arg -eq '--resume' -or $arg -eq '-r') {
         $resume = $true
         $next = if ($i + 1 -lt $args.Count) { [string] $args[$i + 1] } else { '' }
         if ($next -ne '' -and -not $next.StartsWith('-')) {
             $resumeSession = $next
             $i += 2
         }
         else {
             $i += 1
         }
         continue
     }
     if ($arg -eq '--allow-mcp-server') {
         if ($i + 1 -ge $args.Count) {
             [Console]::Error.WriteLine("qwen.ps1: $arg needs a value")
             exit 1
         }
         Add-AllowedMcpServers ([string] $args[$i + 1])
         $i += 2
         continue
     }
     if ($arg -eq '--forward-remote') {
         if ($i + 1 -ge $args.Count) {
             [Console]::Error.WriteLine("qwen.ps1: $arg needs a value")
             exit 1
         }
         Add-ForwardRemotes ([string] $args[$i + 1])
         $i += 2
         continue
     }
     if ($arg -eq '--forward-port' -or $arg -eq '--forward-guest-port') {
         if ($i + 1 -ge $args.Count) {
             [Console]::Error.WriteLine("qwen.ps1: $arg needs a value")
             exit 1
         }
         Add-ForwardPorts $arg ([string] $args[$i + 1])
         $i += 2
         continue
     }
     if ($arg -eq '--model' -or $arg -eq '--reasoning-effort' -or $arg -eq '--thinking' -or $arg -eq '--ollama-host' -or $arg -eq '--context-window-size' -or $arg -eq '--prompt' -or $arg -eq '-p' -or $arg -eq '--append-system-prompt' -or $arg -eq '--allow-domain' -or $arg -eq '--allow-cidr') {
         if ($i + 1 -ge $args.Count) {
             [Console]::Error.WriteLine("qwen.ps1: $arg needs a value")
             exit 1
         }
         if ($arg -eq '--model') { $model = [string] $args[$i + 1] }
         elseif ($arg -eq '--reasoning-effort') { $reasoningEffort = [string] $args[$i + 1] }
         elseif ($arg -eq '--thinking') { $thinking = [string] $args[$i + 1] }
         elseif ($arg -eq '--context-window-size') { $contextWindowSize = [string] $args[$i + 1] }
         elseif ($arg -eq '--prompt' -or $arg -eq '-p') { $prompt = [string] $args[$i + 1] }
         elseif ($arg -eq '--append-system-prompt') { $appendSystemPrompt = [string] $args[$i + 1] }
         elseif ($arg -eq '--allow-domain') { $allowDomains += [string] $args[$i + 1] }
         elseif ($arg -eq '--allow-cidr') { $allowCidrs += [string] $args[$i + 1] }
         else { $ollamaHost = [string] $args[$i + 1] }
         $i += 2
     }
     else {
         [Console]::Error.WriteLine("qwen.ps1: unknown argument: $arg (expected --model NAME, --reasoning-effort VALUE, --thinking VALUE, --context-window-size INTEGER, --disable-parallel-tool-calls, --enable-parallel-tool-calls, --ollama-host HOST, --prompt TEXT, --append-system-prompt TEXT, --resume [SESSION], --allow-domain DOMAIN, --allow-cidr CIDR, --allow-mcp-server NAME, --forward-port PORT, --forward-guest-port PORT, --forward-remote [GUEST_PORT:]HOST:PORT, --stream, --token-usage, --capture-session, --capture-output, --expose-dockerhub, --expose-mcr, --expose-ghcr, --expose-octopus, --expose-github, --expose-go, --expose-nuget, --expose-npm, --expose-maven, --expose-feedz, --expose-terraform, --expose-pypi, --persist-expose-octopus, --persist-expose-github, --persist-expose-go, --persist-expose-nuget, --persist-expose-npm, --persist-expose-maven, --persist-expose-feedz, --persist-expose-terraform, --persist-expose-pypi, --persist-expose-dockerhub, --persist-expose-mcr, --persist-claude, --clear-persisted-exposures, --expose-octopus-creds, --expose-octopus-license, --expose-azure-creds, --expose-github-creds, --expose-github-package-creds, --expose-git-service-creds, --expose-mailtrap-creds, --expose-dockerhub-creds, --expose-irc-creds, --expose-azurite, --expose-strata [PORT], --expose-ollama, or --enable-external-access)")
         exit 1
     }
}

if ($stream -and $null -eq $prompt) {
    [Console]::Error.WriteLine('qwen.ps1: --stream only applies to a non-interactive run, so it needs --prompt')
    exit 1
}

if ($resume -and $resumeSession -eq '' -and $null -ne $prompt) {
    [Console]::Error.WriteLine("qwen.ps1: --resume without a session ID opens qwen's session picker, which a --prompt run has no terminal for; pass the session ID")
    exit 1
}

if ($tokenUsage -and -not $stream) {
    [Console]::Error.WriteLine('qwen.ps1: --token-usage reads the token counts from the event stream, so it needs --stream')
    exit 1
}

if ($captureOutput -and $null -eq $prompt) {
    [Console]::Error.WriteLine('qwen.ps1: --capture-output saves the result of a non-interactive run, so it needs --prompt')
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

# Validate thinking (the default reasoning effort written to capabilities.reasoning).
if ($thinking -ne '') {
    if (@('low', 'medium', 'high', 'xhigh') -notcontains $thinking) {
        [Console]::Error.WriteLine("qwen.ps1: --thinking must be one of: low, medium, high, xhigh")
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

# Start the VM if it is not already running. vagrant's output goes to stderr so it
# cannot mix into output captured from a --prompt run.
if (-not ((vagrant status --machine-readable 2>$null) -match ',state,running')) {
    [Console]::Error.WriteLine("qwen.ps1: the Vagrant VM is not running, running vagrant up")
    vagrant up 2>&1 | ForEach-Object { [Console]::Error.WriteLine($_) }
    if ($LASTEXITCODE -ne 0) { exit 1 }
}

Write-Host "Project Directory: $startRelQ"

# Everything after --dir is passed by the guest launcher straight through to qwen, so a
# prompt becomes `qwen -p PROMPT`, its non-interactive mode, and a resume
# `qwen --resume [SESSION]`. Quoted for the same reason as
# the start directory: the guest shell re-parses the command string.
$agentArgs = "--dir $startRelQ"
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
# A new session is given its ID up front (`qwen --session-id`); a resumed one keeps its
# own, which is looked up when the run is over. See qwen.sh.
$sessionId = ''
if ($captureSession -and -not $resume) {
    $sessionId = [guid]::NewGuid().ToString()
    $agentArgs += " --session-id $sessionId"
}
# --capture-output without --stream still needs the event stream for its closing "result"
# event, so qwen emits it without the partial messages. See qwen.sh.
if ($stream) {
    $agentArgs += ' --output-format stream-json --include-partial-messages'
}
elseif ($captureOutput) {
    $agentArgs += ' --output-format stream-json'
}

# Edited in place in the guest, where jq is installed by the provisioner. The settings
# file is the agent's, though root-owned and read-only to it (see qwen-settings-paths in
# the Vagrantfile), so the edit persists for later runs; modelProviders.openai[0]
# is the single local-Ollama entry the example settings.json in the Vagrantfile defines.
#
# Three accounts are involved and none of them can do the whole job: jq reads a file only
# the claude account can open, the redirect writes as the vagrant account that ssh landed
# on, and only root can then carry the result across, because /home/vagrant is mode 700
# and claude cannot read back what was staged there. The install flags match the ones the
# Vagrantfile uses for the same file, so the result is owned the same either way.
#
# The harden-agent-settings provisioner marks the file immutable, which stops even root's
# install from replacing it. When the flag is set it is cleared just for the install and
# put back whether or not the install worked; failing to put it back is an error, since
# the agent could then replace the file. When it is not set, nothing changes. See qwen.sh.
if ($model -ne '' -or $reasoningEffort -ne '' -or $thinking -ne '' -or $contextWindowSize -ne '' -or $parallelToolCalls -ne '' -or $ollamaHost -ne '') {
     $baseUrl =
        if ($ollamaHost -eq '' -or $ollamaHost -match '://') { $ollamaHost }
        else { "http://${ollamaHost}:11434/v1" }

     $settings = '/home/claude/.qwen/settings.json'
      # Single-quoted so that PowerShell leaves jq's $c, $p, $m, $r, $t, and $u alone.
      $filter = '(if $c == null then . else .modelProviders.openai[0].generationConfig.contextWindowSize = $c end) | (if $p == null then . else .modelProviders.openai[0].generationConfig.extra_body.parallel_tool_calls = $p end) | (if $m == "" then . else .model.name = $m | .modelProviders.openai[0].id = $m end) | (if $r == "" then . else .modelProviders.openai[0].options.reasoning_effort = $r end) | (if $u == "" then . else .security.auth.baseUrl = $u | .modelProviders.openai[0].baseUrl = $u end) | (if $t == "" then . else .modelProviders.openai[0].capabilities.reasoning |= ((. // {}) | .profile //= "openai-effort" | .efforts //= ["low", "medium", "high", "xhigh"] | .defaultEffort = $t) end)'

    # jq's --argjson needs valid JSON; null is what the filter treats as "not given".
    $contextWindowJson = if ($contextWindowSize -ne '') { $contextWindowSize } else { 'null' }
    $parallelJson = if ($parallelToolCalls -ne '') { $parallelToolCalls } else { 'null' }
    Write-Host "Updating $settings in the guest ..."
    vagrant ssh -c "sudo -u claude jq --argjson c '$contextWindowJson' --argjson p '$parallelJson' --arg m '$model' --arg r '$reasoningEffort' --arg t '$thinking' --arg u '$baseUrl' '$filter' $settings > /home/vagrant/qwen-settings.json && if sudo lsattr $settings 2>/dev/null | grep -q '^[^ ]*i'; then sudo chattr -i $settings && { sudo install -o root -g root -m 444 /home/vagrant/qwen-settings.json $settings; s=`$?; sudo chattr +i $settings || { echo 'could not make $settings immutable again' >&2; s=1; }; [ `$s = 0 ]; }; else sudo install -o root -g root -m 444 /home/vagrant/qwen-settings.json $settings; fi && rm -f /home/vagrant/qwen-settings.json"
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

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
# launcher, and takes them down again afterwards: --allow-domain starts the proxy with
# those domains allowed and points the agent at it; --allow-cidr lets those address
# ranges through the firewall; --disable-external-access refuses
# every new outbound connection except over loopback, with only root, vagrant and the
# proxy's own account exempt, and DNS answered for the allowed domains alone; containers
# the agent starts can reach each other and the guest's published ports but nothing off
# the guest, so images cannot be pulled meanwhile. SSH and the
# -R/-L forwards keep working. The launcher passes --disable-external-access unless it was
# given --enable-external-access, so external access is off by default. See qwen.sh and
# the Vagrantfile.
$sessionArgs = ''
if (-not $enableExternalAccess) {
    Write-Host 'External network access disabled for the agent (loopback, ssh and the domain proxy only)'
    $sessionArgs += ' --disable-external-access'
}
if ($exposeDockerHub) {
    if ($enableExternalAccess) {
        [Console]::Error.WriteLine("qwen.ps1: --expose-dockerhub has no effect with --enable-external-access, which already lets Docker pull from anywhere")
    }
    else {
        Write-Host 'Docker Hub reachable by the guest''s dockerd, for image pulls only'
        $sessionArgs += ' --expose-dockerhub'
    }
}
if ($exposeMcr) {
    if ($enableExternalAccess) {
        [Console]::Error.WriteLine("qwen.ps1: --expose-mcr has no effect with --enable-external-access, which already lets Docker pull from anywhere")
    }
    else {
        Write-Host 'Microsoft Container Registry reachable by the guest''s dockerd, for image pulls only'
        $sessionArgs += ' --expose-mcr'
    }
}
if ($exposeGhcr) {
    if ($enableExternalAccess) {
        [Console]::Error.WriteLine("qwen.ps1: --expose-ghcr has no effect with --enable-external-access, which already lets Docker pull from anywhere")
    }
    else {
        Write-Host 'GitHub Container Registry reachable by the guest''s dockerd'
        [Console]::Error.WriteLine("qwen.ps1: WARNING: --expose-ghcr is not pull-only. GHCR accepts pushes, and the guest cannot tell them apart from pulls, so the agent can push packages (and with them, data) using any token with write:packages, including one supplied in a prompt. GH_TOKEN itself is checked to be read:packages only.")
        $sessionArgs += ' --expose-ghcr'
    }
}
if ($allowCidrs.Count -gt 0) {
    if ($enableExternalAccess) {
        [Console]::Error.WriteLine("qwen.ps1: --allow-cidr has no effect with --enable-external-access, which already leaves the network open")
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
    [Console]::Error.WriteLine("qwen.ps1: --expose-github-creds and --expose-github-package-creds are mutually exclusive")
    exit 2
}
if ($exposeCreds.Count -gt 0) {
    Write-Host "Credential groups forwarded to the agent: $($exposeCreds -join ' ')"
    foreach ($group in $exposeCreds) {
        $sessionArgs += ' --expose-creds ' + (ConvertTo-ShellQuoted $group)
    }
}
$launchCmd = "exec sudo /usr/local/sbin/agent-session$sessionArgs -- qwen-agent $agentArgs"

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
}
# --capture-output without --stream shows what text mode would: the main agent's text, a
# whole message at a time, and the error a failed run ends with. See qwen.sh; the filter
# must stay the same in both scripts.
elseif ($captureOutput) {
    $streamFilter = @'
fromjson? |
if .type == "assistant" and .parent_tool_use_id == null then
  [.message.content[]? | select(.type == "text") | .text] | join("") | select(. != "") | . + "\n"
elif .type == "result" and .is_error then
  "[error] \(.error.message)\n"
else empty end
'@
    $streamFilter = $streamFilter.Replace("`r`n", "`n").TrimEnd("`n")
    $streamFilterB64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($streamFilter))
}
if ($stream -or $captureOutput) {
    # With --token-usage or --capture-output, tee keeps a copy of the raw events in the
    # guest, out of the agent account's reach, to be read back after the session. See qwen.sh.
    $teePart = ''
    if ($tokenUsage -or $captureOutput) {
        $rawEvents = "/home/vagrant/qwen-events-$([guid]::NewGuid().ToString('N')).jsonl"
        $teePart = " | tee $rawEvents"
    }
    $launchCmd = "set -o pipefail; $($launchCmd -replace '^exec ', '')$teePart | jq -Rrj --unbuffered `"`$(echo $streamFilterB64 | base64 -d)`""
}

# Port forwards for the session. -R makes a service on the host reachable from the guest's
# loopback; -L does the reverse. The ports are:
#   10000-10002  Azurite (blob, queue and table storage), only with --expose-azurite
#   8080         Strata (or the PORT given), only with --expose-strata
#   11434        Ollama, only with --expose-ollama
#   --forward-port ports, forwarded -R to the same port (e.g. 64342 for the IDE's MCP server)
#   8083         forwarded -L, so the host can reach Octopus running in the guest
# Ports forwarded on request: host ports (-R) from --expose-azurite (Azurite's),
# --expose-strata (Strata's), --expose-ollama (Ollama's) and --forward-port, guest ports (-L) from --forward-guest-port. A port that is already
# forwarded in the same direction is skipped, since ssh would only warn that the second
# forward failed. An empty array splats to no arguments.
if ($exposeAzurite) { $forwardPorts += @(10000, 10001, 10002) }
if ($exposeStrata) { $forwardPorts += @($strataPort) }
if ($exposeOllama) { $forwardPorts += @(11434) }
$extraForwards = @()
$seenPorts = @()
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
        [Console]::Error.WriteLine("qwen.ps1: guest port $port is already forwarded, skipping --forward-remote $remote")
        continue
    }
    $seenPorts += $port
    Write-Host "Guest port $port forwarded to $($remote.Substring($remote.IndexOf(':') + 1)) (connected from the host)"
    $extraForwards += @('-R', $remote)
}
$seenPorts = @(8083)
$shownPorts = @()
foreach ($port in $forwardGuestPorts) {
    if ($seenPorts -contains $port) { continue }
    $seenPorts += $port
    $shownPorts += $port
    $extraForwards += @('-L', "127.0.0.1:${port}:127.0.0.1:${port}")
}
if ($shownPorts.Count -gt 0) { Write-Host "Guest ports forwarded to the host: $($shownPorts -join ' ')" }

# The session's MCP policy, written before qwen starts. See qwen.sh; the commands must stay
# the same in both scripts.
$mcpAllowedJson = ($allowedMcpServers | ForEach-Object { "`"$_`"" }) -join ', '
if ($allowedMcpServers.Count -gt 0) { Write-Host "MCP servers allowed: $($allowedMcpServers -join ' ')" }
else { Write-Host 'MCP servers allowed: none (see --allow-mcp-server)' }
# With no server allowed, mcp.excluded ["*"] also denies them all. See qwen.sh.
$mcpDenyAll = if ($allowedMcpServers.Count -gt 0) { '' } else { ",`n    `"excluded`": [`"*`"]" }
# permissions.deny must match the Vagrantfile's, which is empty: the agent may run git.
$qwenPolicyJson = "{`n  `"permissions`": {`n    `"deny`": []`n  },`n  `"mcp`": {`n    `"allowed`": [$mcpAllowedJson]$mcpDenyAll`n  }`n}`n"
$qwenPolicyB64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($qwenPolicyJson))
$qwenPolicy = '/etc/qwen-code/settings.json'
$launchCmd = "sudo install -d -o root -g root -m 755 /etc/qwen-code && echo $qwenPolicyB64 | base64 -d | sudo tee $qwenPolicy.new >/dev/null && sudo chmod 444 $qwenPolicy.new && sudo mv -f $qwenPolicy.new $qwenPolicy || { echo 'qwen.ps1: could not write $qwenPolicy' >&2; exit 1; }; $launchCmd"

# Transcripts the run writes are newer than this; the slack covers host/guest clock drift.
$sessionSince = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - 5

vagrant ssh -c $launchCmd -- -t `
  -L 127.0.0.1:8083:127.0.0.1:8083 `
  @extraForwards
$status = $LASTEXITCODE

# The run ends with a "result" event, the only one with a top-level usage object. A second
# connection pulls it out of the copy tee kept and deletes the copy, unless --capture-output
# still needs it. See qwen.sh.
if ($tokenUsage) {
    $usageFile = Join-Path $startDir 'tokenusage.json'
    $usageCleanup = if ($captureOutput) { '' } else { "; rm -f $rawEvents" }
    $usage = (vagrant ssh --no-tty -c "jq -nR '[inputs | fromjson? | .usage? // empty] | last // empty' $rawEvents$usageCleanup") -join "`n"
    if ($usage.Trim() -ne '') {
        # Written without a byte-order mark, which Windows PowerShell's UTF8 encoding adds.
        [IO.File]::WriteAllText($usageFile, "$usage`n", (New-Object Text.UTF8Encoding $false))
        [Console]::Error.WriteLine("Token usage saved to $usageFile")
    }
    else {
        [Console]::Error.WriteLine("qwen.ps1: the run reported no token usage, so $usageFile was not written")
    }
}

# The final output is the closing "result" event's result: the text of qwen's last reply,
# without its thinking or tool calls. It comes back base64-encoded so that it reaches the
# file byte for byte, and nothing is saved from a run that failed. See qwen.sh; the filter
# must stay the same in both scripts.
if ($captureOutput) {
    $outputFile = Join-Path $startDir 'output.txt'
    $outputFilter = @'
[inputs | fromjson? | select(.type == "result")] | last // empty
| select(.is_error | not) | .result // empty | select(. != "") | . + "\n"
'@
    $outputFilter = $outputFilter.Replace("`r`n", "`n").TrimEnd("`n")
    $outputFilterB64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($outputFilter))
    $outputB64 = (($null | vagrant ssh --no-tty -c "jq -njR `"`$(echo $outputFilterB64 | base64 -d)`" $rawEvents | base64 -w0; rm -f $rawEvents") -join '').Trim()
    if ($status -eq 0 -and $outputB64 -ne '') {
        [IO.File]::WriteAllBytes($outputFile, [Convert]::FromBase64String($outputB64))
        [Console]::Error.WriteLine("Final output saved to $outputFile")
    }
    else {
        [Console]::Error.WriteLine("qwen.ps1: the run produced no final output, so $outputFile was not written")
    }
}

# The session's ID is looked up in the guest when qwen exits. See qwen.sh; the lookup must
# stay the same in both scripts.
if ($captureSession) {
    $sessionFile = Join-Path $startDir 'session.json'
    $sessionLookup = @'
base=/home/claude/.qwen/projects
id_re='.*/chats/[0-9a-fA-F-]{36}[.]jsonl'
if [ -n "$1" ]; then
  sudo -u claude find "$base" -mindepth 3 -maxdepth 3 -regextype posix-extended -regex "$id_re" \
    -name "$1.jsonl" -print 2>/dev/null | grep -q . && printf '%s\n' "$1"
else
  sudo -u claude find "$base" -mindepth 3 -maxdepth 3 -regextype posix-extended -regex "$id_re" \
    -newermt "@$2" -printf '%T@ %f\n' 2>/dev/null | sort -n | tail -n 1 | sed 's/^[^ ]* //; s/[.]jsonl$//'
fi
'@
    $sessionLookup = $sessionLookup.Replace("`r`n", "`n").TrimEnd("`n")
    $sessionLookupB64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($sessionLookup))
    $captured = (($null | vagrant ssh --no-tty -c "bash -c `"`$(echo $sessionLookupB64 | base64 -d)`" session-lookup $(ConvertTo-ShellQuoted $sessionId) $sessionSince") -join '').Trim()
    if ($captured -match '^[0-9a-fA-F-]{36}$') {
        # Written without a byte-order mark, which Windows PowerShell's UTF8 encoding adds.
        [IO.File]::WriteAllText($sessionFile, "{`"session`": {`"id`": `"$captured`"}}`n", (New-Object Text.UTF8Encoding $false))
        [Console]::Error.WriteLine("Session ID $captured saved to $sessionFile")
    }
    else {
        [Console]::Error.WriteLine("qwen.ps1: no session was saved by this run, so $sessionFile was not written")
    }
}

exit $status
