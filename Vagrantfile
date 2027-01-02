require "fileutils"
require "net/http"
require "shellwords"
require "tmpdir"

# vagrant-libvirt 0.12.2 still passes fog-libvirt a libvirt_ip_command option that
# fog-libvirt 0.13+ dropped, so fog prints "[fog][WARNING] Unrecognized arguments:
# libvirt_ip_command" on every command. The option is simply ignored, so the warning is
# noise. This silences fog's warning channel, which mutes any other fog warning too. The
# rescue covers hosts without vagrant-libvirt (and so without fog), such as Hyper-V ones.
begin
  require "fog/core"
  Fog::Logger[:warning] = nil
rescue LoadError
end

AGENT_USER        = "claude"
AGENT_UID         = 1001
AGENT_HOME        = "/home/#{AGENT_USER}"
AGENT_RUNTIME_DIR = "/run/user/#{AGENT_UID}"
# Put first on the PATH of the agent's rootless dockerd, and of nothing else; holds the
# busctl wrapper that lets runc work with /proc mounted hidepid=2 (see "agent-proxy").
AGENT_DOCKER_BIN_DIR = "/usr/local/lib/agent-docker"

HOST_HOME = File.expand_path("~")

# The host directory synced into the guest, and the only part of the host the agent can
# see. ~/Code is the default because that is where this project keeps its checkouts, but
# nothing depends on the name: point AGENT_CODE_DIR at another directory in the
# environment that runs `vagrant up`, and everything that mentions the host side of the
# mapping — the mount, both agent launchers, the translation table in the agent's
# CLAUDE.md — follows from here.
#
# The guest side does not move when the host side does. Guest paths are baked into the
# managed settings, the trust file and the agent's own instructions, and none of that
# should change because someone else keeps their checkouts somewhere other than ~/Code.
HOST_CODE_DIR  = File.expand_path(ENV.fetch("AGENT_CODE_DIR", "~/Code"))
GUEST_CODE_DIR = "#{AGENT_HOME}/Code"

# Vagrant would fail at mount time on its own, but it would fail talking about a path
# nobody typed. Said here, while the message can still name the variable that chose the
# directory, it is something to act on rather than a puzzle.
#
# Fatal only for the commands that are about to mount it: `vagrant halt`, `destroy` and
# `status` have no use for the directory, and refusing to run them would leave a box that
# cannot be stopped or cleaned up after the directory it synced was moved or removed.
unless File.directory?(HOST_CODE_DIR)
  message = "#{HOST_CODE_DIR} does not exist on the host. Create it, or set " \
            "AGENT_CODE_DIR to the directory holding the checkouts to sync into the guest."

  if %w[up reload provision resume].include?(ARGV.first)
    raise "AIVagrantSandbox: #{message}"
  else
    warn "AIVagrantSandbox: #{message} Continuing, since this command does not need " \
         "the synced directory."
  end
end

# The same directory written the way the user is most likely to type it. Their shorthand
# arrives in prompts verbatim, so the translation table has to cover that form too — but
# only when it differs from the absolute path, which it does not for a synced directory
# outside the host home.
HOST_CODE_SHORTHAND_NOTE =
  if HOST_CODE_DIR.start_with?("#{HOST_HOME}/")
    "The user may write that directory as `~/#{HOST_CODE_DIR.delete_prefix("#{HOST_HOME}/")}`, " \
    "which maps exactly the same way.\n"
  else
    ""
  end

# Pinned rather than resolved to "latest" at provision time, so two boxes built a month
# apart get the same shell, and so the download can be checked against a digest that is
# known before the request is made. Bump this to upgrade.
PWSH_VERSION = "7.6.4"

# The .NET SDK channel handed to dotnet-install.sh. A channel rather than an exact
# version, so a reprovision picks up the latest patch of the same major release.
DOTNET_CHANNEL = "10.0"

# nvm, the Node.js version manager, installed for the agent account and the only source of
# Node.js in the guest. Pinned to a release tag and cloned rather than run through its
# install script, which would also edit ~/.bashrc (and Ubuntu's stock .bashrc returns
# early for the non-interactive login shells the launchers start, so the line it adds
# would never run). Bump this to upgrade.
NVM_VERSION = "v0.40.3"

# The Node.js major release nvm installs and makes the agent's default. A major rather
# than "lts/*", which moves to the next major each October, so a reprovision picks up the
# latest patch of the same release; bump this to move to the next one.
NODE_MAJOR = "24"

# The Kubernetes minor release kubectl is installed from. pkgs.k8s.io publishes one apt
# repository per minor release, so apt upgrades stay within it and pick up its patches;
# bump this to move to the next one.
KUBERNETES_MINOR = "1.37"

# Pinned for the same reason as PWSH_VERSION: kind ships as a bare binary from GitHub
# releases rather than an apt repository, so the version is fixed and the download is
# checked against the sha256 published beside it. Bump this to upgrade.
KIND_VERSION = "v0.33.0"

# The Argo CD CLI, pinned and checksum-verified like kind: it is a bare binary on GitHub
# releases. The release publishes all its digests in one cli_checksums.txt. Bump to upgrade.
ARGOCD_VERSION = "v3.6.3"

# Gitea, a local Git service run by the "gitea" provisioner. Pinned and checksum-verified
# like kind: it is a bare binary from dl.gitea.com. Bump GITEA_VERSION to upgrade.
#
# It runs as its own account, not the agent's, so the agent cannot stop it, reconfigure it
# or read its database; it only reaches it over HTTP on the guest's loopback, which the
# firewall always lets through. Not 3000, Gitea's default, because that is the port a
# Node or Rails dev server started by the agent would most likely want.
GITEA_VERSION = "29.0.0"
GITEA_USER    = "gitea"
GITEA_PORT    = 3300
GITEA_URL     = "http://localhost:#{GITEA_PORT}/"
GITEA_DIR     = "/var/lib/gitea"
GITEA_ADMIN   = "gitea-admin"

# The agent's own, non-admin Gitea account, which may create repositories. The provisioner
# writes its credentials to GITEA_AGENT_ENV (root-only, like the host credentials), and
# both launchers put GITEA_AGENT_VARS into every session's environment. They are not
# behind an --expose- option: they only work against the Gitea inside this VM.
GITEA_AGENT_USER = AGENT_USER
GITEA_AGENT_ENV  = "/etc/gitea_agent.env"
GITEA_AGENT_VARS = %w[GITEA_URL GITEA_USERNAME GITEA_PASSWORD GITEA_TOKEN].freeze

# The domain-allowlisting proxy started by agent-session (see the "agent-proxy"
# provisioner). Its own account is the one thing besides root and vagrant that the
# --disable-external-access firewall lets out, so it must belong to nothing else. Both
# listeners are on the guest's loopback only. The DNS port is not 53, which
# systemd-resolved holds; while the firewall is up, DNS that would leave the guest is
# redirected to it instead.
AGENT_PROXY_USER     = "agent-proxy"
AGENT_PROXY_PORT     = 8888
AGENT_PROXY_DNS_PORT = 5300
AGENT_PROXY_URL      = "http://127.0.0.1:#{AGENT_PROXY_PORT}"

# A second tinyproxy, run as the same account, that the agent's rootless dockerd always
# sends its registry traffic through (see agent-docker-proxy in the "agent-proxy"
# provisioner). Outside a session, and in sessions with external access enabled, it lets
# everything through; with external access disabled it refuses everything.
AGENT_DOCKER_PROXY_PORT = 8889
AGENT_DOCKER_PROXY_URL  = "http://127.0.0.1:#{AGENT_DOCKER_PROXY_PORT}"

# A pull-through mirror of Docker Hub (the registry from distribution, in proxy mode),
# which is how --expose-dockerhub lets images be pulled without letting them be pushed.
# dockerd reaches Docker Hub through it and never directly: in such a session the Docker
# proxy above stays closed, and only the mirror, run as the firewall-exempt proxy
# account, goes out. A registry in proxy mode refuses pushes, so pulls are all that get
# through. dockerd is pointed at it with --registry-mirror, which applies to Docker Hub
# images alone; it falls back to Docker Hub itself when the mirror is not running, which
# is how pulls keep working outside a session. It runs only during a session with
# --expose-dockerhub (see agent-docker-proxy-config), and keeps its cache between them.
DOCKER_HUB_MIRROR_PORT = 5100
DOCKER_HUB_MIRROR_URL  = "http://127.0.0.1:#{DOCKER_HUB_MIRROR_PORT}"
DOCKER_HUB_MIRROR_DIR  = "/var/lib/agent-docker-mirror"

# The hosts --expose-mcr lets the Docker proxy reach, as tinyproxy filter patterns:
# Microsoft Container Registry (mcr.microsoft.com, e.g. mssql/server) and the regional
# endpoints it redirects blob downloads to. --registry-mirror only applies to Docker Hub,
# so MCR goes through the proxy rather than a mirror. That is still pull-only in practice:
# MCR is Microsoft's read-only public registry and takes no pushes from anyone else.
MCR_FILTER = ['^mcr[.]microsoft[.]com$', '[.]data[.]mcr[.]microsoft[.]com$'].freeze

# The hosts --expose-ghcr lets the Docker proxy reach: GitHub Container Registry (ghcr.io)
# and the host it redirects blob downloads to. Like MCR, it goes through the proxy rather
# than a mirror, because --registry-mirror only applies to Docker Hub. Unlike MCR, this is
# NOT pull-only: GHCR takes pushes from any token with write:packages, and the proxy only
# sees which host a connection is for, not whether it pulls or pushes. GH_TOKEN is checked
# to be read:packages only (see verify_gh_token_scopes), but the agent can log in with any
# other token it comes across, an attacker's own included, and push to that account.
# The launchers warn about this whenever --expose-ghcr is given.
GHCR_FILTER = ['^ghcr[.]io$', '^pkg-containers[.]githubusercontent[.]com$'].freeze

# Credentials read from the host environment and pushed into the guest as root-owned
# files under /etc, one per variable. ANTHROPIC_API_KEY is handled on its own below
# because claude-agent cannot start without it, whereas these are only wanted by some of
# the tools the agent can reach. A host that has not exported any of them, that key
# included, should still be able to bring the box up: Qwen needs none of them.
#
# GIT_SERVICE_TOKEN is the token for a mock Git service, which uses it to add new users to
# the service. The mock service is quite limited in scope; it is not a full Git host.
#
# Being in the guest is not the same as reaching the agent. The credentials are grouped
# by the service they belong to, and a launcher forwards a group only for a session that
# asked for it with --expose-creds GROUP, which the host scripts send for
# --expose-GROUP-creds (--expose-octopus-creds and so on), or --expose-octopus-license for
# the octopus-license group. A session that asks for none gets none of them.
# ANTHROPIC_API_KEY is not in any group: claude-agent always needs it.
#
# The "github" and "github-package" groups both end up as GH_TOKEN in the agent's
# environment, but they are different credentials and are mutually exclusive (the
# launchers refuse a session that asks for both):
#  - "github" (--expose-github-creds) is the host's own GH_TOKEN, passed through as it is,
#    for an agent that needs to use `gh` or the GitHub API.
#  - "github-package" (--expose-github-package-creds) is for an agent that only needs to
#    download packages from GHCR or another GitHub package feed. Its GH_TOKEN is read from
#    GH_TOKEN_PACKAGES, not GH_TOKEN, and verify_gh_token_scopes insists it is a classic PAT
#    with read:packages alone. It is kept in its own file so the two never overwrite each other.
#
# Each entry is a Struct: `name` is the variable the guest and the agent see, `source` the
# variable read from the host, and `file` where the guest keeps it. The file name is derived
# in one place so that the provisioner writing the file, the launcher sourcing it, and the
# sandbox rule denying reads of it (the /etc/*.env glob) cannot drift apart.
#
# `unless_set` makes a credential a fallback: it lists variables that, if any of them is
# forwarded to a session, keep this one out of it. The launcher decides that when the
# session starts, from what it is really forwarding, and goes through a group in order, so
# a fallback must come after the variables it names.
HostCredential = Struct.new(:name, :source, :file, :unless_set)

def host_credential(name, source: name, file: "/etc/#{name.downcase}.env", unless_set: [])
  HostCredential.new(name, source, file, unless_set).freeze
end

HOST_CREDENTIAL_GROUPS = {
  "octopus"         => [
    *%w[OCTOPUS_API_KEY OCTOPUS_URL OCTOPUS_APIKEY OCTOPUS_CLI_SERVER].map { |n| host_credential(n) },
    host_credential("OCTOPUS_CLI_API_KEY", unless_set: %w[OCTOPUS_API_KEY OCTOPUS_APIKEY]),
  ],
  "octopus-license" => %w[OCTOPUS_SERVER_BASE64_LICENSE].map { |n| host_credential(n) },
  "azure"           => %w[AZURE_STORAGE_ACCOUNT_KEY].map { |n| host_credential(n) },
  "github"          => [host_credential("GH_TOKEN")],
  "github-package"  => [
    host_credential("GITHUB_PACKAGE_READ"),
    host_credential("GH_TOKEN", source: "GH_TOKEN_PACKAGES", file: "/etc/gh_token_packages.env"),
  ],
  "git-service"     => %w[GIT_SERVICE_TOKEN].map { |n| host_credential(n) },
  "mailtrap"        => %w[MAILTRAP_USERNAME MAILTRAP_PASSWORD].map { |n| host_credential(n) },
  "dockerhub"       => %w[DOCKER_HUB_TOKEN DOCKER_HUB_USERNAME].map { |n| host_credential(n) },
  "irc"             => %w[IRC_USERNAME IRC_PASSWORD IRC_SERVER].map { |n| host_credential(n) },
}.transform_values(&:freeze).freeze

# Groups that may not be requested together, because they supply the same variable.
EXCLUSIVE_CREDENTIAL_GROUPS = %w[github github-package].freeze

OPTIONAL_HOST_CREDENTIALS = HOST_CREDENTIAL_GROUPS.values.flatten.freeze

# The github-package group's GH_TOKEN reaches the agent's environment, where `gh` picks it
# up on its own, so whatever the token can do the agent can do. It is meant only for pulling
# from ghcr.io and other package feeds, and the
# narrowest GitHub token that allows that is a classic PAT with the read:packages scope
# alone. GitHub reports a classic token's scopes in the X-OAuth-Scopes response header, so
# the token is checked against GitHub before it is pushed into the guest. Anything that
# cannot be confirmed is refused: an extra scope, a rejected token, a token with no
# X-OAuth-Scopes header (fine-grained PATs, OAuth app and GitHub App tokens, whose
# permissions the API does not report this way), and a GitHub that cannot be reached.
GH_TOKEN_ALLOWED_SCOPES = ["read:packages"].freeze

def verify_gh_token_scopes(token)
  uri = URI("https://api.github.com/user")
  request = Net::HTTP::Get.new(uri)
  request["Authorization"] = "Bearer #{token}"
  request["Accept"] = "application/vnd.github+json"
  request["User-Agent"] = "vagrant-gh-token-check"
  response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 10, read_timeout: 10) do |http|
    http.request(request)
  end
rescue StandardError => e
  raise "AIVagrantSandbox: could not reach api.github.com to check GH_TOKEN_PACKAGES's scopes " \
        "(#{e.class}: #{e.message}). Unset GH_TOKEN_PACKAGES to bring the box up without it."
else
  unless response.is_a?(Net::HTTPSuccess)
    raise "AIVagrantSandbox: GitHub rejected GH_TOKEN_PACKAGES (HTTP #{response.code}), so its scopes " \
          "cannot be checked. Replace it, or unset it to bring the box up without it."
  end

  header = response["x-oauth-scopes"]
  if header.nil?
    raise "AIVagrantSandbox: GitHub reported no scopes for GH_TOKEN_PACKAGES, so it is not a classic " \
          "personal access token and cannot be confirmed to be limited to " \
          "#{GH_TOKEN_ALLOWED_SCOPES.join(', ')}. Use a classic PAT with only that scope, or " \
          "unset GH_TOKEN_PACKAGES."
  end

  scopes = header.split(",").map(&:strip).reject(&:empty?).sort
  return if scopes == GH_TOKEN_ALLOWED_SCOPES.sort

  raise "AIVagrantSandbox: GH_TOKEN_PACKAGES has the scopes [#{scopes.join(', ')}], but only " \
        "[#{GH_TOKEN_ALLOWED_SCOPES.join(', ')}] is allowed, since the agent can use " \
        "everything the token grants. Create a classic PAT with only " \
        "#{GH_TOKEN_ALLOWED_SCOPES.join(', ')}, or unset GH_TOKEN_PACKAGES."
end

