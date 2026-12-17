# =============================================================================
# GitHub Actions runners: this PC runs CI for jad617's private repos, instead
# of GitHub's machines (a private repo on GitHub Free has 2,000 minutes a month).
#
# A personal account can't share one runner across repos (only an organization
# can), so there is one runner per repo, all from the list below. Each is a
# systemd service, github-runner-<repo>, as the unprivileged user github-runner
# (no access to /home), and can use Docker (security scans run in containers).
# Jobs work on disk, in /var/lib/github-runner-work/<repo> — not in the
# default /run, which is in RAM (a run filled 3 GB of it).
#
# Public repos are left out on purpose: their CI is free on GitHub, and a
# runner there would let anyone's pull request run code on this PC.
#
# Adding a repo: add it to `repos`, nixos-sync, then github-runner-register
# (nixos/bin) — it puts a one-hour registration token in /etc/github-runners/.
# Once registered, a runner keeps its own credentials; the token isn't reused.
#
# This PC is CI's default, GitHub's machines the fallback: every 2 minutes,
# while a repo's runner is online on GitHub, github-runner-heartbeat stamps the
# time in that repo's variable RUNNER_ALIVE_AT (with the user's gh login). A
# workflow's first job, on GitHub's machines, sends the rest here if that stamp
# is under 5 minutes old, and to GitHub's machines otherwise (PC off, asleep,
# offline, runner down). To send CI to GitHub's machines on purpose:
#   sudo systemctl stop github-runner-heartbeat.timer
# =============================================================================
{ pkgs, lib, ... }:
let
  owner = "jad617";
  user  = "YOUR_USERNAME";   # its gh login reports the runners alive (below)
  repos = [ "envelope-events" "goal-tracker" ];
  # Runners per repo: a workflow's jobs run side by side (a security scan's
  # four at once, a deploy beside them) instead of one after another. Each is
  # its own service, github-runner-<repo>-<n>, with its own work folder.
  replicas = 2;
  instances = lib.concatMap (repo: map (n: { inherit repo n; id = "${repo}-${toString n}"; })
    (lib.range 1 replicas)) repos;
in {
  # Everything CI runs shares one capped group, ci.slice, so the desktop
  # keeps working while it does: the runners, and the Docker containers they
  # start (cgroup-parent; Docker is here only for CI). At most 4 of the 12
  # cores and 5 GB of the 15 GB of RAM (slowed from 4 GB), and the desktop
  # wins any contest for CPU or disk (weight 20 against 100). 8 cores and
  # 9 GB weren't enough: RAM filled, the encrypted disk took the overflow
  # and the load passed 100.
  systemd.slices.ci = {
    description = "GitHub Actions jobs, capped";
    sliceConfig = {
      CPUQuota   = "400%";
      CPUWeight  = 20;
      IOWeight   = 20;
      MemoryHigh = "4G";
      MemoryMax  = "5G";
      TasksMax   = 8192;
    };
  };
  virtualisation.docker = {
    enable = true;
    daemon.settings."cgroup-parent" = "ci.slice";
  };

  services.github-runners = lib.listToAttrs (map ({ repo, n, id }: lib.nameValuePair id {
    enable          = true;
    url             = "https://github.com/${owner}/${repo}";
    name            = "hashirama-${id}";
    # One registration token per repo serves all its runners.
    tokenFile       = "/etc/github-runners/${repo}.token";
    tokenType       = "registration";
    replace         = true;
    # Workflows pick this PC with runs-on: hashirama (the repo's RUNNER variable).
    extraLabels     = [ "hashirama" ];
    # What GitHub's Ubuntu machines have that the workflows call; setup-go,
    # setup-node, setup-terraform and Playwright download their own, which
    # run through nix-ld (configuration.nix).
    extraPackages = with pkgs; [
      docker awscli2 jq curl wget zip unzip gnumake gnutar gzip xz git
      # python312: Prowler (weekly scans) supports Python 3.9–3.12 only.
      python3 python312 openssl which file findutils gnugrep gnused gawk diffutils
      procps chromium
    ];
    extraEnvironment = {
      # Browser tests at most 2 at a time here (envelope's run.js reads it).
      UITEST_JOBS = "2";
      # nix-ld for prebuilt binaries in the service (sessions get these from
      # programs.nix-ld; a systemd service doesn't).
      NIX_LD              = "/run/current-system/sw/share/nix-ld/lib/ld.so";
      NIX_LD_LIBRARY_PATH = "/run/current-system/sw/share/nix-ld/lib";
    };
    # The service blocks privileged system calls; Chromium (the browser
    # tests) calls capset to drop its own capabilities, and its pages crash
    # without it. That one call is let through; the rest stay blocked.
    serviceOverrides = {
      SystemCallFilter = [ "capset" ];
      Slice = "ci.slice";
    };
    user    = "github-runner";
    group   = "github-runner";
    workDir = "/var/lib/github-runner-work/${id}";
  }) instances);

  users.users.github-runner = {
    isSystemUser = true;
    group        = "github-runner";
    extraGroups  = [ "docker" ];
    home         = "/var/lib/github-runner-work";
  };
  users.groups.github-runner = { };
  systemd.tmpfiles.rules = [ "d /var/lib/github-runner-work 0750 github-runner github-runner -" ]
    ++ map (i: "d /var/lib/github-runner-work/${i.id} 0750 github-runner github-runner -") instances;

  # The heartbeat: "this PC's runner for <repo> is up", for each repo.
  systemd.services.github-runner-heartbeat = {
    description = "Tell GitHub this PC's Actions runners are up (RUNNER_ALIVE_AT)";
    serviceConfig = { Type = "oneshot"; User = user; };
    environment.HOME = "/home/${user}";
    path = with pkgs; [ gh coreutils systemd ];
    script = ''
      # Up while at least one of its runners is online on GitHub.
      for repo in ${toString repos}; do
        online=$(gh api "repos/${owner}/$repo/actions/runners" \
          --jq "[.runners[] | select((.name | startswith(\"hashirama-$repo-\")) and .status == \"online\")] | length" || echo 0)
        if [ "''${online:-0}" -gt 0 ]; then
          gh variable set RUNNER_ALIVE_AT --body "$(date +%s)" -R "${owner}/$repo" || true
        fi
      done
    '';
  };
  systemd.timers.github-runner-heartbeat = {
    wantedBy    = [ "timers.target" ];
    timerConfig = { OnBootSec = "30s"; OnUnitActiveSec = "2min"; };
  };
}