# Every agent is started the same way — check --dir, collect whichever credentials the
# host provided, then drop from root to the agent account — so the launcher is written
# once here and stamped out per agent instead of copied. Copies would drift, and the part
# most worth not getting wrong twice is the part that handles credentials.
#
# `command` is an absolute path for agents that are not on the login shell's PATH. Ubuntu's
# stock .bashrc returns before it reaches anything an installer appended, when the shell
# is not interactive, so an agent installed under ~/.npm-global is unreachable by name
# from the `bash -lc` below however the PATH was set up.
#
# `required_credentials` are sourced unconditionally and their absence is fatal;
# `optional_credentials` are [group, name, file, unless_set] entries, forwarded only when the
# launcher is given --expose-creds GROUP for their group, and then only when present and
# when none of the variables in unless_set has been forwarded.
#
# `local_credentials` are [file, [names]] entries for credentials generated inside the guest,
# forwarded in every session when the file is there and silently skipped when it is not.
#
# `fixed_env` is plain NAME=value settings, not secrets, that are always set for the agent.
# They are exported the same way as the credentials, so they are in place before the
# agent's login shell starts (a profile script that exports the same name would override them).
def agent_launcher(name:, command:, required_credentials: [], optional_credentials: [], local_credentials: [], fixed_env: {})
  required = required_credentials.map { |var, file|
    "if [ ! -r #{file} ]; then\n" \
    "  echo \"#{name}: #{var} has not been provisioned in the guest. Export it on the host,\" \\\n" \
    "    \"then run vagrant provision (or vagrant reload --provision).\" >&2\n" \
    "  exit 1\n" \
    "fi\n" \
    ". #{file}\nagent_env+=(#{var}=\"$#{var}\")\n"
  }.join

  groups = optional_credentials.map(&:first).uniq
  optional =
    if optional_credentials.empty?
      ""
    else
      entries = optional_credentials.map { |group, var, file, unless_set|
        "#{group}:#{var}:#{file}:#{unless_set.join(",")}"
      }.join(" ")
      <<~OPTIONAL
        # The optional credentials, as group:name:file:unless_set entries so this script never
        # has to re-derive one from another. Only the groups the session asked for with
        # --expose-creds are forwarded. Within those, whatever the host provided is
        # forwarded and whatever it did not is passed over, which is why the file is tested
        # rather than assumed. unless_set is a comma-separated list, usually empty, of
        # variables that keep this one from being forwarded if any of them has been.
        forwarded=" "
        for entry in #{entries}; do
          group=${entry%%:*}
          rest=${entry#*:}
          var=${rest%%:*}
          rest=${rest#*:}
          file=${rest%%:*}
          unless_set=${rest#*:}
          [[ " ${exposed_groups[*]-} " == *" $group "* ]] || continue
          [ -r "$file" ] || continue
          for other in ${unless_set//,/ }; do
            if [[ $forwarded == *" $other "* ]]; then
              continue 2
            fi
          done
          . "$file"
          agent_env+=("$var=${!var-}")
          forwarded+="$var "
        done
      OPTIONAL
    end

  local = local_credentials.map { |file, vars|
    "if [ -r #{file} ]; then\n" \
    "  . #{file}\n" +
    vars.map { |var| "  agent_env+=(#{var}=\"${#{var}-}\")\n" }.join +
    "fi\n"
  }.join

  # Joined here rather than interpolated as separate slots, so that an agent with no
  # required credentials does not get the blank line one would have left behind.
  credentials = [required, optional, local].reject(&:empty?).join("\n").chomp

  <<~LAUNCHER
    #!/bin/bash
    set -euo pipefail

    # Credentials are read here and nowhere else. Their files are root-owned and mode 600,
    # and this launcher is the last thing to run as root before the drop to the agent
    # account, so this is the only point at which they can be picked up at all.
    agent_env=(#{fixed_env.map { |var, value| Shellwords.escape("#{var}=#{value}") }.join(" ")})

    # --dir is the directory the agent should start in, given relative to the synced
    # tree. #{name.sub("-agent", "")}.sh sends the directory it was called from on the host, which is the
    # same tree under a different prefix, so the relative path is all that travels.
    # Optional: without it the agent starts at the root, which is what a bare
    # `sudo /usr/local/sbin/#{name}` in the guest still does.
    #
    # --use-proxy points the agent at the domain-allowlisting proxy, through the usual
    # *_proxy variables. agent-session passes it when the session was given domains to
    # allow. Loopback is exempt, so the forwarded host ports keep working directly.
    #
    # --expose-creds GROUP (repeatable) forwards that group's optional credentials (see
    # HOST_CREDENTIAL_GROUPS in the Vagrantfile; here: #{groups.empty? ? "none" : groups.join(", ")}).
    # Without it none of them reach the agent. An unknown group is refused rather than
    # ignored, so a typo cannot quietly start a session without the credentials it wanted.
    #
    # Anything left on the command line after these options is passed through to the
    # agent untouched.
    code_root=#{GUEST_CODE_DIR}
    target=$code_root
    rel=
    known_groups=" #{groups.join(" ")} "
    exposed_groups=()
    exclusive_groups=" #{EXCLUSIVE_CREDENTIAL_GROUPS.join(" ")} "

    while [ "$#" -gt 0 ]; do
      case $1 in
        --dir)
          if [ "$#" -lt 2 ]; then
            echo "#{name}: --dir needs a value" >&2
            exit 2
          fi
          rel=$2
          shift 2
          ;;
        --use-proxy)
          agent_env+=(
            http_proxy=#{AGENT_PROXY_URL} HTTP_PROXY=#{AGENT_PROXY_URL}
            https_proxy=#{AGENT_PROXY_URL} HTTPS_PROXY=#{AGENT_PROXY_URL}
            no_proxy=localhost,127.0.0.1,::1 NO_PROXY=localhost,127.0.0.1,::1
          )
          shift
          ;;
        --expose-creds)
          if [ "$#" -lt 2 ]; then
            echo "#{name}: --expose-creds needs a value" >&2
            exit 2
          fi
          if [[ $known_groups != *" $2 "* ]]; then
            echo "#{name}: unknown credential group '$2' (known:$known_groups)" >&2
            exit 2
          fi
          # Mutually exclusive groups supply the same variable, so asking for more than one
          # of them is refused rather than left to whichever is read last.
          if [[ $exclusive_groups == *" $2 "* ]]; then
            for other in ${exposed_groups[@]+"${exposed_groups[@]}"}; do
              if [[ $other != "$2" && $exclusive_groups == *" $other "* ]]; then
                echo "#{name}: credential groups '$other' and '$2' are mutually exclusive" >&2
                exit 2
              fi
            done
          fi
          exposed_groups+=("$2")
          shift 2
          ;;
        *)
          break
          ;;
      esac
    done

    #{credentials}

    # Validated, but never fatal: a --dir that cannot be honoured should still get you a
    # working agent at the root rather than no agent at all. The one thing worth being
    # strict about is the shape — --dir names a location inside the synced tree by
    # construction, so an absolute path or a .. component is a caller bug, and a caller
    # bug that silently starts the agent somewhere outside the tree is worth refusing.
    case $rel in
      ""|.)
        ;;
      /*)
        echo "#{name}: --dir must be relative to $code_root, ignoring '$rel'" >&2
        ;;
      ..|../*|*/..|*/../*)
        echo "#{name}: --dir must stay inside $code_root, ignoring '$rel'" >&2
        ;;
      *)
        if [ -d "$code_root/$rel" ]; then
          target=$code_root/$rel
        else
          echo "#{name}: $code_root/$rel does not exist, starting in $code_root" >&2
        fi
        ;;
    esac

    # The drop to the agent account. The credentials travel in the environment and never
    # on a command line: arguments are world-readable in /proc/PID/cmdline and ps, and
    # `sudo -u ... env NAME=value ...` also records the whole command, values included,
    # in SUDO_COMMAND, which the agent and everything it starts inherit. A process's
    # environment, by contrast, is readable only by its own account and root. setpriv
    # rather than sudo because sudo resets the environment, which would leave no way to
    # pass the values except on its command line.
    #
    # So the environment is rebuilt here by hand, as sudo would have: root's own
    # variables, SUDO_COMMAND among them, are dropped, the terminal and locale settings
    # are carried over, the account's identity is set, and then the agent's variables.
    keep=()
    for var in TERM COLORTERM LANG LANGUAGE LC_ALL LC_CTYPE TZ; do
      [ -z "${!var+set}" ] || keep+=("$var=${!var}")
    done
    while IFS= read -r var; do
      unset "$var" 2>/dev/null || true
    done < <(compgen -e)
    for assignment in "${keep[@]}" \\
        HOME=#{AGENT_HOME} USER=#{AGENT_USER} LOGNAME=#{AGENT_USER} SHELL=/bin/bash \\
        PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/snap/bin \\
        "${agent_env[@]}"; do
      export "$assignment"
    done

    # The target is handed to the inner shell as a positional argument rather than
    # spliced into its script. That script is a single-quoted string, so a path pasted
    # into it would be parsed by that shell as code.
    exec /usr/bin/setpriv --reuid=#{AGENT_USER} --regid=#{AGENT_USER} --init-groups \\
      /bin/bash -lc 'cd "$1" || exit 1; shift; exec #{command} "$@"' #{name} "$target" "$@"
  LAUNCHER
end

Vagrant.configure("2") do |config|
  # Grows the root filesystem into all of the space the disk has, before anything is
  # installed. Ubuntu's installer puts the root filesystem on an LVM volume that it gives
  # only half of the volume group, so on the bento box 30 GB of the 64 GB disk sits unused
  # and provisioning runs out of space (npm fails with ENOSPC). It runs on every `vagrant
  # up`, so a virtual disk enlarged on the host later, which also grows the partition here,
  # is picked up too. Each step changes nothing once there is no space left to claim:
  # growpart exits 1 for NOCHANGE, and lvextend runs only while the group has free extents.
  config.vm.provision "grow-root",
    type: "shell",
    run: "always",
    upload_path: "/home/vagrant/vagrant-shell",
    inline: <<-SHELL
#!/bin/bash
    set -euo pipefail

    # Grows partition $1 to the end of its disk. Leaves anything that is not a plain
    # partition (a whole disk, a LUKS mapping) alone.
    grow_partition() {
      local dev parent part status=0
      dev=$(readlink -f "$1")
      [ -f "/sys/class/block/${dev#/dev/}/partition" ] || return 0
      parent=$(basename "$(readlink -f "/sys/class/block/${dev#/dev/}/..")")
      part=$(cat "/sys/class/block/${dev#/dev/}/partition")
      command -v growpart >/dev/null || { echo "grow-root: growpart is not installed, so $dev keeps its size"; return 0; }
      growpart "/dev/$parent" "$part" || status=$?
      [ "$status" -le 1 ] || { echo "grow-root: growpart failed on /dev/$parent partition $part" >&2; return 1; }
    }

    root=$(findmnt -no SOURCE /)
    if lvs "$root" >/dev/null 2>&1; then
      vg=$(lvs --noheadings -o vg_name "$root" | tr -d '[:space:]')
      for pv in $(pvs --noheadings -o pv_name -S "vg_name=$vg"); do
        grow_partition "$pv"
        pvresize "$pv"
      done
      if [ "$(vgs --noheadings -o vg_free_count "$vg" | tr -d '[:space:]')" -gt 0 ]; then
        lvextend --resizefs -l +100%FREE "$root"
      fi
    else
      grow_partition "$root"
      case $(findmnt -no FSTYPE /) in
        ext2 | ext3 | ext4) resize2fs "$root" ;;
        xfs) xfs_growfs / ;;
        *) echo "grow-root: $(findmnt -no FSTYPE /) on / is not resized" ;;
      esac
    fi
    df -h /
  SHELL

  config.vm.box = "bento/ubuntu-24.04"

  config.vm.provider "hyperv" do |hv, override|
    override.vm.box = "boxen/ubuntu-24.04"
  end

  # The libvirt image is fetched from a Dropbox-hosted metadata file rather than Vagrant
  # Cloud. The box keeps the name that metadata gives it, bento/ubuntu-24.04, because
  # Vagrant refuses to add a box with metadata under any other name ("The box you're
  # adding has a name different from the name you requested"). The URL is only used when
  # no libvirt box of that name is installed yet.
  config.vm.provider "libvirt" do |lv, override|
    override.vm.box = "bento/ubuntu-24.04"
    override.vm.box_url = "https://www.dropbox.com/scl/fi/d4niwn337h6ozdysknunr/bento-ubuntu-24.04.json?rlkey=ygzacwgi9i73bhhqmqqaih3yj&st=q15lxfe5&dl=1"
  end

  config.vm.synced_folder ".", "/vagrant", disabled: true

  config.vm.synced_folder HOST_CODE_DIR, GUEST_CODE_DIR,
    type: "nfs",
    nfs_version: 3,
    nfs_udp: false,
    mount_options: ["actimeo=1", "nolock", "tcp", "rw", "fsc"]

  config.vm.provider "parallels" do |prl, override|
    override.vm.synced_folder HOST_CODE_DIR, GUEST_CODE_DIR,
    type: nil,
    mount_options: ["share", "rw"]
  end

  config.vm.provider "hyperv" do |hv, override|
    override.vm.synced_folder HOST_CODE_DIR, GUEST_CODE_DIR,
    type: "smb",
    mount_options: ["rw", "uid=#{AGENT_UID}", "gid=#{AGENT_UID}", "mfsymlinks"]
  end

  config.vm.provider "parallels" do |prl|
    prl.memory = 8192
    prl.cpus   = 6
    # Keep the guest clock synced to the host via Parallels Tools, so it doesn't drift
    # after the host sleeps or the VM is suspended (stale clocks break TLS and API auth).
    prl.customize ["set", :id, "--time-sync", "on"]
  end

  config.vm.provider "libvirt" do |lv|
    lv.memory = 8192
    lv.cpus   = 6
  end

  config.vm.provider "virtualbox" do |vb|
    vb.memory = 8192
    vb.cpus   = 6
  end

  config.vm.provider "hyperv" do |hv|
    hv.maxmemory = 8192
    hv.cpus   = 6
  end

  # Only Claude Code needs this key, and this file is evaluated by every vagrant command,
  # the ones qwen.sh and qwen.ps1 run included, so a missing key is reported rather than
  # raised. claude-agent refuses to start if the guest has never been given one.
  anthropic_api_key = ENV["ANTHROPIC_API_KEY"].to_s
  if anthropic_api_key.empty?
    warn "ANTHROPIC_API_KEY is not set on the host, so the guest will not receive it. " \
         "Export it before running vagrant up to use Claude Code; Qwen Code does not need it."
  end

  # Reported rather than raised, for the reason given at OPTIONAL_HOST_CREDENTIALS. Each
  # value is read once, here, so the script generated below is built from one snapshot of
  # the host environment instead of consulting it again further down.
  optional_credentials = OPTIONAL_HOST_CREDENTIALS.map do |cred|
    value = ENV[cred.source]
    if value.nil? || value.empty?
      received = cred.source == cred.name ? "it" : cred.name
      warn "#{cred.source} is not set on the host, so the guest will not receive #{received}. " \
           "Export it before running vagrant up if the agent needs it."
      nil
    else
      [cred, value]
    end
  end.compact

  # Checked only by the commands that push credentials into the guest, for the same reason
  # as the HOST_CODE_DIR check above: halt, destroy and status must keep working, and have
  # no reason to call GitHub.
  # Only the package token is checked: it is the one meant to be limited to read:packages.
  # The "github" group's GH_TOKEN is the user's own, deliberately broad.
  gh_token = optional_credentials.find { |cred, _| cred.source == "GH_TOKEN_PACKAGES" }&.last
  if gh_token && %w[up reload provision resume].include?(ARGV.first)
    verify_gh_token_scopes(gh_token)
  end

  # Quoted by Ruby rather than by hand, so that a key containing a space or a quote
  # cannot arrive in the guest as shell syntax instead of as the key. ANTHROPIC_API_KEY
  # gets the same treatment, in its own file.
  write_credentials = [["ANTHROPIC_API_KEY", anthropic_api_key, "/etc/anthropic_api_key.env"]]
    .reject { |_, value, _| value.empty? }
    .concat(optional_credentials.map { |cred, value| [cred.name, value, cred.file] })
    .map do |name, value, file|
      line = "export #{name}=#{Shellwords.escape(value)}"
      "install -o root -g root -m 600 /dev/null #{file}\n" \
      "printf '%s\\n' #{Shellwords.escape(line)} > #{file}\n"
    end.join

  # The credentials travel to the guest as a file of their own rather than inside an
  # inline provisioner script. Vagrant prints an inline script's contents in its debug
  # log (VAGRANT_LOG=debug) and leaves it behind in the guest at its upload_path, where
  # any key in it would stay. A file provisioner only logs the paths it copies. The
  # file is written on the host into a fresh mode-700 directory, itself mode 600, and is
  # removed when this vagrant command exits; the guest's copy is removed by the
  # provisioner that applies it. A vagrant process killed outright leaves the host copy
  # behind in the temp directory, still mode 600.
  credentials_dir = Dir.mktmpdir("aivagrantsandbox-credentials-")
  at_exit { FileUtils.rm_rf(credentials_dir) }
  credentials_script = File.join(credentials_dir, "credentials.sh")
  File.write(credentials_script, "#!/bin/bash\nset -euo pipefail\n#{write_credentials}", perm: 0o600)

  # A key provisioned earlier and absent from the host environment now is left in place:
  # this provisioner cannot tell a revoked key from a vagrant up run in a shell that
  # happened not to export it, and deleting one on the strength of that guess costs more
  # than keeping it. It does say so, though — a guest still running on a credential the
  # host no longer has is worth hearing about.
  stale_credentials =
    (OPTIONAL_HOST_CREDENTIALS - optional_credentials.map(&:first)).map { |cred| [cred.source, cred.file] }
  stale_credentials.unshift(["ANTHROPIC_API_KEY", "/etc/anthropic_api_key.env"]) if anthropic_api_key.empty?
  report_stale_credentials =
    stale_credentials.map do |source, file|
      "    if [ -e #{file} ]; then\n" \
      "      echo \"#{source} is unset on the host, but #{file} from an earlier provision " \
      "is still in place and will still be used; delete it in the guest to revoke it.\" >&2\n" \
      "    fi\n"
    end.join

  optional_credential_entries =
    HOST_CREDENTIAL_GROUPS.flat_map do |group, names|
      names.map { |cred| [group, cred.name, cred.file, cred.unless_set] }
    end

  # ANTHROPIC_API_KEY is deliberately absent from qwen-agent's set: Qwen has no use for
  # it, and a launcher that never forwards it is one fewer place the key can reach.
  agent_launchers = {
    "claude-agent" => agent_launcher(
      name: "claude-agent",
      command: "claude",
      required_credentials: [["ANTHROPIC_API_KEY", "/etc/anthropic_api_key.env"]],
      optional_credentials: optional_credential_entries,
      local_credentials: [[GITEA_AGENT_ENV, GITEA_AGENT_VARS]],
    ),
    "qwen-agent" => agent_launcher(
      name: "qwen-agent",
      command: "#{AGENT_HOME}/.local/bin/qwen",
      fixed_env: {
        "QWEN_TELEMETRY_ENABLED" => "false",
        "QWEN_CODE_SUPPRESS_YOLO_WARNING" => "1",
      },
      optional_credentials: optional_credential_entries,
      local_credentials: [[GITEA_AGENT_ENV, GITEA_AGENT_VARS]],
    ),
  }

  install_agent_launchers = agent_launchers.map { |launcher, body|
    "    cat > /usr/local/sbin/#{launcher} <<'LAUNCHER'\n" \
    "#{body}" \
    "LAUNCHER\n\n" \
    "    chown root:root /usr/local/sbin/#{launcher}\n" \
    "    chmod 755 /usr/local/sbin/#{launcher}\n"
  }.join("\n")

  # Runs always, like the provisioner below that applies it. /home/vagrant is mode 750
  # (set below), and the agent account is not in the vagrant group, so the copy is out of
  # its reach in the meantime.
  config.vm.provision "credentials-upload",
    type: "file",
    run: "always",
    source: credentials_script,
    destination: "/home/vagrant/credentials.upload"

  config.vm.provision "shell",
    run: "always",
    upload_path: "/home/vagrant/vagrant-shell",
    inline: <<-SHELL
#!/bin/bash
    set -euo pipefail

    # Close the way from the agent to the `vagrant` account. The box ships that account with
    # the well-known password "vagrant", the stock sshd accepts passwords, and `vagrant` has
    # passwordless sudo and is exempt from the --disable-external-access rules, so an agent
    # that ran `ssh vagrant@127.0.0.1` with the default password became root. Vagrant itself
    # only ever authenticates with a key, so none of this affects `vagrant ssh`.
    #  - lock the password, and give sshd no way to accept one (a 00- drop-in is read first,
    #    and the first value sshd sees wins, so it beats cloud-init's 50- file);
    #  - make the account's home and the sudoers grant unreadable to the agent. sshd's
    #    StrictModes already insists on a private ~/.ssh.
    passwd -l vagrant
    cat > /etc/ssh/sshd_config.d/00-no-password-auth.conf <<'SSHD'
PasswordAuthentication no
KbdInteractiveAuthentication no
SSHD
    chmod 644 /etc/ssh/sshd_config.d/00-no-password-auth.conf
    sshd -t
    systemctl reload ssh
    chmod 750 /home/vagrant
    chmod 440 /etc/sudoers.d/vagrant

    # ANTHROPIC_API_KEY and the optional host credentials: one root-owned, mode 600 file
    # each, rewritten from the host environment on every boot because this provisioner
    # runs always. They come from the script the credentials-upload provisioner copied
    # in, generated from write_credentials, which has nothing for a key the host did not
    # export. It is deleted whether or not it succeeds.
    credentials_status=0
    if [ -s /home/vagrant/credentials.upload ]; then
      bash /home/vagrant/credentials.upload || credentials_status=$?
    else
      echo "no credentials were uploaded; run the credentials-upload provisioner first" >&2
      credentials_status=1
    fi
    rm -f /home/vagrant/credentials.upload
    [ "$credentials_status" = 0 ] || exit "$credentials_status"

#{report_stale_credentials}
    # The launchers are written here too, rather than by the one-off provisioner below,
    # because each has the OPTIONAL_HOST_CREDENTIALS list baked in. Rewriting them on
    # every run means a name added to that list reaches the agents on the next
    # `vagrant provision` or `vagrant reload`, without waiting on the long install
    # script to rerun cleanly first.
#{install_agent_launchers}
    # This is a dummy environment variable used by QWEN Code when running against
    # a local Ollama server.
    #
    # This is an example ~/.qwen/settings.json file, assuming Ollama is running on 192.168.1.1:
    # {
    #   "security": {
    #     "auth": {
    #       "selectedType": "openai",
    #       "apiKey": "sk-12345-dummy-password-ollama",
    #       "baseUrl": "http://192.168.1.1:11434/v1"
    #     }
    #   },
    #   "model": {
    #     "name": "qwen3.8:27b"
    #   },
    #   "modelProviders": {
    #     "openai": [
    #       {
    #         "id": "qwen3.8:27b",
    #         "name": "Qwen (Local)",
    #         "baseUrl": "http://192.168.1.1:11434/v1",
    #         "envKey": "OLLAMA_DUMMY_KEY",
    #         "options": {
    #            "reasoning_effort": "medium"
    #         },
    #         "generationConfig": {
    #           "contextWindowSize": 128000
    #         },
    #       }
    #     ]
    #   },
    #   "$version": 4,
    #   "tools": {
    # 	  "approvalMode": "yolo"
    #   },
    #   "mcpServers": {
    # 	  "idea":  {
    # 	    "type": "sse",
    # 		"url": "http://127.0.0.1:64342/sse"
    # 	  }
    #   },
    #   "mcp": {
    #     "excluded": []
    #   }
    # }
    grep -q '^OLLAMA_DUMMY_KEY=' /etc/environment || echo 'OLLAMA_DUMMY_KEY=dummy' >> /etc/environment

    # Azure Functions storage connection string pointing at a local Azurite emulator. The
    # account key is Azurite's published well-known development key, not a secret, so this
    # lives in a world-readable profile script rather than a mode 600 credential file.
    cat > /etc/profile.d/azure-functions.sh <<'PROFILE'
export AzureWebJobsStorage='DefaultEndpointsProtocol=http;AccountName=devstoreaccount1;AccountKey=Eby8vdM02xNOcqFlqUwJPLlmEtlCDXJ1OUzFT50uSRZ6IFsuFq2UVErCz4I6tq/K1SZFPTOtr/KBHBeksoGMGw==;BlobEndpoint=http://127.0.0.1:10000/devstoreaccount1;QueueEndpoint=http://127.0.0.1:10001/devstoreaccount1;TableEndpoint=http://127.0.0.1:10002/devstoreaccount1;'
PROFILE
    chown root:root /etc/profile.d/azure-functions.sh
    chmod 644 /etc/profile.d/azure-functions.sh
  SHELL

  # Copy Claude Code's configuration if it exists. Vagrant refuses to run with a file
  # provisioner whose source is missing, and a host that only uses Qwen has no such file.
  claude_config_source = File.join(HOST_HOME, ".claude.json")
  if File.file?(claude_config_source)
    config.vm.provision "file",
      source: claude_config_source,
      destination: "/home/vagrant/claude.json.upload"
  end

  # Copy the host's QWEN settings, or the example ones from this repository if the host
  # has none, so Qwen has a model provider to start with either way. Run always, with the install in the
  # qwen-settings-paths provisioner below, so an edit to the host file reaches the
  # guest on every vagrant up, reload or provision, and on its own with
  # `vagrant provision --provision-with qwen-settings-upload,qwen-settings-paths`.
  qwen_settings_source = [
    File.join(HOST_HOME, ".qwen", "settings.json"),
    File.join(__dir__, "examples", ".qwen", "settings.json"),
  ].find { |path| File.file?(path) }
  if qwen_settings_source
    config.vm.provision "qwen-settings-upload",
      type: "file",
      run: "always",
      source: qwen_settings_source,
      destination: "/home/vagrant/qwen-settings.json.upload"
  end

  config.vm.provision "shell",
    upload_path: "/home/vagrant/vagrant-shell",
    inline: <<-SHELL
#!/bin/bash
    set -euo pipefail

    # Guarded so that `vagrant provision` can rerun this script on a box that already
    # has the account.
    id -u #{AGENT_USER} >/dev/null 2>&1 || useradd \
      --uid #{AGENT_UID} \
      --home-dir #{AGENT_HOME} \
      --shell /bin/bash \
      -M #{AGENT_USER}

    install -d -o #{AGENT_USER} -g #{AGENT_USER} -m 750 #{AGENT_HOME}

    install -d -o #{AGENT_USER} -g #{AGENT_USER} -m 755 #{AGENT_HOME}/.azure/commands

    install -d -o #{AGENT_USER} -g #{AGENT_USER} -m 755 #{AGENT_HOME}/.m2

    install -d -o #{AGENT_USER} -g #{AGENT_USER} -m 755 #{AGENT_HOME}/go #{AGENT_HOME}/go/pkg #{AGENT_HOME}/go/pkg/mod
    install -d -o #{AGENT_USER} -g #{AGENT_USER} -m 700 #{AGENT_HOME}/.cache
    install -d -o #{AGENT_USER} -g #{AGENT_USER} -m 755 #{AGENT_HOME}/.cache/go-build

    install -d -o #{AGENT_USER} -g #{AGENT_USER} -m 755 /etc/octopus #{AGENT_HOME}/.octopus

    for skel in /etc/skel/.[!.]*; do
      [ -f "$skel" ] || continue
      install -o #{AGENT_USER} -g #{AGENT_USER} -m 644 \
        "$skel" "#{AGENT_HOME}/$(basename "$skel")"
    done

    # Without an upload, any copy already in the guest is kept; if there is none, the
    # claude-trust provisioner below creates a minimal one.
    if [ -f /home/vagrant/claude.json.upload ]; then
      install -o #{AGENT_USER} -g #{AGENT_USER} -m 600 \
        /home/vagrant/claude.json.upload #{AGENT_HOME}/.claude.json
      rm -f /home/vagrant/claude.json.upload
    else
      echo "no ~/.claude.json on the host; Claude Code's configuration was not copied"
    fi

    mkdir -p /etc/claude-code
    chown root:root /etc/claude-code
    chmod 755 /etc/claude-code

    # Claude Code's own command sandbox is turned off ("enabled": false below). It gave
    # every Bash command a private network namespace and no Docker socket, so the agent
    # could not start or reach local servers it needs, such as an Octopus instance a
    # project's tests run against: a server started by one command was unreachable from
    # the next. What contains the agent is the VM itself, the unprivileged agent account,
    # and the agent-session firewall and domain proxy, which apply to every process the
    # agent account runs, sandboxed or not. Turning it off does lose the per-command
    # filesystem and credential rules below: the agent's commands now see the
    # ANTHROPIC_API_KEY in its environment, and the denyRead/denyWrite paths are limited
    # only by file permissions. The rest of the sandbox block is kept so it can be turned
    # back on by flipping "enabled".
    #
    # The sandbox's allowWrite list in the JSON below (JSON takes no comments) names
    # these directories. ~/.azure holds the Azure CLI login state. ~/.npm/_cacache is
    # npm's download cache: without write access `npx` cannot fetch a package that
    # is not already installed, and fails with EROFS. ~/.m2 is Maven's local
    # repository, and also where the Maven wrapper (mvnw) unpacks the Maven it
    # downloads: without it both fail, and every build re-downloads its dependencies.
    # ~/.dotnet is where the .NET CLI records its first-run state and installs global
    # tools, ~/.nuget/packages is NuGet's package folder, and ~/.local/share/NuGet
    # holds its HTTP and plugin caches: without them `dotnet restore` cannot run.
    # ~/go is Go's GOPATH: its pkg/mod is the module cache, which is also where Go
    # unpacks a newer toolchain that a go.mod's `go` or `toolchain` line asks for
    # (GOTOOLCHAIN=auto), so without it `go` fails to fetch modules or the toolchain.
    # ~/.cache/go-build is Go's build cache, without which `go build` cannot run.
    # ~/.octopus and /etc/octopus are the agent-owned directories created above for
    # Octopus tooling and its configuration.
    #
    # excludedCommands runs `terraform` and `tofu` outside the sandbox. On Linux the
    # sandbox's seccomp filter blocks every socket(AF_UNIX, ...) call, and both tools
    # talk to their provider plugins over a Unix socket, so inside the sandbox every
    # command that loads a provider fails with "Unrecognized remote plugin message"
    # (the plugin logs "listen unix ...: socket: operation not permitted"). Unix
    # sockets cannot be allowed by path on Linux, and sandbox.network.allowAllUnixSockets
    # would lift the block for every command, so only these two are excluded.
    cat > /etc/claude-code/managed-settings.json <<'JSON'
{
  "permissions": {
    "deny": []
  },
  "allowManagedPermissionRulesOnly": true,
  "allowManagedHooksOnly": true,
  "allowedMcpServers": [],
  "allowManagedMcpServersOnly": true,
  "disableSideloadFlags": true,
  "env": {
    "CLAUDE_CODE_SUBPROCESS_ENV_SCRUB": "0"
  },
  "sandbox": {
    "enabled": false,
    "allowUnsandboxedCommands": false,
    "excludedCommands": [
      "docker *",
      "terraform *",
      "tofu *"
    ],
    "allowManagedReadPathsOnly": true,
    "filesystem": {
      "denyRead": [
        "/etc/*.env",
        "#{AGENT_HOME}/.claude.json"
      ],
      "denyWrite": [
        "#{AGENT_HOME}/.claude.json",
        "#{AGENT_HOME}/.claude/settings*.json",
        "#{AGENT_HOME}/.claude/CLAUDE.md",
        "#{AGENT_HOME}/.agents/AGENTS.md",
        "#{GUEST_CODE_DIR}/.claude/settings*.json"
      ],
      "allowRead": [
        "#{AGENT_HOME}/.azure"
      ],
      "allowWrite": [
        "#{AGENT_HOME}/.azure",
        "#{AGENT_HOME}/.npm/_cacache",
        "#{AGENT_HOME}/.m2",
        "#{AGENT_HOME}/.dotnet",
        "#{AGENT_HOME}/.nuget",
        "#{AGENT_HOME}/.local/share/NuGet",
        "#{AGENT_HOME}/go",
        "#{AGENT_HOME}/.cache/go-build",
        "#{AGENT_HOME}/.octopus",
        "/etc/octopus"
      ]
    },
    "credentials": {
      "files": [
        { "path": "/etc/anthropic_api_key.env", "mode": "deny" },
        { "path": "/etc/github_copilot_token.env", "mode": "deny" },
        { "path": "#{AGENT_HOME}/.claude/settings.json", "mode": "deny" }
      ],
      "envVars": [
        { "name": "ANTHROPIC_API_KEY", "mode": "deny" }
      ]
    }
  }
}
JSON
    chown root:root /etc/claude-code/managed-settings.json
    chmod 444 /etc/claude-code/managed-settings.json
    # allowedMcpServers above is empty, so no MCP server the agent's own configuration
    # names can start, and allowManagedMcpServersOnly keeps user and project settings from
    # adding to it. claude.sh and claude.ps1 set it at the start of every session to the
    # servers given by --allow-mcp-server (and to an empty list again without it); this is
    # the state for a claude started any other way.

    # Qwen Code's system settings, its counterpart to managed-settings.json: merged over
    # the user's and the workspace's settings, and root-owned, so the agent cannot edit
    # it. An empty mcp.allowed lets no MCP server start, and mcp.excluded ["*"] denies
    # them all as well: qwen adds the user's and the workspace's mcp.allowed entries to the
    # list here, but an exclusion wins over any of them and cannot be taken out. qwen.sh and
    # qwen.ps1 rewrite this file at the start of every session: with the servers given by
    # --allow-mcp-server as mcp.allowed and no deny-all rule, or as it is here without them.
    # This is the state for a qwen started any other way.
    #
    # permissions.deny is empty: the agent may run git. A rule added here must use the
    # Bash(...) wrapper (Bash is qwen's name for the shell tool in rules), or it would be
    # read as the name of a tool and match nothing. Deny rules come first in qwen, ahead
    # of ask and allow, and the lists from every settings file are combined, so the
    # user's and the workspace's settings could not take one out.
    install -d -o root -g root -m 755 /etc/qwen-code
    cat > /etc/qwen-code/settings.json <<'JSON'
{
  "permissions": {
    "deny": []
  },
  "mcp": {
    "allowed": [],
    "excluded": ["*"]
  }
}
JSON
    chown root:root /etc/qwen-code/settings.json
    chmod 444 /etc/qwen-code/settings.json

    # The harden-agent-settings provisioner marks these files immutable, which denies
    # the rewrites, chown and chmod below even to root, so a rerun clears it first.
    chattr -i #{AGENT_HOME}/.claude/settings.json #{AGENT_HOME}/.claude/CLAUDE.md \\
      #{AGENT_HOME}/.agents/AGENTS.md #{AGENT_HOME}/.qwen/settings.json 2>/dev/null || true

    mkdir -p #{AGENT_HOME}/.claude
    cat > #{AGENT_HOME}/.claude/settings.json <<'JSON'
{
  "skipDangerousModePermissionPrompt": true,
  "acceptEdits": true,
  "permissions": {
    "defaultMode": "bypassPermissions"
  },
  "sandbox": {
    "autoAllowBashIfSandboxed": true
  },
  "extraKnownMarketplaces": {
    "dotnet-agent-skills": {
      "source": { "source": "github", "repo": "dotnet/skills" }
    }
  },
  "enabledPlugins": {
    "dotnet-test@dotnet-agent-skills": true
  }
}
JSON

    cat > #{AGENT_HOME}/.claude/CLAUDE.md <<'MARKDOWN'
# Filesystem paths in this sandbox

You are running inside a Vagrant guest VM. The user, their IDE, and their
terminal are on the *host* machine. The host directory `#{HOST_CODE_DIR}` is
synced to `#{GUEST_CODE_DIR}` in this guest — same files, different prefix.

Any path that reaches you from the host side uses the host prefix and is NOT
valid here. This includes:

- the path of the file currently open in the user's IDE
- paths in IDE diagnostics, selections, or attached editor context
- paths the user types or pastes, and paths in output copied from the host

## Translate before every tool call

Rewrite the prefix, keep the rest of the path unchanged:

| Host path | Guest path to use |
| --- | --- |
| `#{HOST_CODE_DIR}/<rest>` | `#{GUEST_CODE_DIR}/<rest>` |
| any other host path, `#{HOST_HOME}` included | not available in this sandbox |

#{HOST_CODE_SHORTHAND_NOTE}
For example, if the IDE reports the open file as
`#{HOST_CODE_DIR}/MyProject/src/main.ts`, read and edit
`#{GUEST_CODE_DIR}/MyProject/src/main.ts`.

Only `#{HOST_CODE_DIR}` is synced. If a host path falls outside it, do not invent a guest
equivalent and do not create the directory to make the path resolve — say the
file is not mounted into the sandbox and ask the user how to proceed.

## Exception: JetBrains IDE tools (`mcp__idea__*`)

These MCP tools address the user's IDE, not the sandbox filesystem, and the IDE
works in host paths. Their path arguments — `projectPath`, `filePath`, and the
like — take the **host** prefix, which inverts the rule above:

- `projectPath` for a project inside the synced tree: `#{HOST_CODE_DIR}/<project>`.
- If you are about to hand an `#{GUEST_CODE_DIR}/...` path to an IDE MCP
  argument, you are on the wrong side of the mapping — rewrite it to the host
  prefix first.

If such a call fails with "`projectPath` ... doesn't correspond to any open
project", the error includes the IDE's currently open projects — retry with one
of those paths rather than the one you just passed.

## Translating back

Use guest paths for every filesystem tool call — the JetBrains IDE tools above
are the exception — and when you quote a path in your answer.
The exception is when you are telling the user which file to open on the host
(so their IDE can resolve it) — give the `#{HOST_CODE_DIR}/...` form there, and say
which side of the mapping the path belongs to.

The synced folder is mounted read-write, so edits you make under
`#{GUEST_CODE_DIR}` appear on the host immediately. These are the user's real
working files, not a throwaway copy — treat them accordingly.

# The account you are running as

You are the `#{AGENT_USER}` user. It is unprivileged on purpose: it has no sudo, no
password, and no membership of the `sudo`, `docker`, `lxd` or `adm` groups. The
`vagrant` account, and its home directory, are not yours to read or write.

So: install nothing system-wide. `apt-get`, `npm install -g` and anything else
needing root will fail, and that is the configuration working, not a problem to
route around. Use a venv, `npm install` into the project, or the rootless Docker
daemon already running for you (`DOCKER_HOST` is set in your environment). If a
task genuinely needs root in this VM, say so and ask the user to run it from the
host with `vagrant ssh`.

# Git: use it freely, but do not install hooks

You may run any git command, including `git add`, `git commit`, `git push`,
`git rebase`, `git reset` and `git merge`. The synced tree holds the user's real
repositories, so treat their history with care: prefer working on a branch,
and do not force-push or discard uncommitted work unless asked to.

A Gitea server runs in this VM at #{GITEA_URL}, for remotes you can push to
without leaving the sandbox. You have an account there, which can create
repositories; its credentials are in your environment as `GITEA_URL`,
`GITEA_USERNAME`, `GITEA_PASSWORD` and `GITEA_TOKEN`. Use the token for the API
(`Authorization: token $GITEA_TOKEN`, e.g. `POST ${GITEA_URL}api/v1/user/repos`)
and for git over HTTP
(`http://$GITEA_USERNAME:$GITEA_TOKEN@localhost:#{GITEA_PORT}/OWNER/REPO.git`).
Do not write the token into a repository's tracked files.

If your harness's permissions refuse a git command, do not work around it with
another spelling; ask the user instead.

- Do not create or modify git hooks. Never write under any `.git/hooks`
  directory, set `core.hooksPath`, or otherwise arrange for code to run on a git
  action. A hook you plant here runs later on the user's host, outside this
  sandbox.
- Do not edit other code that runs outside the sandbox on the user's behalf —
  CI/CD workflow files, `.github/` actions, IDE run configurations, or `.envrc`
  files — unless the user has asked you to change that specific file.

If a task seems to require a hook, stop and ask the user to do it themselves
rather than working around this.
MARKDOWN

    # Agents that read AGENTS.md rather than CLAUDE.md get the same briefing. The
    # copy is taken here, immediately after the heredoc, so the two files cannot
    # drift: both are rewritten from the same source on every provision.
    mkdir -p #{AGENT_HOME}/.agents
    cp #{AGENT_HOME}/.claude/CLAUDE.md #{AGENT_HOME}/.agents/AGENTS.md

    chown -R #{AGENT_USER}:#{AGENT_USER} #{AGENT_HOME}/.claude #{AGENT_HOME}/.agents
    chown root:root #{AGENT_HOME}/.claude/settings.json #{AGENT_HOME}/.claude/CLAUDE.md #{AGENT_HOME}/.agents/AGENTS.md
    chmod 444 #{AGENT_HOME}/.claude/settings.json
    chmod 444 #{AGENT_HOME}/.claude/CLAUDE.md
    chmod 444 #{AGENT_HOME}/.agents/AGENTS.md

    touch /home/.mcp.json
    chown root:root /home/.mcp.json
    chmod 444 /home/.mcp.json

    export DEBIAN_FRONTEND=noninteractive
    export NEEDRESTART_MODE=a
    echo 'debconf debconf/frontend select Noninteractive' | sudo debconf-set-selections

    apt-get update -y
    apt-get upgrade -y
    apt-get install -y \
      auditd \
      binfmt-support \
      build-essential \
      curl \
      dbus-user-session \
      fuse-overlayfs \
      git \
      jq \
      python3 \
      python3-pip \
      python3-venv \
      python3-winrm \
      qemu-user-static \
      ruby-full \
      screen \
      slirp4netns \
      uidmap \
      unzip \
      ufw \
      btop \
      bubblewrap \
      socat \
      golang \
      default-jdk \
      maven \
      groovy \
      ca-certificates \
      gnupg \
      lsb-release

    # Download the installer bundle
    ARCH=$(uname -m)

    if [ "$ARCH" = "x86_64" ]; then
        curl "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" -o "awscliv2.zip"
    elif [ "$ARCH" = "aarch64" ]; then
        curl "https://awscli.amazonaws.com/awscli-exe-linux-aarch64.zip" -o "awscliv2.zip"
    fi
    unzip -q awscliv2.zip
    ./aws/install --update
    rm -rf awscliv2.zip aws/

    # Add Azure CLI repository
    mkdir -p /etc/apt/keyrings
    curl -fsSL https://packages.microsoft.com/keys/microsoft.asc | gpg --batch --yes --dearmor -o /etc/apt/keyrings/microsoft.gpg
    chmod go+r /etc/apt/keyrings/microsoft.gpg
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/microsoft.gpg] https://packages.microsoft.com/repos/azure-cli $(lsb_release -cs) main" > /etc/apt/sources.list.d/azure-cli.list

    apt-get update -y
    apt-get install -y azure-cli

    # Terraform and OpenTofu, both from their vendors' apt repositories, which publish
    # amd64 and arm64 packages. The binaries are `terraform` and `tofu`, so they coexist.
    curl -fsSL https://apt.releases.hashicorp.com/gpg | gpg --batch --yes --dearmor -o /etc/apt/keyrings/hashicorp.gpg
    chmod go+r /etc/apt/keyrings/hashicorp.gpg
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/hashicorp.gpg] https://apt.releases.hashicorp.com $(lsb_release -cs) main" > /etc/apt/sources.list.d/hashicorp.list

    curl -fsSL https://get.opentofu.org/opentofu.gpg -o /etc/apt/keyrings/opentofu.gpg
    curl -fsSL https://packages.opentofu.org/opentofu/tofu/gpgkey | gpg --batch --yes --dearmor -o /etc/apt/keyrings/opentofu-repo.gpg
    chmod go+r /etc/apt/keyrings/opentofu.gpg /etc/apt/keyrings/opentofu-repo.gpg
    echo "deb [signed-by=/etc/apt/keyrings/opentofu.gpg,/etc/apt/keyrings/opentofu-repo.gpg] https://packages.opentofu.org/opentofu/tofu/any/ any main" > /etc/apt/sources.list.d/opentofu.list

    # GitHub CLI, from GitHub's apt repository, which also publishes amd64 and arm64.
    curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg -o /etc/apt/keyrings/githubcli-archive-keyring.gpg
    chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" > /etc/apt/sources.list.d/github-cli.list

    # kubectl, from the Kubernetes project's apt repository for KUBERNETES_MINOR.
    curl -fsSL "https://pkgs.k8s.io/core:/stable:/v#{KUBERNETES_MINOR}/deb/Release.key" | gpg --batch --yes --dearmor -o /etc/apt/keyrings/kubernetes.gpg
    chmod go+r /etc/apt/keyrings/kubernetes.gpg
    echo "deb [signed-by=/etc/apt/keyrings/kubernetes.gpg] https://pkgs.k8s.io/core:/stable:/v#{KUBERNETES_MINOR}/deb/ /" > /etc/apt/sources.list.d/kubernetes.list

    # Helm, from the Helm project's apt repository, which also publishes amd64 and arm64.
    curl -fsSL https://packages.buildkite.com/helm-linux/helm-debian/gpgkey | gpg --batch --yes --dearmor -o /etc/apt/keyrings/helm.gpg
    chmod go+r /etc/apt/keyrings/helm.gpg
    echo "deb [signed-by=/etc/apt/keyrings/helm.gpg] https://packages.buildkite.com/helm-linux/helm-debian/any/ any main" > /etc/apt/sources.list.d/helm.list

    apt-get update -y
    apt-get install -y terraform tofu gh kubectl helm

    # Octopus CLI, from Octopus Deploy's install script, which picks the amd64 or arm64
    # release and installs the `octopus` binary to /usr/local/bin. Run as root, so it
    # never stops to ask for sudo.
    curl -fsSL https://github.com/OctopusDeploy/cli/raw/main/scripts/install.sh | bash

    # The install script leaves the binary owned by the agent account, which makes a
    # system-wide tool writable by the agent. Reclaim it for root so the agent cannot
    # replace it with code that a privileged caller might later run.
    chown root:root /usr/local/bin/octopus
    chmod 755 /usr/local/bin/octopus

    # .NET SDK, from Microsoft's dotnet-install script rather than an apt repository:
    # packages.microsoft.com publishes the SDK for amd64 only, and Ubuntu's own feed
    # lags behind the current LTS, whereas the script fetches the matching build for
    # either instruction set. Installed under /usr/share/dotnet and linked onto PATH.
    curl -fsSL https://dot.net/v1/dotnet-install.sh -o /tmp/dotnet-install.sh
    bash /tmp/dotnet-install.sh --channel #{DOTNET_CHANNEL} --install-dir /usr/share/dotnet
    rm -f /tmp/dotnet-install.sh
    ln -sf /usr/share/dotnet/dotnet /usr/bin/dotnet

    install -m 0755 -d /etc/apt/keyrings
    curl -fsSL https://download.docker.com/linux/ubuntu/gpg \
      | dd of=/etc/apt/keyrings/docker.asc
    chmod a+r /etc/apt/keyrings/docker.asc
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
      > /etc/apt/sources.list.d/docker.list
    apt-get update -y
    apt-get install -y docker-ce docker-ce-cli containerd.io docker-ce-rootless-extras

    # AWS Emulator, from AWS's Debian package for the guest's instruction set. It installs
    # to /opt/aws-emulator and puts `aws-emulator` on PATH; it serves HTTPS on
    # 127.0.0.1:9297 once started. AWS only publishes "latest" of the LTS line, so this is
    # not pinned. Telemetry is on by default upstream, so it is switched off for every
    # login shell here.
    curl -fsSLo /tmp/aws-emulator.deb "https://downloads.aws.com/aws-emulator/packages/aws-emulator/LTS/latest/aws-emulator_$(dpkg --print-architecture).deb"
    apt-get install -y /tmp/aws-emulator.deb
    rm -f /tmp/aws-emulator.deb
    echo 'export EMULATOR_TELEMETRY=off' > /etc/profile.d/aws-emulator.sh
    chown root:root /etc/profile.d/aws-emulator.sh
    chmod 644 /etc/profile.d/aws-emulator.sh

    # Argo CD CLI, for the guest's instruction set, verified against the release's
    # published digests (only the line for the file actually downloaded is checked).
    ARGOCD_ARCH=$(dpkg --print-architecture)
    mkdir -p /tmp/argocd-download
    curl -fsSL -o /tmp/argocd-download/argocd-linux-${ARGOCD_ARCH} "https://github.com/argoproj/argo-cd/releases/download/#{ARGOCD_VERSION}/argocd-linux-${ARGOCD_ARCH}"
    curl -fsSL -o /tmp/argocd-download/cli_checksums.txt "https://github.com/argoproj/argo-cd/releases/download/#{ARGOCD_VERSION}/cli_checksums.txt"
    (cd /tmp/argocd-download && grep " argocd-linux-${ARGOCD_ARCH}\\$" cli_checksums.txt | sha256sum -c -)
    install -m 0755 /tmp/argocd-download/argocd-linux-${ARGOCD_ARCH} /usr/local/bin/argocd
    rm -rf /tmp/argocd-download

    # kind, for local Kubernetes clusters running on the rootless Docker set up below.
    # Fetched for the guest's own instruction set and verified against the published digest.
    KIND_ARCH=$(dpkg --print-architecture)
    mkdir -p /tmp/kind-download
    curl -fsSL -o /tmp/kind-download/kind-linux-${KIND_ARCH} "https://github.com/kubernetes-sigs/kind/releases/download/#{KIND_VERSION}/kind-linux-${KIND_ARCH}"
    curl -fsSL -o /tmp/kind-download/kind.sha256sum "https://github.com/kubernetes-sigs/kind/releases/download/#{KIND_VERSION}/kind-linux-${KIND_ARCH}.sha256sum"
    (cd /tmp/kind-download && sha256sum -c kind.sha256sum)
    install -m 0755 /tmp/kind-download/kind-linux-${KIND_ARCH} /usr/local/bin/kind
    rm -rf /tmp/kind-download

    systemctl disable --now docker.service docker.socket containerd.service || true
    systemctl mask docker.service docker.socket
    rm -f /run/docker.sock

    grep -q "^#{AGENT_USER}:" /etc/subuid || usermod --add-subuids 165536-231071 #{AGENT_USER}
    grep -q "^#{AGENT_USER}:" /etc/subgid || usermod --add-subgids 165536-231071 #{AGENT_USER}

    loginctl enable-linger #{AGENT_USER}
    for _ in $(seq 1 30); do [ -d #{AGENT_RUNTIME_DIR} ] && break; sleep 1; done
    [ -d #{AGENT_RUNTIME_DIR} ] || { echo "XDG_RUNTIME_DIR for #{AGENT_USER} never appeared"; exit 1; }

    sudo -u #{AGENT_USER} -H env \
      XDG_RUNTIME_DIR=#{AGENT_RUNTIME_DIR} \
      DBUS_SESSION_BUS_ADDRESS=unix:path=#{AGENT_RUNTIME_DIR}/bus \
      PATH=/usr/bin:/usr/sbin:/bin:/sbin \
      dockerd-rootless-setuptool.sh install
    sudo -u #{AGENT_USER} -H env \
      XDG_RUNTIME_DIR=#{AGENT_RUNTIME_DIR} \
      DBUS_SESSION_BUS_ADDRESS=unix:path=#{AGENT_RUNTIME_DIR}/bus \
      systemctl --user enable --now docker

    cat > /etc/profile.d/docker-rootless.sh <<'PROFILE'
if [ "$(id -u)" = "#{AGENT_UID}" ]; then
  export XDG_RUNTIME_DIR=#{AGENT_RUNTIME_DIR}
  export DOCKER_HOST=unix://#{AGENT_RUNTIME_DIR}/docker.sock
fi
PROFILE
    chown root:root /etc/profile.d/docker-rootless.sh
    chmod 644 /etc/profile.d/docker-rootless.sh

    # Node.js comes from nvm alone. nvm lives in the agent's own ~/.nvm, so the agent can
    # install and switch Node.js versions without root. A reprovision moves an existing
    # checkout to NVM_VERSION rather than cloning again. The inner shell runs without
    # `set -e`, which nvm.sh is not written for, so each step that must succeed says so.
    sudo -u #{AGENT_USER} -H bash <<'NVM'
export NVM_DIR="$HOME/.nvm"
if [ -d "$NVM_DIR/.git" ]; then
  git -C "$NVM_DIR" fetch --quiet --tags origin || exit 1
else
  git clone --quiet https://github.com/nvm-sh/nvm.git "$NVM_DIR" || exit 1
fi
git -C "$NVM_DIR" -c advice.detachedHead=false checkout --quiet "#{NVM_VERSION}" || exit 1
. "$NVM_DIR/nvm.sh" || exit 1
nvm install "#{NODE_MAJOR}" || exit 1
nvm alias default "#{NODE_MAJOR}" || exit 1
node --version | grep -q "^v#{NODE_MAJOR}[.]" \
  || { echo "expected Node.js #{NODE_MAJOR}, got $(node --version)" >&2; exit 1; }
NVM

    # Login shells, which is what the agent launchers start, load nvm and so get its
    # default Node.js on PATH. Only for the agent account: nothing else has a ~/.nvm.
    cat > /etc/profile.d/nvm.sh <<'PROFILE'
if [ "$(id -u)" = "#{AGENT_UID}" ] && [ -s "$HOME/.nvm/nvm.sh" ]; then
  export NVM_DIR="$HOME/.nvm"
  . "$NVM_DIR/nvm.sh"
  [ -s "$NVM_DIR/bash_completion" ] && [ -n "$BASH_VERSION" ] && . "$NVM_DIR/bash_completion"
fi
PROFILE
    chown root:root /etc/profile.d/nvm.sh
    chmod 644 /etc/profile.d/nvm.sh

    # Claude Code is installed into the agent's default nvm Node.js, which is where the
    # launcher's login shell finds `claude`. Global packages are per Node.js version under
    # nvm, so moving the default to another version needs Claude Code installed there too.
    sudo -u #{AGENT_USER} -H bash -lc 'npm install -g @anthropic-ai/claude-code'

    # Plugins. The marketplace and the enabled flag are declared in the root-owned
    # settings.json above, so the agent cannot switch them off; these commands only
    # clone the marketplace and fetch the plugin into ~/.claude/plugins ahead of time.
    # The CLI rewrites settings.json by replacing the file, which would leave it owned
    # by the agent, so ownership and mode are put back afterwards. The immutable flag
    # would make that replacement fail, so it is cleared here too.
    chattr -i #{AGENT_HOME}/.claude/settings.json 2>/dev/null || true
    ( cd #{AGENT_HOME} &&
      sudo -u #{AGENT_USER} -H bash -lc 'claude plugin marketplace add dotnet/skills' &&
      sudo -u #{AGENT_USER} -H bash -lc 'claude plugin install dotnet-test@dotnet-agent-skills' )
    chown root:root #{AGENT_HOME}/.claude/settings.json
    chmod 444 #{AGENT_HOME}/.claude/settings.json

    # Qwen Code is optional: a failed download or install should not abort provisioning.
    curl -fsSL https://qwen-code-assets.oss-cn-hangzhou.aliyuncs.com/installation/install-qwen-standalone.sh | sudo -u claude bash \
      || echo "WARNING: Qwen Code installation failed; continuing without it" >&2

    # The same dotnet-test plugin that Claude Code gets above, which Qwen converts to one
    # of its own extensions in ~/.qwen/extensions. Installing an extension that is already
    # there is an error, so a rerun updates it instead. Optional, like Qwen itself.
    if [ -x #{AGENT_HOME}/.local/bin/qwen ]; then
      if [ -d #{AGENT_HOME}/.qwen/extensions/dotnet-test ]; then
        qwen_extension_args="update dotnet-test"
      else
        qwen_extension_args="install dotnet/skills:dotnet-test --consent"
      fi
      ( cd #{AGENT_HOME} &&
        sudo -u #{AGENT_USER} -H bash -lc "#{AGENT_HOME}/.local/bin/qwen extensions $qwen_extension_args" </dev/null ) \
        || echo "WARNING: dotnet-test extension for Qwen Code was not installed or updated; continuing without the change" >&2
    fi

    # Chromium, from Playwright rather than apt: on Ubuntu 24.04 the chromium-browser
    # package only installs the snap, and snap confinement gets in the way of files on the
    # NFS-synced tree. Playwright publishes builds for amd64 and arm64, and they are the
    # ones agent browser tooling (Playwright MCP and the like) looks for. The system
    # libraries are installed as root; the browser goes into the agent account's own
    # ~/.cache/ms-playwright, where Playwright expects to find it. Optional, like Qwen.
    #
    # Root has no Node.js of its own, so install-deps runs on the agent's nvm one, with
    # that version's bin directory put on root's PATH for this one command.
    ( cd #{AGENT_HOME} &&
      NODE_BIN_DIR=$(sudo -u #{AGENT_USER} -H bash -lc 'dirname "$(command -v node)"') &&
      PATH="$NODE_BIN_DIR:$PATH" npx -y playwright install-deps chromium &&
      sudo -u #{AGENT_USER} -H bash -lc 'npx -y playwright install chromium' ) \\
      || echo "WARNING: Chromium installation failed; continuing without it" >&2

    # Playwright keeps each build in a versioned directory (chrome-linux64 on amd64,
    # chrome-linux on arm64), so `chromium` on PATH resolves the newest one at run time
    # instead of baking in a path that the next `playwright install` would leave behind.
    cat > /usr/local/bin/chromium <<'WRAPPER'
#!/bin/sh
bin=$(ls -d "$HOME"/.cache/ms-playwright/chromium-*/chrome-linux*/chrome 2>/dev/null | sort -V | tail -n 1)
if [ -z "$bin" ]; then
  echo "chromium: no Playwright Chromium under $HOME/.cache/ms-playwright (install it with: npx playwright install chromium)" >&2
  exit 1
fi
exec "$bin" "$@"
WRAPPER
    chown root:root /usr/local/bin/chromium
    chmod 755 /usr/local/bin/chromium
  SHELL

  # PowerShell is installed from the tar.gz binary archive rather than from Microsoft's
  # apt repository, because that repository publishes the package for amd64 only: on an
  # Arm host `apt-get install powershell` finds nothing and the box comes up without a
  # shell it was asked for. The binary archive is published for both instruction sets,
  # so the architecture is detected here and the matching file is fetched.
  config.vm.provision "powershell",
    type: "shell",
    upload_path: "/home/vagrant/vagrant-shell",
    inline: <<-SHELL
#!/bin/bash
    set -euo pipefail

    command -v curl >/dev/null || { echo "curl is not installed yet; run the main provisioner first"; exit 1; }

    version=#{PWSH_VERSION}
    install_dir=/opt/microsoft/powershell/7

    # pwsh creates $XDG_CACHE_HOME/powershell before it does anything else, and aborts
    # with an unhandled TypeInitializationException if that mkdir fails. The agent runs
    # its commands inside a sandbox that only allows writes to a short list of paths, so
    # the mkdir is denied there and pwsh dies before printing its banner. Creating the
    # directory here — as the account that will use it — is enough: pwsh is happy once
    # the path exists and does not write into it on startup.
    #
    # Ahead of the already-installed check below, so that a box provisioned before this
    # directory was part of the recipe still gets it.
    install -d -o #{AGENT_USER} -g #{AGENT_USER} -m 700 \\
      #{AGENT_HOME}/.cache #{AGENT_HOME}/.cache/powershell

    # dpkg's architecture is the thing to branch on rather than `uname -m`, because it
    # names the userland that is actually installed instead of the CPU underneath it: a
    # 64-bit Arm kernel can carry a 32-bit userland, and there uname reports aarch64
    # while every binary on the box is armhf. The release assets spell the names
    # differently again — amd64 is x64 there — hence the mapping rather than reuse.
    deb_arch=$(dpkg --print-architecture)
    case $deb_arch in
      amd64) arch=x64   ;;
      arm64) arch=arm64 ;;
      *)
        echo "PowerShell publishes no Linux binary archive for $deb_arch" >&2
        exit 1
        ;;
    esac

    if [ -x "$install_dir/pwsh" ] &&
       "$install_dir/pwsh" --version 2>/dev/null | grep -qx "PowerShell $version"; then
      echo "PowerShell $version ($arch) is already installed"
      exit 0
    fi

    tarball=powershell-$version-linux-$arch.tar.gz
    release=https://github.com/PowerShell/PowerShell/releases/download/v$version

    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT

    echo "fetching $tarball for $deb_arch"
    curl -fsSL -o "$tmp/$tarball" "$release/$tarball"

    # A single hashes.sha256 covers every artifact in the release, so the line for this
    # exact filename is selected before checking. Handing the whole file to sha256sum
    # would let a wrong-architecture download pass by matching another asset's digest.
    #
    # That file is generated on Windows and published as UTF-16 with a byte order mark
    # and CRLF endings, so it has to be decoded before anything compares bytes with it:
    # awk sees a NUL between every character of the filename and matches no ASCII
    # string. (GNU grep converts UTF-16 input silently, which makes this easy to miss
    # when probing by hand.) The BOM is tested rather than converted unconditionally, so
    # a release that switches to plain UTF-8 keeps working. -f UTF-16 rather than
    # UTF-16LE, because that spelling consumes the BOM instead of translating it into
    # the front of the first digest.
    curl -fsSL -o "$tmp/hashes.sha256" "$release/hashes.sha256"
    case $(head -c 2 "$tmp/hashes.sha256" | od -An -tx1 | tr -d ' \\n') in
      fffe|feff) iconv -f UTF-16 -t UTF-8 < "$tmp/hashes.sha256" ;;
      *)         cat "$tmp/hashes.sha256" ;;
    esac | tr -d '\\r' > "$tmp/hashes.txt"

    awk -v f="$tarball" '$2 == f || $2 == "*" f' "$tmp/hashes.txt" > "$tmp/expected"
    [ -s "$tmp/expected" ] || { echo "no published sha256 line for $tarball" >&2; exit 1; }
    ( cd "$tmp" && sha256sum -c expected )

    # Replaced outright rather than unpacked over the top, so that files belonging to a
    # previous version cannot survive an upgrade and shadow the new ones.
    rm -rf "$install_dir"
    mkdir -p "$install_dir"
    tar -xzf "$tmp/$tarball" -C "$install_dir"
    chmod +x "$install_dir/pwsh"
    ln -sf "$install_dir/pwsh" /usr/local/bin/pwsh

    pwsh --version
  SHELL

  # Gitea; see GITEA_VERSION at the top of the Vagrantfile. Run always, so a change to its
  # configuration reaches an existing box on the next `vagrant provision` (or on its own
  # with `vagrant provision --provision-with gitea`); the binary is only downloaded when
  # the installed one is not GITEA_VERSION, and the service is only restarted when the
  # binary or app.ini changed.
  #
  # app.ini is root-owned and only readable by the gitea account, and holds the secrets,
  # which are generated once and kept in /etc/gitea/secrets so that rewriting app.ini does
  # not invalidate sessions and tokens. Gitea is not allowed to rewrite app.ini itself:
  # INSTALL_LOCK skips the web installer, and everything it would otherwise fill in is
  # given here. Server-side git hooks stay disabled, as they would let any Gitea admin
  # run code as the gitea account.
  #
  # The admin account's password is in /etc/gitea/admin-password, readable by root only.
  # The agent gets a non-admin account of its own; see GITEA_AGENT_ENV. Registration is
  # open as well.
  config.vm.provision "gitea",
    type: "shell",
    run: "always",
    upload_path: "/home/vagrant/vagrant-shell",
    inline: <<-SHELL
#!/bin/bash
    set -euo pipefail

    command -v curl >/dev/null || { echo "curl is not installed yet; run the main provisioner first"; exit 1; }
    command -v git >/dev/null || { echo "git is not installed yet; run the main provisioner first"; exit 1; }

    version=#{GITEA_VERSION}
    bin=/usr/local/bin/gitea
    conf_dir=/etc/gitea
    work=#{GITEA_DIR}
    gitea() { runuser -u #{GITEA_USER} -- "$bin" --config "$conf_dir/app.ini" --work-path "$work" "$@"; }

    if ! id -u #{GITEA_USER} >/dev/null 2>&1; then
      adduser --system --group --home "$work" --shell /usr/sbin/nologin \\
        --gecos "Gitea" --disabled-password #{GITEA_USER}
    fi
    install -d -o #{GITEA_USER} -g #{GITEA_USER} -m 750 "$work" "$work/data" "$work/custom" "$work/log"
    install -d -o root -g #{GITEA_USER} -m 750 "$conf_dir"
    install -d -o root -g #{GITEA_USER} -m 750 "$conf_dir/secrets"

    changed=0

    # The binary, for the guest's instruction set, checked against the digest published
    # beside it. Replaced only when the installed one reports a different version.
    deb_arch=$(dpkg --print-architecture)
    case $deb_arch in
      amd64|arm64) ;;
      *) echo "Gitea publishes no Linux binary for $deb_arch" >&2; exit 1 ;;
    esac
    if [ -x "$bin" ] && "$bin" --version 2>/dev/null | grep -qi "^gitea version $version "; then
      echo "Gitea $version ($deb_arch) is already installed"
    else
      file=gitea-$version-linux-$deb_arch
      tmp=$(mktemp -d)
      trap 'rm -rf "$tmp"' EXIT
      echo "fetching $file"
      curl -fsSL -o "$tmp/$file" "https://dl.gitea.com/gitea/$version/$file"
      curl -fsSL -o "$tmp/$file.sha256" "https://dl.gitea.com/gitea/$version/$file.sha256"
      # Only the line for this exact file, so a digest for another asset cannot pass.
      awk -v f="$file" '$2 == f || $2 == "*" f' "$tmp/$file.sha256" > "$tmp/expected"
      [ -s "$tmp/expected" ] || { echo "no published sha256 line for $file" >&2; exit 1; }
      ( cd "$tmp" && sha256sum -c expected )
      install -m 0755 "$tmp/$file" "$bin"
      changed=1
    fi
    "$bin" --version

    # Secrets: generated once, kept across reprovisioning.
    for name in SECRET_KEY INTERNAL_TOKEN JWT_SECRET LFS_JWT_SECRET; do
      f="$conf_dir/secrets/$name"
      if [ ! -s "$f" ]; then
        ( umask 027; "$bin" generate secret "$name" > "$f.tmp" )
        chown root:#{GITEA_USER} "$f.tmp"
        chmod 640 "$f.tmp"
        mv "$f.tmp" "$f"
      fi
    done
    secret() { tr -d '\\n' < "$conf_dir/secrets/$1"; }

    new=$(mktemp "$conf_dir/app.ini.XXXXXX")
    cat > "$new" <<INI
; Written by the gitea provisioner in the Vagrantfile; changes here are overwritten.
APP_NAME = Gitea (AI sandbox)
RUN_USER = #{GITEA_USER}
RUN_MODE = prod
WORK_PATH = $work

[server]
PROTOCOL = http
HTTP_ADDR = 127.0.0.1
HTTP_PORT = #{GITEA_PORT}
DOMAIN = localhost
ROOT_URL = #{GITEA_URL}
APP_DATA_PATH = $work/data
DISABLE_SSH = true
START_SSH_SERVER = false
OFFLINE_MODE = true
LFS_START_SERVER = true
LFS_JWT_SECRET = $(secret LFS_JWT_SECRET)

[database]
DB_TYPE = sqlite3
PATH = $work/data/gitea.db

[repository]
ROOT = $work/data/gitea-repositories
; Any number of repositories per user, for the agent's account above all.
MAX_CREATION_LIMIT = -1

[security]
INSTALL_LOCK = true
SECRET_KEY = $(secret SECRET_KEY)
INTERNAL_TOKEN = $(secret INTERNAL_TOKEN)
DISABLE_GIT_HOOKS = true

[oauth2]
JWT_SECRET = $(secret JWT_SECRET)

[service]
DISABLE_REGISTRATION = false
REQUIRE_SIGNIN_VIEW = false
REGISTER_EMAIL_CONFIRM = false
ENABLE_NOTIFY_MAIL = false

[mailer]
ENABLED = false

[cron.update_checker]
ENABLED = false

[log]
MODE = console
LEVEL = Info
ROOT_PATH = $work/log
INI
    chown root:#{GITEA_USER} "$new"
    chmod 640 "$new"
    if cmp -s "$new" "$conf_dir/app.ini"; then
      rm -f "$new"
    else
      mv "$new" "$conf_dir/app.ini"
      changed=1
    fi

    unit=$(mktemp)
    cat > "$unit" <<UNIT
[Unit]
Description=Gitea, the sandbox's local Git service
After=network.target

[Service]
User=#{GITEA_USER}
Group=#{GITEA_USER}
WorkingDirectory=$work
ExecStart=$bin web --config $conf_dir/app.ini --work-path $work
Environment=USER=#{GITEA_USER} HOME=$work GITEA_WORK_DIR=$work
Restart=always
RestartSec=2
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
ReadWritePaths=$work
PrivateTmp=yes
PrivateDevices=yes

[Install]
WantedBy=multi-user.target
UNIT
    if ! cmp -s "$unit" /etc/systemd/system/gitea.service; then
      install -m 644 "$unit" /etc/systemd/system/gitea.service
      systemctl daemon-reload
      changed=1
    fi
    rm -f "$unit"

    systemctl enable gitea.service
    if [ "$changed" = 1 ]; then
      systemctl restart gitea.service
    else
      systemctl start gitea.service
    fi

    for _ in $(seq 1 60); do
      curl -fsS --noproxy '*' -o /dev/null "http://127.0.0.1:#{GITEA_PORT}/api/healthz" && break
      sleep 1
    done
    curl -fsS --noproxy '*' "http://127.0.0.1:#{GITEA_PORT}/api/healthz" >/dev/null \\
      || { journalctl -u gitea.service -n 50 --no-pager >&2; echo "gitea: not healthy on port #{GITEA_PORT}" >&2; exit 1; }

    # The admin account, created once. Its password is generated and kept for root alone.
    if ! gitea admin user list --admin | awk 'NR > 1 { print $2 }' | grep -qx '#{GITEA_ADMIN}'; then
      ( umask 077; head -c 24 /dev/urandom | base64 | tr -d '/+=\\n' > "$conf_dir/admin-password" )
      chown root:root "$conf_dir/admin-password"
      gitea admin user create --admin --username #{GITEA_ADMIN} \\
        --email #{GITEA_ADMIN}@example.com \\
        --password "$(cat "$conf_dir/admin-password")" --must-change-password=false
    fi
    [ ! -e "$conf_dir/admin-password" ] || chmod 600 "$conf_dir/admin-password"

    # The agent's account: not an admin, not restricted, and allowed to create any number
    # of repositories. Its password and token are generated once and kept in
    # #{GITEA_AGENT_ENV}; either is replaced if it is missing or Gitea no longer accepts it.
    api=http://127.0.0.1:#{GITEA_PORT}/api/v1
    admin_auth="#{GITEA_ADMIN}:$(cat "$conf_dir/admin-password")"
    agent_password= agent_token=
    if [ -r #{GITEA_AGENT_ENV} ]; then
      agent_password=$(. #{GITEA_AGENT_ENV}; echo "${GITEA_PASSWORD-}")
      agent_token=$(. #{GITEA_AGENT_ENV}; echo "${GITEA_TOKEN-}")
    fi
    if ! gitea admin user list | awk 'NR > 1 { print $2 }' | grep -qx '#{GITEA_AGENT_USER}'; then
      agent_password=$(head -c 24 /dev/urandom | base64 | tr -d '/+=\n')
      agent_token=
      gitea admin user create --username #{GITEA_AGENT_USER} \
        --email #{GITEA_AGENT_USER}@example.com \
        --password "$agent_password" --must-change-password=false
    elif [ -z "$agent_password" ] ||
         ! curl -fsS --noproxy '*' -o /dev/null -u "#{GITEA_AGENT_USER}:$agent_password" "$api/user"; then
      agent_password=$(head -c 24 /dev/urandom | base64 | tr -d '/+=\n')
      gitea admin user change-password --username #{GITEA_AGENT_USER} \
        --password "$agent_password" --must-change-password=false
    fi
    curl -fsS --noproxy '*' -o /dev/null -u "$admin_auth" -X PATCH -H 'Content-Type: application/json' \
      -d '{"login_name":"#{GITEA_AGENT_USER}","source_id":0,"admin":false,"restricted":false,"max_repo_creation":-1,"prohibit_login":false,"active":true}' \
      "$api/admin/users/#{GITEA_AGENT_USER}"
    if [ -z "$agent_token" ] ||
       ! curl -fsS --noproxy '*' -o /dev/null -H "Authorization: token $agent_token" "$api/user"; then
      agent_token=$(gitea admin user generate-access-token --username #{GITEA_AGENT_USER} \
        --token-name "agent-$(date +%Y%m%d%H%M%S)" \
        --scopes write:repository,write:user,write:issue --raw)
    fi
    ( umask 077
      printf 'export GITEA_URL=%q\nexport GITEA_USERNAME=%q\nexport GITEA_PASSWORD=%q\nexport GITEA_TOKEN=%q\n' \
        "#{GITEA_URL}" "#{GITEA_AGENT_USER}" "$agent_password" "$agent_token" > #{GITEA_AGENT_ENV}.new )
    chown root:root #{GITEA_AGENT_ENV}.new
    chmod 600 #{GITEA_AGENT_ENV}.new
    mv #{GITEA_AGENT_ENV}.new #{GITEA_AGENT_ENV}

    echo "gitea: running at #{GITEA_URL} (admin #{GITEA_ADMIN}, password in $conf_dir/admin-password;" \
      "agent account #{GITEA_AGENT_USER}, credentials in #{GITEA_AGENT_ENV})"
  SHELL

  # The domain-allowlisting proxy, and agent-session, the root-owned wrapper every launch
  # script goes through. Run always, so a change here reaches an existing box on the next
  # `vagrant provision` or `vagrant reload` (or on its own with
  # `vagrant provision --provision-with agent-proxy`); the packages are only installed
  # when missing, so the reruns are quick.
  #
  # Two services, both run as AGENT_PROXY_USER and started only by agent-session:
  #  - agent-proxy: tinyproxy on 127.0.0.1:AGENT_PROXY_PORT. Plain HTTP and CONNECT, to
  #    any port, but only to a host that is an allowed domain or a subdomain of one. IP
  #    literals never match, so they are refused.
  #  - agent-proxy-dns: dnsmasq on 127.0.0.1:AGENT_PROXY_DNS_PORT. Forwards queries for
  #    the allowed domains to the guest's real upstream servers and answers NXDOMAIN for
  #    everything else.
  #
  # tinyproxy-bin and dnsmasq-base rather than tinyproxy and dnsmasq: the latter two
  # bring stock services, and stock dnsmasq would fight systemd-resolved for port 53.
  config.vm.provision "agent-proxy",
    type: "shell",
    run: "always",
    upload_path: "/home/vagrant/vagrant-shell",
    inline: <<-SHELL
#!/bin/bash
    set -euo pipefail

    if ! [ -x /usr/bin/tinyproxy ] || ! [ -x /usr/sbin/dnsmasq ] || ! [ -x /usr/sbin/nft ] ||
       ! [ -x /usr/bin/docker-registry ]; then
      export DEBIAN_FRONTEND=noninteractive
      apt-get update -y
      apt-get install -y tinyproxy-bin dnsmasq-base iptables iproute2 nftables docker-registry
    fi
    # docker-registry is only here for the binary; its stock service would run a second,
    # ordinary registry on port 5000. The Docker Hub mirror has a unit of its own below.
    systemctl disable --now docker-registry.service 2>/dev/null || true
    systemctl mask docker-registry.service

    # A system account of its own, with no shell and no home, so that exempting it from
    # the firewall exempts the proxy and nothing else.
    id -u #{AGENT_PROXY_USER} >/dev/null 2>&1 || useradd --system --user-group \\
      --home-dir /nonexistent --no-create-home --shell /usr/sbin/nologin #{AGENT_PROXY_USER}

    install -d -o root -g root -m 755 /etc/agent-proxy

    cat > /etc/agent-proxy/tinyproxy.conf <<'CONF'
# Written by the agent-proxy provisioner. The allowlist itself is in
# /etc/agent-proxy/allowed-domains, which agent-session rewrites at the start of each
# session; /etc/agent-proxy/filter is generated from it.
Port #{AGENT_PROXY_PORT}
Listen 127.0.0.1
Allow 127.0.0.1
Timeout 600
MaxClients 100
LogLevel Connect
DisableViaHeader Yes
Filter "/etc/agent-proxy/filter"
FilterType ere
FilterDefaultDeny Yes
CONF

    # Regenerates the tinyproxy filter and the dnsmasq configuration from the allowlist.
    # Each domain also allows its subdomains, in both. Run by agent-session, and below,
    # so that the services have something to start with before the first session.
    cat > /usr/local/sbin/agent-proxy-config <<'SCRIPT'
#!/bin/bash
set -euo pipefail

dir=/etc/agent-proxy
list=$dir/allowed-domains
[ -e "$list" ] || install -o root -g root -m 644 /dev/null "$list"

# The servers systemd-resolved itself forwards to, not its 127.0.0.53 stub, which would
# loop straight back here while the firewall redirects DNS. Link-local addresses with a
# zone are skipped, since dnsmasq spells those differently.
upstreams=$(awk '$1 == "nameserver" && $2 !~ /^127[.]/ && $2 != "::1" && $2 !~ /%/ { print $2 }' \\
  /run/systemd/resolve/resolv.conf 2>/dev/null || true)
if [ -z "$upstreams" ] && [ -s "$list" ]; then
  echo "agent-proxy-config: found no upstream DNS servers in /run/systemd/resolve/resolv.conf;" \\
       "DNS lookups through the proxy will fail" >&2
fi

# Written beside the targets and renamed over them, so a service starting meanwhile never
# reads half a file.
sed 's/[.]/[.]/g; s/^/(^|[.])/; s/$/$/' "$list" > "$dir/filter.new"

{
  echo "# Generated by agent-proxy-config from $list. Do not edit."
  echo "port=#{AGENT_PROXY_DNS_PORT}"
  echo "listen-address=127.0.0.1"
  echo "bind-interfaces"
  echo "no-resolv"
  echo "no-hosts"
  echo "no-poll"
  echo "pid-file="
  echo "log-facility=-"
  echo "address=/#/"
  while read -r domain; do
    for upstream in $upstreams; do
      echo "server=/$domain/$upstream"
    done
  done < "$list"
} > "$dir/dnsmasq.conf.new"

# tinyproxy's own resolver configuration, bind-mounted over /etc/resolv.conf in its unit.
# It goes to the upstream servers directly rather than through systemd-resolved: resolved
# is not exempt from the firewall, so with external access disabled its queries take a
# detour through the DNS redirect and dnsmasq, and lookups failed along the way
# ("Temporary failure in name resolution"). tinyproxy is exempt, and checks its filter
# before resolving anything, so this lets it resolve only allowed domains all the same.
# With no upstreams found it falls back to the resolved stub.
{
  echo "# Generated by agent-proxy-config for tinyproxy. Do not edit."
  if [ -n "$upstreams" ]; then
    for upstream in $upstreams; do
      echo "nameserver $upstream"
    done
  else
    echo "nameserver 127.0.0.53"
  fi
  echo "options timeout:2 attempts:3"
} > "$dir/resolv.conf.new"

chmod 644 "$dir/filter.new" "$dir/dnsmasq.conf.new" "$dir/resolv.conf.new"
mv "$dir/filter.new" "$dir/filter"
mv "$dir/dnsmasq.conf.new" "$dir/dnsmasq.conf"
mv "$dir/resolv.conf.new" "$dir/resolv.conf"
SCRIPT
    chown root:root /usr/local/sbin/agent-proxy-config
    chmod 755 /usr/local/sbin/agent-proxy-config
    /usr/local/sbin/agent-proxy-config

    cat > /etc/systemd/system/agent-proxy.service <<'UNIT'
[Unit]
Description=Domain-allowlisting HTTP proxy for agent sessions
After=network.target

[Service]
User=#{AGENT_PROXY_USER}
Group=#{AGENT_PROXY_USER}
ExecStart=/usr/bin/tinyproxy -d -c /etc/agent-proxy/tinyproxy.conf
# Its own resolver configuration; see agent-proxy-config.
BindReadOnlyPaths=/etc/agent-proxy/resolv.conf:/etc/resolv.conf
Restart=on-failure
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
PrivateDevices=yes
UNIT

    cat > /etc/systemd/system/agent-proxy-dns.service <<'UNIT'
[Unit]
Description=Domain-allowlisting DNS forwarder for agent sessions
After=network.target

[Service]
User=#{AGENT_PROXY_USER}
Group=#{AGENT_PROXY_USER}
ExecStart=/usr/sbin/dnsmasq --keep-in-foreground --conf-file=/etc/agent-proxy/dnsmasq.conf
Restart=on-failure
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
PrivateDevices=yes
UNIT

    chmod 644 /etc/systemd/system/agent-proxy.service /etc/systemd/system/agent-proxy-dns.service

    # The Docker proxy. Unlike the agent's proxy it runs all the time, because dockerd is
    # pointed at it permanently: dockerd only reads its proxy settings when it starts, and
    # restarting it at every session would stop the agent's containers (kind clusters
    # included). What changes per session is only its filter, which agent-session sets with
    # agent-docker-proxy-config:
    #   open       every host (outside a session, and with external access enabled)
    #   closed     nothing (external access disabled), with these exceptions:
    #     dockerhub  the Docker Hub mirror running (--expose-dockerhub)
    #     mcr        MCR's hosts let through; see MCR_FILTER (--expose-mcr)
    #     ghcr       GHCR's hosts let through; see GHCR_FILTER (--expose-ghcr). Pushes too.
    # dockerd goes to it over the guest's loopback, which the firewall always lets through,
    # and the proxy's own account is exempt, so the filter is the whole of the control.
    # Anything else that does not use dockerd (kind's containerd inside a node container,
    # or a pull run inside a container) is not covered and stays blocked.
    cat > /etc/agent-proxy/docker-tinyproxy.conf <<'CONF'
# Written by the agent-proxy provisioner. The filter, /etc/agent-proxy/docker-filter, is
# written by agent-docker-proxy-config.
Port #{AGENT_DOCKER_PROXY_PORT}
Listen 127.0.0.1
Allow 127.0.0.1
Timeout 600
MaxClients 100
LogLevel Connect
DisableViaHeader Yes
Filter "/etc/agent-proxy/docker-filter"
FilterType ere
FilterDefaultDeny Yes
CONF

    # The Docker Hub mirror; see DOCKER_HUB_MIRROR_PORT at the top of the Vagrantfile. Not
    # enabled: agent-docker-proxy-config starts it for a session with --expose-dockerhub
    # and stops it again. Its cache stays in DOCKER_HUB_MIRROR_DIR between sessions,
    # owned by the proxy account, so the agent cannot plant images in it. It pulls
    # anonymously, so Docker Hub's anonymous rate limits apply.
    rm -f /etc/agent-proxy/docker-hub-domains
    install -d -o #{AGENT_PROXY_USER} -g #{AGENT_PROXY_USER} -m 700 #{DOCKER_HUB_MIRROR_DIR}
    cat > /etc/agent-proxy/docker-mirror.yml <<'CONF'
# Written by the agent-proxy provisioner; see agent-docker-mirror.
version: 0.1
log:
  level: info
storage:
  filesystem:
    rootdirectory: #{DOCKER_HUB_MIRROR_DIR}
  delete:
    enabled: true
http:
  addr: 127.0.0.1:#{DOCKER_HUB_MIRROR_PORT}
proxy:
  remoteurl: https://registry-1.docker.io
CONF
    chmod 644 /etc/agent-proxy/docker-mirror.yml

    cat > /etc/systemd/system/agent-docker-mirror.service <<'UNIT'
[Unit]
Description=Pull-through mirror of Docker Hub for the agent's rootless dockerd
After=network.target

[Service]
User=#{AGENT_PROXY_USER}
Group=#{AGENT_PROXY_USER}
ExecStart=/usr/bin/docker-registry serve /etc/agent-proxy/docker-mirror.yml
# The same resolver configuration as agent-proxy; see agent-proxy-config.
BindReadOnlyPaths=/etc/agent-proxy/resolv.conf:/etc/resolv.conf
ReadWritePaths=#{DOCKER_HUB_MIRROR_DIR}
Restart=on-failure
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
PrivateDevices=yes
UNIT
    chmod 644 /etc/systemd/system/agent-docker-mirror.service
    systemctl daemon-reload

    cat > /usr/local/sbin/agent-docker-proxy-config <<'SCRIPT'
#!/bin/bash
set -euo pipefail

dir=/etc/agent-proxy
usage() {
  echo "usage: agent-docker-proxy-config open | closed [dockerhub] [mcr] [ghcr]" >&2
  exit 2
}

[ "$#" -ge 1 ] || usage
mode=$1
shift
dockerhub=0
mcr=0
ghcr=0
case $mode in
  open) [ "$#" -eq 0 ] || usage ;;
  closed)
    for exception in "$@"; do
      case $exception in
        dockerhub) dockerhub=1 ;;
        mcr)       mcr=1 ;;
        ghcr)      ghcr=1 ;;
        *)         usage ;;
      esac
    done
    ;;
  *) usage ;;
esac

if [ "$mode" = open ]; then
  echo '.' > "$dir/docker-filter.new"
else
  : > "$dir/docker-filter.new"
  [ "$mcr" = 0 ] || printf '%s\\n' #{MCR_FILTER.map { |f| "'#{f}'" }.join(" ")} >> "$dir/docker-filter.new"
  [ "$ghcr" = 0 ] || printf '%s\\n' #{GHCR_FILTER.map { |f| "'#{f}'" }.join(" ")} >> "$dir/docker-filter.new"
fi
chmod 644 "$dir/docker-filter.new"
mv "$dir/docker-filter.new" "$dir/docker-filter"
echo "$mode${*:+ $*}" > "$dir/docker-mode"

# Restarted rather than reloaded, so the new filter applies at once; a pull in flight
# when a session starts or ends is cut off and has to be retried.
if systemctl is-enabled --quiet agent-docker-proxy.service 2>/dev/null; then
  systemctl restart agent-docker-proxy.service
  started=0
  for _ in $(seq 1 50); do
    ss -Hltn "sport = :#{AGENT_DOCKER_PROXY_PORT}" | grep -q . && { started=1; break; }
    sleep 0.1
  done
  if [ "$started" = 0 ]; then
    echo "agent-docker-proxy-config: the Docker proxy did not start; see journalctl -u agent-docker-proxy" >&2
    exit 1
  fi
fi

# The Docker Hub mirror runs with the dockerhub exception alone: it is dockerd's only way
# to Docker Hub then, and the only way in which an image can come from there but not go
# back. Stopped otherwise, where dockerd falls back from it to Docker Hub directly,
# through the proxy (open) or not at all (closed).
if [ -e /etc/systemd/system/agent-docker-mirror.service ]; then
  if [ "$dockerhub" = 1 ]; then
    systemctl start agent-docker-mirror.service
    for _ in $(seq 1 50); do
      ss -Hltn "sport = :#{DOCKER_HUB_MIRROR_PORT}" | grep -q . && exit 0
      sleep 0.1
    done
    echo "agent-docker-proxy-config: the Docker Hub mirror did not start; see journalctl -u agent-docker-mirror" >&2
    exit 1
  else
    systemctl stop agent-docker-mirror.service
  fi
fi
SCRIPT
    chown root:root /usr/local/sbin/agent-docker-proxy-config
    chmod 755 /usr/local/sbin/agent-docker-proxy-config
    # Not restarted here, since the service is not enabled yet; that comes below.
    [ -e /etc/agent-proxy/docker-filter ] || /usr/local/sbin/agent-docker-proxy-config open

    cat > /etc/systemd/system/agent-docker-proxy.service <<'UNIT'
[Unit]
Description=HTTP proxy for the agent's rootless dockerd
After=network.target

[Service]
User=#{AGENT_PROXY_USER}
Group=#{AGENT_PROXY_USER}
ExecStart=/usr/bin/tinyproxy -d -c /etc/agent-proxy/docker-tinyproxy.conf
# The same resolver configuration as agent-proxy; see agent-proxy-config.
BindReadOnlyPaths=/etc/agent-proxy/resolv.conf:/etc/resolv.conf
Restart=on-failure
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
PrivateDevices=yes

[Install]
WantedBy=multi-user.target
UNIT
    chmod 644 /etc/systemd/system/agent-docker-proxy.service
    systemctl daemon-reload
    systemctl enable agent-docker-proxy.service
    systemctl restart agent-docker-proxy.service

    # Without this no container starts. With the systemd cgroup driver, runc asks
    # `busctl --user status` for the OwnerUID of the user's systemd to learn that it is
    # rootless and which uid to give the user bus. busctl reads that uid from the /proc
    # entry of the agent's `systemd --user`, which hidepid=2 (see "proc-hidepid") hides
    # even from the agent itself, so it leaves the line out. runc then takes itself for
    # real root and asks the system's systemd for the container's cgroup, which polkit
    # refuses: "unable to start unit ... Interactive authentication required". The wrapper
    # adds the missing line and passes everything else through. It grants nothing: the uid
    # is the agent's own, and the bus still authenticates whoever connects. It is
    # preferred to runc's cgroupfs driver, which would give up on resource limits and kind,
    # and to putting the agent in the proc group, which would undo hidepid.
    install -d -o root -g root -m 755 #{AGENT_DOCKER_BIN_DIR}
    cat > #{AGENT_DOCKER_BIN_DIR}/busctl.new <<'WRAPPER'
#!/bin/sh
# Written by the agent-proxy provisioner, for the runc of the agent's rootless dockerd.
user=0
status=0
for arg in "$@"; do
  case $arg in
    --user) user=1 ;;
    status) status=1 ;;
  esac
done
[ "$user$status" = 11 ] || exec /usr/bin/busctl "$@"
out=$(/usr/bin/busctl "$@") || exit $?
printf '%s\\n' "$out"
case $out in
  *OwnerUID=*) ;;
  *) echo "OwnerUID=#{AGENT_UID}" ;;
esac
WRAPPER
    chown root:root #{AGENT_DOCKER_BIN_DIR}/busctl.new
    chmod 755 #{AGENT_DOCKER_BIN_DIR}/busctl.new
    mv #{AGENT_DOCKER_BIN_DIR}/busctl.new #{AGENT_DOCKER_BIN_DIR}/busctl

    # Points the agent's rootless dockerd at the Docker proxy. A drop-in under
    # /etc/systemd/user applies to the agent's own docker.service without living in its
    # home directory, where the agent could edit it. Loopback and the Docker bridges'
    # addresses are left direct, so local registries keep working, the Docker Hub mirror
    # among them. The mirror is passed with --registry-mirror, which means restating the
    # ExecStart that dockerd-rootless-setuptool.sh writes (it has no flags of its own); a
    # registry-mirrors entry in the agent's own daemon.json would clash with it and stop
    # dockerd from starting. The --log-opt flags cap each container's log at 3 files of
    # 10 MB, as json-file logs otherwise grow until the disk is full; log-opts in
    # daemon.json would clash in the same way. They apply to containers created afterwards.
    # PATH is the one dockerd-rootless-setuptool.sh writes, with the busctl wrapper's
    # directory in front. dockerd is restarted only when the drop-in changes, since that
    # stops its containers.
    install -d -o root -g root -m 755 /etc/systemd/user/docker.service.d
    cat > /etc/agent-proxy/docker-dropin.conf.new <<'DROPIN'
# Written by the agent-proxy provisioner; see agent-docker-proxy.
[Service]
Environment=HTTP_PROXY=#{AGENT_DOCKER_PROXY_URL} HTTPS_PROXY=#{AGENT_DOCKER_PROXY_URL}
Environment=NO_PROXY=localhost,127.0.0.1,::1,172.16.0.0/12
Environment=PATH=#{AGENT_DOCKER_BIN_DIR}:/usr/bin:/sbin:/usr/sbin:/bin
ExecStart=
ExecStart=/usr/bin/dockerd-rootless.sh --registry-mirror=#{DOCKER_HUB_MIRROR_URL} --log-opt max-size=10m --log-opt max-file=3
DROPIN
    dropin=/etc/systemd/user/docker.service.d/agent-proxy.conf
    [ -x /usr/bin/dockerd-rootless.sh ] || echo "agent-proxy: WARNING: /usr/bin/dockerd-rootless.sh is missing," \
      "so the rootless dockerd will not start with the ExecStart in $dropin" >&2
    if ! cmp -s /etc/agent-proxy/docker-dropin.conf.new "$dropin"; then
      install -o root -g root -m 644 /etc/agent-proxy/docker-dropin.conf.new "$dropin"
      sudo -u #{AGENT_USER} -H env \\
        XDG_RUNTIME_DIR=#{AGENT_RUNTIME_DIR} \\
        DBUS_SESSION_BUS_ADDRESS=unix:path=#{AGENT_RUNTIME_DIR}/bus \\
        sh -c 'systemctl --user daemon-reload && systemctl --user restart docker' \\
        || echo "agent-proxy: could not restart the rootless dockerd; it picks up the proxy on its next start" >&2
    fi
    rm -f /etc/agent-proxy/docker-dropin.conf.new

    # The proxy is on the guest's loopback, so dockerd has to share the guest's network
    # namespace to reach it (the firewall's notes on containers assume the same). Checked
    # rather than assumed, since a rootlesskit network namespace (slirp4netns or pasta)
    # would make every pull fail at the proxy address instead.
    dockerd_pid=$(pgrep -u #{AGENT_USER} -x dockerd | head -n 1 || true)
    if [ -n "$dockerd_pid" ] && [ "$(readlink /proc/$dockerd_pid/ns/net)" != "$(readlink /proc/1/ns/net)" ]; then
      echo "agent-proxy: WARNING: the rootless dockerd has a network namespace of its own," \\
           "so it cannot reach the Docker proxy on 127.0.0.1:#{AGENT_DOCKER_PROXY_PORT} and pulls will fail" >&2
    fi

    # Every launch script goes through this, as root, with the agent launcher to run after
    # `--`. It configures the proxy and the firewall for the session, runs the agent, and
    # takes the firewall down again afterwards.
    #
    # --allow-domain (repeatable, comma-separated values accepted) sets the proxy's
    # allowlist and has the agent use the proxy. A domain also allows its subdomains.
    #
    # --allow-cidr (repeatable, comma-separated values accepted) lets connections to an
    # IPv4 or IPv6 address range through the firewall that --disable-external-access puts
    # up, from every account on the guest and from containers alike, and directly rather
    # than through the proxy. A bare address is taken as a single host. DNS is not affected:
    # lookups are still sent to the proxy's forwarder even when they are bound for an
    # address in the range, so a resolver in it does not open up every domain. A range of
    # /0 lifts the firewall for that address family altogether. Without
    # --disable-external-access the option does nothing, as nothing is blocked.
    #
    # --disable-external-access refuses every new outbound connection except over the
    # loopback interface, for the length of the session. Only root, vagrant and the proxy's
    # own account are exempt, so a new account (or a service the agent can drive) is
    # blocked by default rather than needing to be listed. It is deliberately not an
    # owner-match on the agent account alone: anything the agent can get another account to
    # run on its behalf would walk straight past such a rule. DNS that would leave the
    # guest, systemd-resolved's included, is redirected to the proxy's DNS forwarder, so
    # only the allowed domains resolve. A session with this flag always rewrites the
    # allowlist, to empty when no domains were given, so an earlier session's domains are
    # never left reachable through the exempt proxy.
    #
    # Containers need rules of their own. The agent's rootless Docker cannot get a network
    # namespace of its own on this box, so its bridges sit in the guest's namespace and
    # container traffic is forwarded through the guest (FORWARD), never passing OUTPUT,
    # where the per-account rules live. Docker and ufw both rewrite the filter table's
    # FORWARD chain, and Docker re-inserts its jumps at the top whenever it starts a
    # container, so a jump agent-session puts there cannot be relied on to come first.
    # The control is therefore a separate nftables table, inet agent_egress, hooked on
    # forward at priority -100, which the kernel runs before the filter tables at
    # priority 0 whatever order they are in. It accepts what goes out to a Docker bridge
    # (docker0, or br-* for user-defined networks such as kind's): containers talking to
    # each other, and the guest reaching published container ports. It also accepts the
    # reply direction of connections that were let in. Everything else is rejected: the
    # internet, the host (192.168.121.1), and any LAN behind it. Accepting by interface
    # rather than by address range means a 172.16/12 address that is not a Docker network
    # still goes nowhere, and a network created during the session (kind makes its own)
    # works without being looked up. Container DNS dies with the rest, since containers
    # ask the host's resolver directly; the DNS redirect below only sees locally made
    # queries. Pulling images from a registry, by dockerd or by kind's containerd, fails
    # too: images have to be present already, or loaded with `kind load docker-image`.
    # The exception is --expose-dockerhub, which lets dockerd (and only dockerd, through
    # the Docker Hub mirror) pull from Docker Hub; see DOCKER_HUB_MIRROR_PORT. The mirror
    # refuses pushes, so it is not a way to send data out. --expose-mcr likewise lets
    # dockerd pull from Microsoft Container Registry, through the Docker proxy; see
    # MCR_FILTER. --expose-ghcr does the same for GitHub Container Registry (GHCR_FILTER),
    # but GHCR accepts pushes, so that one is a way out for anyone with a write token. The
    # AGENT_NO_EXTERNAL_FWD chain on FORWARD applies the same policy, as a second
    # layer for when it does come first.
    #
    # What keeps the session working: established/related traffic is accepted, which
    # covers the replies on the ssh connection carrying the terminal; sshd runs as root;
    # the -R forwards come out of sshd onto the guest's loopback and -L targets are
    # loopback listeners. The agent account has no sudo, so it cannot lift the rules, stop
    # the proxy or edit its allowlist. Side effects while the rules are up: DHCP lease
    # renewal (systemd-networkd) is blocked, and root's lookups through systemd-resolved
    # are limited to the allowed domains too.
    #
    # The rules are removed on the way out, because rules left behind would silently cap
    # the next, ordinary launch. They are also cleared before being added, in case a session
    # that was killed outright left some. Concurrent sessions share the rules and the
    # allowlist: the first to finish lifts the rules for the others, and the last to start
    # sets the allowlist for all of them.
    #
    # Failing to set either up aborts the launch: starting the agent with the network open,
    # or without the proxy, after being asked otherwise is the one outcome this must not have.
    cat > /usr/local/sbin/agent-session <<'SCRIPT'
#!/bin/bash
set -euo pipefail

proxy_user=#{AGENT_PROXY_USER}
agent_user=#{AGENT_USER}
proxy_port=#{AGENT_PROXY_PORT}
dns_port=#{AGENT_PROXY_DNS_PORT}
chain=AGENT_NO_EXTERNAL
fwdchain=AGENT_NO_EXTERNAL_FWD
dnschain=AGENT_NO_EXTERNAL_DNS
nfttable=agent_egress

# Domains kept between sessions by --persist-domain, one per line. Root-owned, like the
# rest of /etc/agent-proxy, so the agent cannot add to it. Every session adds them to its
# allowlist, whatever flags it was given, until --clear-persisted-domains empties the file.
# This is what allows concurrent access to the sandbox: the allowlist is rewritten by
# whichever session starts last, so a session given only --allow-domain can disable
# network access for another one halfway through by replacing the list under it. Domains
# in this file are added to every session's list, so a replacement keeps them.
persist_file=/etc/agent-proxy/persisted-domains
# The same for the Docker registries --expose-dockerhub and --expose-mcr let dockerd reach,
# by name (dockerhub, mcr), one per line. Applied only to a session with external access
# disabled, the only kind where dockerd is shut in.
persist_docker_file=/etc/agent-proxy/persisted-docker

# At least two labels, so a stray "com" cannot allow a whole top-level domain.
domain_re='^[a-z0-9]([a-z0-9-]*[a-z0-9])?([.][a-z0-9]([a-z0-9-]*[a-z0-9])?)+$'

usage() {
  echo "usage: agent-session [--disable-external-access] [--expose-dockerhub] [--expose-mcr] [--expose-ghcr] [--allow-domain DOMAIN[,DOMAIN...]]... [--persist-domain DOMAIN[,DOMAIN...]]... [--clear-persisted-domains] [--persist-docker dockerhub|mcr]... [--clear-persisted-docker] [--allow-cidr CIDR[,CIDR...]]... [--expose-creds GROUP]..." \\
       "-- claude-agent|qwen-agent [ARGS...]" >&2
  exit 2
}

disable_external_access=0
expose_dockerhub=0
expose_mcr=0
expose_ghcr=0
domains=()
# The --persist-domain ones, which are also in domains for this session, and whether
# --clear-persisted-domains was given.
persist_domains=()
clear_persisted=0
persist_docker=()
clear_persisted_docker=0
# Address ranges let through the firewall, in normalised form, split by family because
# iptables and ip6tables each take only their own.
cidrs4=()
cidrs6=()
# Credential groups to hand on to the launcher as --expose-creds, which checks them
# against the groups it knows; here they are only held to the shape of a group name.
cred_groups=()

while [ "$#" -gt 0 ]; do
  case $1 in
    --disable-external-access)
      disable_external_access=1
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
    --expose-ghcr)
      expose_ghcr=1
      shift
      ;;
    --expose-creds)
      [ "$#" -ge 2 ] || usage
      if ! [[ $2 =~ ^[a-z0-9-]+$ ]]; then
        echo "agent-session: '$2' is not a credential group name, refusing to start" >&2
        exit 2
      fi
      cred_groups+=("$2")
      shift 2
      ;;
    --clear-persisted-domains)
      clear_persisted=1
      shift
      ;;
    --clear-persisted-docker)
      clear_persisted_docker=1
      shift
      ;;
    --persist-docker)
      [ "$#" -ge 2 ] || usage
      case $2 in
        dockerhub|mcr) persist_docker+=("$2") ;;
        *) echo "agent-session: '$2' is not a Docker registry that can be persisted (dockerhub or mcr), refusing to start" >&2; exit 2 ;;
      esac
      shift 2
      ;;
    --allow-domain | --persist-domain)
      [ "$#" -ge 2 ] || usage
      flag=$1
      IFS=, read -r -a parts <<< "$2"
      for domain in "${parts[@]}"; do
        # Lower-cased, and a leading "*." or "." or trailing "." dropped: every entry
        # covers its subdomains anyway.
        domain=$(printf '%s' "$domain" | tr 'A-Z' 'a-z' | tr -d '[:space:]')
        domain=${domain#"*."}
        domain=${domain#.}
        domain=${domain%.}
        [ -n "$domain" ] || continue
        if ! [[ $domain =~ $domain_re ]]; then
          echo "agent-session: '$domain' is not a domain name, refusing to start" >&2
          exit 2
        fi
        domains+=("$domain")
        [ "$flag" != --persist-domain ] || persist_domains+=("$domain")
      done
      shift 2
      ;;
    --allow-cidr)
      [ "$#" -ge 2 ] || usage
      IFS=, read -r -a parts <<< "$2"
      for cidr in "${parts[@]}"; do
        cidr=$(printf '%s' "$cidr" | tr -d '[:space:]')
        [ -n "$cidr" ] || continue
        # Parsed by Python's ipaddress rather than a regex, which would be hard to get
        # right for IPv6. Host bits are cleared (10.1.2.3/8 becomes 10.0.0.0/8), since nft
        # refuses a prefix with them set. Prints "4 RANGE" or "6 RANGE".
        if ! parsed=$(python3 -I -c '
import ipaddress, sys
n = ipaddress.ip_network(sys.argv[1], strict=False)
print(n.version, n)
' "$cidr" 2>/dev/null); then
          echo "agent-session: '$cidr' is not an IP address or CIDR range, refusing to start" >&2
          exit 2
        fi
        case $parsed in
          "4 "*) cidrs4+=("${parsed#4 }") ;;
          "6 "*) cidrs6+=("${parsed#6 }") ;;
          *) echo "agent-session: could not parse '$cidr', refusing to start" >&2; exit 2 ;;
        esac
      done
      shift 2
      ;;
    --)
      shift
      break
      ;;
    *)
      usage
      ;;
  esac
done

[ "$#" -ge 1 ] || usage
case $1 in
  claude-agent|qwen-agent) launcher=/usr/local/sbin/$1 ;;
  *) echo "agent-session: unknown agent launcher '$1'" >&2; exit 2 ;;
esac
shift

# Updates the persisted list, then adds it to this session's domains. Clearing comes first,
# so a session given both starts from an empty list and keeps only its own --persist-domain
# ones. The file is replaced by a rename, so a concurrent session never reads half of it.
# Entries are checked again on the way out, though only root can write the file.
apply_persisted_domains() {
  if [ "$clear_persisted" = 1 ]; then
    rm -f "$persist_file"
  fi
  if [ "${#persist_domains[@]}" -gt 0 ]; then
    { cat "$persist_file" 2>/dev/null || true; printf '%s\n' "${persist_domains[@]}"; } \\
      | sort -u > "$persist_file.new"
    chmod 644 "$persist_file.new"
    mv -f "$persist_file.new" "$persist_file"
  fi
  if [ -s "$persist_file" ]; then
    while IFS= read -r domain; do
      [ -n "$domain" ] || continue
      if ! [[ $domain =~ $domain_re ]]; then
        echo "agent-session: ignoring '$domain' in $persist_file, which is not a domain name" >&2
        continue
      fi
      domains+=("$domain")
    done < "$persist_file"
  fi
}

# The same for the persisted Docker registries: updated, then switched on for this session.
apply_persisted_docker() {
  if [ "$clear_persisted_docker" = 1 ]; then
    rm -f "$persist_docker_file"
  fi
  if [ "${#persist_docker[@]}" -gt 0 ]; then
    { cat "$persist_docker_file" 2>/dev/null || true; printf '%s\n' "${persist_docker[@]}"; } \\
      | sort -u > "$persist_docker_file.new"
    chmod 644 "$persist_docker_file.new"
    mv -f "$persist_docker_file.new" "$persist_docker_file"
  fi
  if [ -s "$persist_docker_file" ]; then
    while IFS= read -r registry; do
      case $registry in
        dockerhub) expose_dockerhub=1 ;;
        mcr) expose_mcr=1 ;;
      esac
    done < "$persist_docker_file"
  fi
}

start_proxy() {
  if [ "${#domains[@]}" -gt 0 ]; then
    printf '%s\n' "${domains[@]}" | sort -u > /etc/agent-proxy/allowed-domains
  else
    : > /etc/agent-proxy/allowed-domains
  fi
  /usr/local/sbin/agent-proxy-config

  systemctl restart agent-proxy.service agent-proxy-dns.service
  for _ in $(seq 1 50); do
    if systemctl is-active --quiet agent-proxy.service agent-proxy-dns.service &&
       ss -Hltn "sport = :$proxy_port" | grep -q . &&
       ss -Hlun "sport = :$dns_port" | grep -q .; then
      return 0
    fi
    sleep 0.1
  done
  echo "agent-session: the proxy did not start; see journalctl -u agent-proxy -u agent-proxy-dns" >&2
  exit 1
}

cleanup() {
  for ipt in iptables ip6tables; do
    command -v $ipt >/dev/null 2>&1 || continue
    while $ipt -D OUTPUT -j $chain 2>/dev/null; do :; done
    while $ipt -D FORWARD -j $fwdchain 2>/dev/null; do :; done
    $ipt -F $chain 2>/dev/null || true
    $ipt -X $chain 2>/dev/null || true
    $ipt -F $fwdchain 2>/dev/null || true
    $ipt -X $fwdchain 2>/dev/null || true
  done
  if command -v iptables >/dev/null 2>&1; then
    while iptables -t nat -D OUTPUT -j $dnschain 2>/dev/null; do :; done
    iptables -t nat -F $dnschain 2>/dev/null || true
    iptables -t nat -X $dnschain 2>/dev/null || true
  fi
  if command -v nft >/dev/null 2>&1; then
    nft delete table inet $nfttable 2>/dev/null || true
  fi
  # dockerd back to the normal network, along with everything else.
  /usr/local/sbin/agent-docker-proxy-config open || true
}

# Runs one firewall command, and abandons the launch if it fails. The EXIT trap then
# takes down whatever had already gone in.
rule() {
  "$@" || { echo "agent-session: could not install the firewall rules ($*)" >&2; exit 1; }
}

install_firewall() {
  command -v nft >/dev/null 2>&1 || { echo "agent-session: nft is not installed" >&2; exit 1; }

  # Forwarded (container) traffic; see the comment above this script. Loaded as one
  # transaction, so either the whole table goes in or none of it does. Reply-direction
  # packets are accepted rather than all established ones, so a connection a container
  # opened to the outside before the rules went in is cut off too: its outbound packets
  # are original-direction, and go out of no Docker bridge. Applies to IPv4 and IPv6.
  # The --allow-cidr ranges are accepted whatever interface they leave by.
  local cidr_rules=
  for cidr in ${cidrs4[@]+"${cidrs4[@]}"}; do
    cidr_rules+="    ip daddr $cidr counter accept"$'\n'
  done
  for cidr in ${cidrs6[@]+"${cidrs6[@]}"}; do
    cidr_rules+="    ip6 daddr $cidr counter accept"$'\n'
  done
  rule nft -f - <<NFT
table inet $nfttable {
  chain forward {
    type filter hook forward priority -100; policy accept;
    ct state established,related ct direction reply counter accept
    oifname "docker0" counter accept
    oifname "br-*" counter accept
$cidr_rules    counter reject with icmpx type admin-prohibited
  }
}
NFT

  for ipt in iptables ip6tables; do
    command -v $ipt >/dev/null 2>&1 || { echo "agent-session: $ipt is not installed" >&2; exit 1; }
    if [ "$ipt" = iptables ]; then
      allowed=(${cidrs4[@]+"${cidrs4[@]}"})
    else
      allowed=(${cidrs6[@]+"${cidrs6[@]}"})
    fi
    rule $ipt -N $chain
    rule $ipt -A $chain -o lo -j ACCEPT
    # The --allow-cidr ranges, for every account, the agent's included: ahead of the
    # rule that rejects the agent outright.
    for cidr in ${allowed[@]+"${allowed[@]}"}; do
      rule $ipt -A $chain -d "$cidr" -j ACCEPT
    done
    # Before the ESTABLISHED rule: a connection the agent account opened before the rules
    # went in (from an earlier session without this flag, kept by a process left running in
    # the background) would otherwise stay usable, and a tunnel over it reaches anywhere.
    # The agent has no legitimate off-guest traffic while the rules are up, since the proxy
    # and the forwarded ports are all on loopback.
    rule $ipt -A $chain -m owner --uid-owner $agent_user -j REJECT
    rule $ipt -A $chain -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
    rule $ipt -A $chain -m owner --uid-owner 0 -j ACCEPT
    rule $ipt -A $chain -m owner --uid-owner vagrant -j ACCEPT
    rule $ipt -A $chain -m owner --uid-owner $proxy_user -j ACCEPT
    rule $ipt -A $chain -j REJECT
    rule $ipt -I OUTPUT -j $chain
    # The same policy as the nftables table, for when this jump is first in FORWARD.
    # RETURN rather than ACCEPT, so Docker's own rules still get their say.
    rule $ipt -N $fwdchain
    rule $ipt -A $fwdchain -m conntrack --ctstate ESTABLISHED,RELATED --ctdir REPLY -j RETURN
    rule $ipt -A $fwdchain -o docker0 -j RETURN
    rule $ipt -A $fwdchain -o br-+ -j RETURN
    for cidr in ${allowed[@]+"${allowed[@]}"}; do
      rule $ipt -A $fwdchain -d "$cidr" -j RETURN
    done
    rule $ipt -A $fwdchain -j REJECT
    rule $ipt -I FORWARD -j $fwdchain
  done

  # DNS bound for anywhere off the guest is sent to the proxy's forwarder instead, which
  # matters most for systemd-resolved: every ordinary lookup goes through it, and its
  # queries upstream would otherwise just be rejected. IPv4 only, since the forwarder
  # listens on 127.0.0.1; DNS over IPv6 stays rejected by the chain above.
  rule iptables -t nat -N $dnschain
  rule iptables -t nat -A $dnschain -o lo -j RETURN
  rule iptables -t nat -A $dnschain -m owner --uid-owner 0 -j RETURN
  rule iptables -t nat -A $dnschain -m owner --uid-owner vagrant -j RETURN
  rule iptables -t nat -A $dnschain -m owner --uid-owner $proxy_user -j RETURN
  rule iptables -t nat -A $dnschain -p udp --dport 53 -j REDIRECT --to-ports $dns_port
  rule iptables -t nat -A $dnschain -p tcp --dport 53 -j REDIRECT --to-ports $dns_port
  rule iptables -t nat -I OUTPUT -j $dnschain

  # Names resolved before the rules went in would otherwise still be answered from cache.
  resolvectl flush-caches 2>/dev/null || true
}

apply_persisted_domains
apply_persisted_docker

# Says what is being kept from earlier sessions, since nothing else on the host shows it:
# a persisted exposure applies without a flag. After the updates above, so it is what this
# session actually has. On stderr so it cannot mix into a --prompt run's output, which
# is read from stdout. Nothing is printed when nothing is persisted.
persisted_domains=
[ ! -s "$persist_file" ] || persisted_domains=$(tr '\\n' ' ' < "$persist_file")
persisted_docker=
[ ! -s "$persist_docker_file" ] || persisted_docker=$(tr '\\n' ' ' < "$persist_docker_file")
if [ -n "$persisted_domains$persisted_docker" ]; then
  echo "Persisted exposures from earlier sessions (--clear-persisted-exposures removes them):" >&2
  [ -z "$persisted_domains" ] || echo "  Domains: ${persisted_domains% }" >&2
  [ -z "$persisted_docker" ] || echo "  Docker registries: ${persisted_docker% }" >&2
fi

if [ "$disable_external_access" = 1 ] || [ "${#domains[@]}" -gt 0 ]; then
  start_proxy
fi

if [ "$disable_external_access" = 1 ]; then
  cleanup
  trap cleanup EXIT
  # Turned into an ordinary exit, so the EXIT trap still runs when the ssh connection
  # drops or the session is killed.
  trap 'exit 129' HUP
  trap 'exit 143' TERM
  install_firewall
  if [ "${#cidrs4[@]}" -gt 0 ] || [ "${#cidrs6[@]}" -gt 0 ]; then
    echo "Address ranges let through the firewall:" ${cidrs4[@]+"${cidrs4[@]}"} ${cidrs6[@]+"${cidrs6[@]}"}
  fi
  # Fatal like the firewall: a dockerd left open would be a way out the agent was not
  # given. The EXIT trap opens it again afterwards.
  docker_exceptions=()
  [ "$expose_dockerhub" = 0 ] || docker_exceptions+=(dockerhub)
  [ "$expose_mcr" = 0 ] || docker_exceptions+=(mcr)
  [ "$expose_ghcr" = 0 ] || docker_exceptions+=(ghcr)
  /usr/local/sbin/agent-docker-proxy-config closed "${docker_exceptions[@]}"
else
  # In case a session that was killed outright left dockerd shut in.
  /usr/local/sbin/agent-docker-proxy-config open || true
fi

launcher_args=()
[ "${#domains[@]}" -eq 0 ] || launcher_args+=(--use-proxy)
for group in ${cred_groups[@]+"${cred_groups[@]}"}; do
  launcher_args+=(--expose-creds "$group")
done

# Not exec'd, so that this shell is still here to run the EXIT trap afterwards.
status=0
"$launcher" "${launcher_args[@]}" "$@" || status=$?
exit "$status"
SCRIPT
    chown root:root /usr/local/sbin/agent-session
    chmod 755 /usr/local/sbin/agent-session
  SHELL

  config.vm.provision "claude-mcp-paths",
    type: "shell",
    run: "always",
    upload_path: "/home/vagrant/vagrant-shell",
    inline: <<-SHELL
#!/bin/bash
    set -euo pipefail

    command -v jq >/dev/null || { echo "jq is not installed yet; run the main provisioner first"; exit 1; }

    config=#{AGENT_HOME}/.claude.json
    host_prefix=#{Shellwords.escape(HOST_CODE_DIR)}
    guest_prefix=#{GUEST_CODE_DIR}

    [ -s "$config" ] || { echo "no $config to rewrite"; exit 0; }
    jq -e . "$config" >/dev/null 2>&1 || { echo "$config is not valid JSON; leaving it alone"; exit 0; }

    tmp=$(mktemp "$config.XXXXXX")
    jq --arg host "$host_prefix" --arg guest "$guest_prefix" '
      def retarget: (. / $host) | join($guest);
      walk(if type == "string" then retarget else . end)
      | if (.projects | type) == "object" then
          .projects = reduce (.projects | to_entries[]) as $e ({};
            .[$e.key | retarget] = ((.[$e.key | retarget] // {}) + $e.value))
        else . end
    ' "$config" > "$tmp"
    chown #{AGENT_USER}:#{AGENT_USER} "$tmp"
    chmod 600 "$tmp"
    mv "$tmp" "$config"

    echo "rewrote MCP host paths: $host_prefix -> $guest_prefix"
  SHELL

  config.vm.provision "qwen-settings-paths",
    type: "shell",
    run: "always",
    upload_path: "/home/vagrant/vagrant-shell",
    inline: <<-SHELL
#!/bin/bash
    set -euo pipefail

    # Replace the guest's settings with the copy just uploaded from the host, if there
    # was one. Done ahead of the jq check so the copy still happens on a box whose main
    # provisioner has not yet installed jq.
    #
    # Root-owned and read-only, like ~/.claude/settings.json, so the agent cannot rewrite
    # its own approval mode or MCP servers in place. It owns ~/.qwen, though, so it can
    # still replace the file outright. Set on every run, so a file left agent-owned by an
    # earlier provision is brought into line too. Qwen cannot save changes made from inside
    # a session (such as /model) to a read-only file; qwen.sh's --model and the like do it.
    #
    # harden-agent-settings marks the file immutable, which would make the install, chown,
    # chmod and jq rewrite below fail even as root, so the flag is cleared first.
    chattr -i "#{AGENT_HOME}/.qwen/settings.json" 2>/dev/null || true
    if [ -s /home/vagrant/qwen-settings.json.upload ]; then
      install -d -o #{AGENT_USER} -g #{AGENT_USER} -m 700 "#{AGENT_HOME}/.qwen"
      install -o root -g root -m 444 \
        /home/vagrant/qwen-settings.json.upload "#{AGENT_HOME}/.qwen/settings.json"
      echo "copied qwen settings from "#{Shellwords.escape(qwen_settings_source.to_s)}
    fi
    rm -f /home/vagrant/qwen-settings.json.upload
    if [ -e "#{AGENT_HOME}/.qwen/settings.json" ]; then
      chown root:root "#{AGENT_HOME}/.qwen/settings.json"
      chmod 444 "#{AGENT_HOME}/.qwen/settings.json"
    fi

    command -v jq >/dev/null || { echo "jq is not installed yet; run the main provisioner first"; exit 1; }

    config=#{AGENT_HOME}/.qwen/settings.json
    [ -s "$config" ] || { echo "no $config to rewrite"; exit 0; }
    jq -e . "$config" >/dev/null 2>&1 || { echo "$config is not valid JSON; leaving it alone"; exit 0; }

    host_prefix=#{Shellwords.escape(HOST_HOME)}
    guest_prefix=#{AGENT_HOME}

    # No-op when host and guest share the same home directory name (e.g. a Linux
    # host also running as user "claude").
    [ "$host_prefix" = "$guest_prefix" ] && { echo "host and guest home are the same; skipping path rewrite"; exit 0; }

    tmp=$(mktemp "$config.XXXXXX")
    jq --arg host "$host_prefix" --arg guest "$guest_prefix" '
      def retarget: (. / $host) | join($guest);
      walk(if type == "string" then retarget else . end)
    ' "$config" > "$tmp"
    chown root:root "$tmp"
    chmod 444 "$tmp"
    mv "$tmp" "$config"

    echo "rewrote qwen settings host paths: $host_prefix -> $guest_prefix"
  SHELL

  config.vm.provision "claude-trust",
    type: "shell",
    run: "always",
    upload_path: "/home/vagrant/vagrant-shell",
    inline: <<-SHELL
#!/bin/bash
    set -euo pipefail

    command -v jq >/dev/null || { echo "jq is not installed yet; run the main provisioner first"; exit 1; }

    config=#{AGENT_HOME}/.claude.json
    [ -s "$config" ] || install -o #{AGENT_USER} -g #{AGENT_USER} -m 600 /dev/null "$config"
    jq -e . "$config" >/dev/null 2>&1 || printf '{}' > "$config"

    tmp=$(mktemp "$config.XXXXXX")
    jq '.projects["#{GUEST_CODE_DIR}"] =
          (.projects["#{GUEST_CODE_DIR}"] // {}) + {"hasTrustDialogAccepted": true}' \
      "$config" > "$tmp"
    chown #{AGENT_USER}:#{AGENT_USER} "$tmp"
    chmod 600 "$tmp"
    mv "$tmp" "$config"

    echo "trusted workspace: #{GUEST_CODE_DIR}"
  SHELL

  config.vm.provision "apparmor-bwrap",
    type: "shell",
    run: "always",
    upload_path: "/home/vagrant/vagrant-shell",
    inline: <<-SHELL
#!/bin/bash
    set -euo pipefail

    cat > /etc/apparmor.d/bwrap <<'PROFILE'
# This profile allows everything and only exists to give the
# application a name instead of having the label "unconfined"

abi <abi/4.0>,
include <tunables/global>

profile bwrap /usr/bin/bwrap flags=(unconfined) {
  userns,

  # Site-specific additions and overrides. See local/README for details.
  include if exists <local/bwrap>
}
PROFILE
    chown root:root /etc/apparmor.d/bwrap
    chmod 644 /etc/apparmor.d/bwrap

    apparmor_parser -r -W /etc/apparmor.d/bwrap

    # Fail provisioning loudly if the sandbox still cannot start, rather than
    # leaving the agent with a Bash tool that errors on every command. Probed as the
    # account that will actually run bwrap; this provisioner is ordered after the main
    # one, which is what creates it.
    sudo -u #{AGENT_USER} bwrap --ro-bind / / --unshare-net --dev /dev true
    echo "bwrap sandbox: OK (user namespace + loopback)"
  SHELL

  # Chromium's own sandbox needs unprivileged user namespaces too, which Ubuntu 24.04's
  # AppArmor restriction refuses to any binary without a profile allowing it, and Chromium
  # then aborts with "No usable sandbox!". This is the same unconfined-with-userns profile
  # as bwrap's, attached to the Playwright builds installed for the agent account. That
  # path is writable by the agent, so anything it puts there gets user namespaces as well,
  # which bwrap above already gives it.
  config.vm.provision "apparmor-chromium",
    type: "shell",
    run: "always",
    upload_path: "/home/vagrant/vagrant-shell",
    inline: <<-SHELL
#!/bin/bash
    set -euo pipefail

    cat > /etc/apparmor.d/playwright-chromium <<'PROFILE'
abi <abi/4.0>,
include <tunables/global>

profile playwright-chromium #{AGENT_HOME}/.cache/ms-playwright/chromium-*/chrome-linux*/chrome flags=(unconfined) {
  userns,

  include if exists <local/playwright-chromium>
}
PROFILE
    chown root:root /etc/apparmor.d/playwright-chromium
    chmod 644 /etc/apparmor.d/playwright-chromium

    apparmor_parser -r -W /etc/apparmor.d/playwright-chromium

    # A warning rather than a failure, since Chromium itself is optional.
    if sudo -u #{AGENT_USER} -H chromium --headless --disable-gpu --dump-dom about:blank >/dev/null 2>&1; then
      echo "chromium: OK (headless, sandboxed)"
    else
      echo "WARNING: chromium did not start headless; run it by hand in the guest to see why" >&2
    fi
  SHELL

  # By default every account can read every process's /proc/PID/cmdline, so the agent can
  # see the root-owned `agent-session --allow-domain ...` that launched it, and with it
  # the session's flags, and the command lines of anything root or vagrant runs (the
  # launchers' `vagrant ssh -c` edits among them). hidepid=2 hides other accounts'
  # processes from /proc entirely: the agent sees only its own. Root still sees all of
  # them, and so does the group named in gid=, which is how the few non-root daemons that
  # need to look at other accounts' processes keep working: polkitd checks the process
  # asking for authorization, and logind, which is root but runs without CAP_SYS_PTRACE,
  # looks up session processes. The fstab entry keeps the option across reboots; the
  # remount applies it now, and is repeated on every boot so a box that came up some
  # other way still gets it.
  config.vm.provision "proc-hidepid",
    type: "shell",
    run: "always",
    upload_path: "/home/vagrant/vagrant-shell",
    inline: <<-SHELL
#!/bin/bash
    set -euo pipefail

    getent group proc >/dev/null || groupadd --system proc
    proc_gid=$(getent group proc | cut -d: -f3)
    ! id -u polkitd >/dev/null 2>&1 || usermod -aG proc polkitd

    # Takes effect the next time logind starts; restarting it here could disturb the
    # ssh session this provisioner itself is running in.
    mkdir -p /etc/systemd/system/systemd-logind.service.d
    cat > /etc/systemd/system/systemd-logind.service.d/hidepid.conf <<'UNIT'
[Service]
SupplementaryGroups=proc
UNIT
    systemctl daemon-reload

    # The kernel takes gid= as a number only.
    opts="nosuid,nodev,noexec,hidepid=2,gid=$proc_gid"
    entry="proc /proc proc $opts 0 0"
    if ! grep -qxF "$entry" /etc/fstab; then
      tmp=$(mktemp /etc/fstab.XXXXXX)
      awk '$2 != "/proc"' /etc/fstab > "$tmp"
      echo "$entry" >> "$tmp"
      chmod 644 "$tmp"
      mv "$tmp" /etc/fstab
    fi

    mount -o remount,"$opts" /proc
    current=$(findmnt --noheadings -o OPTIONS /proc)
    case ",$current," in
      *,hidepid=2,*|*,hidepid=invisible,*) ;;
      *) echo "proc-hidepid: /proc is still mounted without hidepid ($current); the agent can read other accounts' command lines" >&2; exit 1 ;;
    esac
    echo "proc-hidepid: /proc mounted $current"

    # hidepid hides the agent's own `systemd --user` from it, which stops every container
    # from starting unless dockerd finds the busctl wrapper that "agent-proxy" installs.
    # Checked with the PATH dockerd is running with, and without starting a container, since
    # there may be no image to start one from.
    dockerd_pid=$(pgrep -u #{AGENT_USER} -x dockerd | head -n 1 || true)
    if [ -z "$dockerd_pid" ]; then
      echo "WARNING: the agent's rootless dockerd is not running, so whether its containers can start was not checked" >&2
    else
      dockerd_path=$(tr '\\0' '\\n' < "/proc/$dockerd_pid/environ" | sed -n 's/^PATH=//p')
      bus_status=$(sudo -u #{AGENT_USER} -H env \
        XDG_RUNTIME_DIR=#{AGENT_RUNTIME_DIR} \
        DBUS_SESSION_BUS_ADDRESS=unix:path=#{AGENT_RUNTIME_DIR}/bus \
        PATH="$dockerd_path" \
        busctl --user --no-pager status 2>/dev/null || true)
      case $bus_status in
        *OwnerUID=#{AGENT_UID}*) echo "rootless Docker: OK (runc can find the agent's systemd)" ;;
        *) echo "WARNING: runc cannot find the agent's systemd, so no container will start; run" \
             "'vagrant provision --provision-with agent-proxy' to install the busctl wrapper" >&2 ;;
      esac
    fi
  SHELL

  # Cron jobs run outside any agent session, so none of a session's controls apply to them:
  # the --disable-external-access firewall and the domain proxy are only up while a session
  # is, and a crontab outlives the session that wrote it. Left unrestricted, the agent
  # could schedule a job that runs later with the network open. When /etc/cron.allow
  # exists, only the accounts listed in it may use crontab, so it lists root alone. `at`
  # schedules jobs the same way and reads /etc/at.allow by the same rule, so it gets the
  # same treatment if it is installed. The allow files only stop new jobs from being
  # created, so anything the agent already scheduled is printed here, for the record, and
  # removed.
  config.vm.provision "cron-deny",
    type: "shell",
    run: "always",
    upload_path: "/home/vagrant/vagrant-shell",
    inline: <<-SHELL
#!/bin/bash
    set -euo pipefail

    printf 'root\\n' > /etc/cron.allow.new
    chown root:root /etc/cron.allow.new
    chmod 644 /etc/cron.allow.new
    mv /etc/cron.allow.new /etc/cron.allow

    crontab_file=/var/spool/cron/crontabs/#{AGENT_USER}
    if [ -e "$crontab_file" ]; then
      echo "cron-deny: removing a crontab #{AGENT_USER} had already installed:" >&2
      sed 's/^/  /' "$crontab_file" >&2
      rm -f "$crontab_file"
    fi

    if command -v at >/dev/null; then
      printf 'root\\n' > /etc/at.allow.new
      chown root:root /etc/at.allow.new
      chmod 644 /etc/at.allow.new
      mv /etc/at.allow.new /etc/at.allow
      # atq run as root lists every account's jobs, the owner in the last column.
      atq | awk -v user=#{AGENT_USER} '$NF == user { print $1 }' | while read -r job; do
        echo "cron-deny: removing at job $job that #{AGENT_USER} had already queued:" >&2
        at -c "$job" | tail -n 5 | sed 's/^/  /' >&2 || true
        atrm "$job"
      done
    fi

    # Checked rather than assumed: crontab -l exits non-zero both for "no crontab" and for
    # "not allowed", so the message is what tells them apart.
    if out=$(sudo -u #{AGENT_USER} crontab -l 2>&1) || ! grep -qi 'not allowed' <<< "$out"; then
      echo "cron-deny: #{AGENT_USER} can still use crontab ($out)" >&2
      exit 1
    fi
    echo "cron-deny: cron is denied to #{AGENT_USER} (/etc/cron.allow: $(paste -sd, /etc/cron.allow))"
  SHELL

  # Cleans out /tmp when the disk is filling up. /tmp is on the root filesystem, builds and
  # test runs leave a lot in it, and Ubuntu only removes what is 30 days old. A timer checks
  # every five minutes; below the threshold nothing is touched. Above it, the oldest files
  # go first, and it stops as soon as usage is back under the threshold. Nothing newer than
  # an hour is ever removed, so work in progress is mostly safe even when something other
  # than /tmp is what fills the disk.
  #
  # The deleting is left to systemd-tmpfiles because this is root removing files from a
  # directory the agent writes to: it does not follow symlinks, so the agent cannot swap
  # one in to have root delete something elsewhere, and it skips sockets that are in use.
  config.vm.provision "tmp-cleaner",
    type: "shell",
    run: "always",
    upload_path: "/home/vagrant/vagrant-shell",
    inline: <<-SHELL
#!/bin/bash
    set -euo pipefail

    cat > /usr/local/sbin/tmp-cleaner <<'SCRIPT'
#!/bin/bash
# Written by the tmp-cleaner provisioner; run by tmp-cleaner.timer.
set -euo pipefail

# Percentage of the filesystem's space, or of its inodes, at which cleaning starts.
threshold=85

usage() {
  df --output=pcent,ipcent /tmp | awk 'NR == 2 { s = $1 + 0; i = $2 + 0; print (s > i ? s : i) }'
}

before=$(usage)
[ "$before" -ge "$threshold" ] || exit 0

for age in 7d 1d 6h 1h; do
  # The x and X lines spare the private /tmp of running services, and the X11 and similar
  # socket directories, as Ubuntu's own rules do. %b is the current boot ID.
  systemd-tmpfiles --clean - <<RULES || echo "some files older than $age could not be removed" >&2
e /tmp - - - $age
x /tmp/systemd-private-%b-*
X /tmp/systemd-private-%b-*/tmp
x /tmp/.*-unix
RULES
  now=$(usage)
  echo "removed files older than $age from /tmp: usage was $before%, now $now%"
  [ "$now" -ge "$threshold" ] || exit 0
done

echo "usage is still $now% after cleaning /tmp; something else is filling the disk" >&2
SCRIPT
    chown root:root /usr/local/sbin/tmp-cleaner
    chmod 755 /usr/local/sbin/tmp-cleaner

    # No PrivateTmp here: the service has to see the real /tmp.
    cat > /etc/systemd/system/tmp-cleaner.service <<'UNIT'
[Unit]
Description=Clean out /tmp when the disk is getting full

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/tmp-cleaner
Nice=10
NoNewPrivileges=yes
ProtectSystem=full
ProtectHome=yes
PrivateNetwork=yes
UNIT

    cat > /etc/systemd/system/tmp-cleaner.timer <<'UNIT'
[Unit]
Description=Check every five minutes whether /tmp needs cleaning out

[Timer]
OnActiveSec=1min
OnUnitActiveSec=5min

[Install]
WantedBy=timers.target
UNIT

    chmod 644 /etc/systemd/system/tmp-cleaner.service /etc/systemd/system/tmp-cleaner.timer
    systemctl daemon-reload
    systemctl enable tmp-cleaner.timer
    systemctl restart tmp-cleaner.timer
  SHELL

  # Removes Docker's build cache and unused images when the disk is filling up.
  # Docker never removes images by itself. The threshold is lower than
  # tmp-cleaner's, so that things that can be rebuilt or pulled again go before files in
  # /tmp do. Containers, the images they use (stopped ones included) and volumes are never
  # touched, as those can hold data that exists nowhere else.
  #
  # Unused images go one at a time, the longest ago pulled or tagged first. Docker's own
  # `until` filter is no use for that: it goes by when an image was built, so one pulled a
  # minute ago can count as years old.
  #
  # The service runs as the agent, whose socket it is, but outside any agent session. So it
  # calls the API with curl rather than the docker CLI, which would run plugins from the
  # agent's ~/.docker, and it has no view of /home and no network.
  config.vm.provision "docker-cleaner",
    type: "shell",
    run: "always",
    upload_path: "/home/vagrant/vagrant-shell",
    inline: <<-SHELL
#!/bin/bash
    set -euo pipefail

    cat > /usr/local/sbin/docker-cleaner <<'SCRIPT'
#!/bin/bash
# Written by the docker-cleaner provisioner; run by docker-cleaner.timer.
set -euo pipefail

# Percentage of the root filesystem's space, or of its inodes, at which cleaning starts.
threshold=80
# Images pulled or tagged within this many seconds are kept.
min_age=3600
socket=#{AGENT_RUNTIME_DIR}/docker.sock

usage() {
  df --output=pcent,ipcent / | awk 'NR == 2 { s = $1 + 0; i = $2 + 0; print (s > i ? s : i) }'
}

# api METHOD PATH [CURL OPTION...]
api() {
  local method=$1 path=$2
  shift 2
  curl -q -fsS --max-time 600 --unix-socket "$socket" -X "$method" "$@" "http://localhost$path"
}

# Reports what a step did, and ends the run once usage is below the threshold.
check() {
  now=$(usage)
  echo "$1: usage was $before%, now $now%"
  [ "$now" -ge "$threshold" ] || exit 0
}

before=$(usage)
[ "$before" -ge "$threshold" ] || exit 0
[ -S "$socket" ] || { echo "usage is $before%, but Docker is not running" >&2; exit 0; }

for age in 24h 1h; do
  api POST "/build/prune?all=true" -G --data-urlencode "filters={\\"until\\":[\\"$age\\"]}" > /dev/null \
    || echo "could not prune the build cache" >&2
  check "removed build cache unused for $age"
done

api POST /images/prune -G --data-urlencode 'filters={"dangling":["true"],"until":["1h"]}' > /dev/null \
  || echo "could not prune untagged images" >&2
check "removed untagged images"

# Image IDs that a container, running or stopped, was created from.
used=$(api GET "/containers/json?all=true" | jq -r '.[].ImageID')
cutoff=$(( $(date +%s) - min_age ))

# One "TIME NAME" line for each tag of each unused image, or for its ID if it has no tag.
candidates=$(
  for id in $(api GET /images/json | jq -r '.[].Id'); do
    grep -qxF -- "$id" <<< "$used" && continue
    api GET "/images/$id/json" | jq -r --argjson cutoff "$cutoff" '
      (.Metadata.LastTagTime // "" | sub("[.][0-9]+"; "") | fromdateiso8601? // 0) as $tagged
      | select($tagged > 0 and $tagged < $cutoff)
      | (if (.RepoTags // []) == [] then [.Id] else .RepoTags end)[]
      | "\\($tagged) \\(.)"' || true
  done | sort -n
)

while read -r _ name; do
  [ -n "$name" ] || continue
  # Without force=true, Docker refuses to remove an image that a container uses.
  if api DELETE "/images/$name" > /dev/null; then
    check "removed unused image $name"
  else
    echo "could not remove image $name" >&2
  fi
done <<< "$candidates"

echo "usage is still $(usage)% after cleaning up Docker; something else is filling the disk" >&2
SCRIPT
    chown root:root /usr/local/sbin/docker-cleaner
    chmod 755 /usr/local/sbin/docker-cleaner

    # Not ProtectHome=yes, which would hide /run/user, and Docker's socket with it.
    cat > /etc/systemd/system/docker-cleaner.service <<'UNIT'
[Unit]
Description=Remove Docker build cache and unused images when the disk is getting full

[Service]
Type=oneshot
User=#{AGENT_USER}
ExecStart=/usr/local/sbin/docker-cleaner
Nice=10
NoNewPrivileges=yes
ProtectSystem=strict
InaccessiblePaths=/home
PrivateNetwork=yes
UNIT

    cat > /etc/systemd/system/docker-cleaner.timer <<'UNIT'
[Unit]
Description=Check every five minutes whether Docker needs cleaning up

[Timer]
OnActiveSec=1min
OnUnitActiveSec=5min

[Install]
WantedBy=timers.target
UNIT

    chmod 644 /etc/systemd/system/docker-cleaner.service /etc/systemd/system/docker-cleaner.timer
    systemctl daemon-reload
    systemctl enable docker-cleaner.timer
    systemctl restart docker-cleaner.timer
  SHELL

  # The agent's own settings and briefing files are root:root 0444, but they sit in
  # directories the agent owns (~/.claude, ~/.agents, ~/.qwen), and unlink and rename are
  # governed by write permission on the parent directory, not on the file. So the mode
  # bits only stop in-place edits: the agent can still delete each file or mv its own copy
  # over it. The directories cannot be handed to root, since both CLIs keep writing
  # sessions, projects and the like there. The ext2/3/4 immutable flag is the one control
  # that holds inside an agent-owned directory: the kernel refuses unlink, rename, link,
  # writes and metadata changes on the inode to everyone, root included, until someone
  # with CAP_LINUX_IMMUTABLE clears it. Steps above that rewrite these files clear the
  # flag first; this runs last, on every boot, so it is put back after all of them and
  # boxes provisioned before it existed get it on their next `vagrant up`.
  config.vm.provision "harden-agent-settings",
    type: "shell",
    run: "always",
    upload_path: "/home/vagrant/vagrant-shell",
    inline: <<-SHELL
#!/bin/bash
    set -euo pipefail

    files=(
      "#{AGENT_HOME}/.qwen/settings.json"
      "#{AGENT_HOME}/.claude/settings.json"
      "#{AGENT_HOME}/.claude/CLAUDE.md"
      "#{AGENT_HOME}/.agents/AGENTS.md"
    )

    if ! command -v chattr >/dev/null || ! command -v lsattr >/dev/null; then
      echo "WARNING: harden-agent-settings: chattr/lsattr are not installed; agent settings files are NOT immutable and the agent can replace them" >&2
      exit 0
    fi

    for f in "${files[@]}"; do
      # Regular files only: never a directory, and never through a symlink.
      if [ -L "$f" ] || { [ -e "$f" ] && [ ! -f "$f" ]; }; then
        echo "harden-agent-settings: $f is not a regular file; refusing to touch it" >&2
        exit 1
      fi
      [ -f "$f" ] || { echo "harden-agent-settings: $f not present; skipping"; continue; }

      # Checked per file rather than for / alone, in case /home is a separate mount.
      fstype=$(findmnt --noheadings -o FSTYPE --target "$f")
      case "$fstype" in
        ext2|ext3|ext4) ;;
        *)
          echo "WARNING: harden-agent-settings: $f is on $fstype, which this provisioner does not set the immutable flag on; the agent can replace it" >&2
          continue
          ;;
      esac

      chattr +i "$f" || { echo "harden-agent-settings: chattr +i failed on $f ($fstype); the agent could replace it" >&2; exit 1; }
      flags=$(lsattr "$f" | awk '{print $1}')
      [[ "$flags" == *i* ]] || { echo "harden-agent-settings: $f is still not immutable after chattr +i (flags: $flags)" >&2; exit 1; }
      lsattr "$f"
    done
  SHELL
end
