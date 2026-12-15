# =============================================================================
# GitHub Actions runners: this PC runs CI for jad617's private repos, instead
# of GitHub's machines (a private repo on GitHub Free has 2,000 minutes a month).
#
# A personal account can't share one runner across repos (only an organization
# can), so there is one runner per repo, all from the list below. Each is a
# systemd service, github-runner-<repo>, as its own unprivileged user (no access
# to /home), and can use Docker (security scans run in containers).
#
# Public repos are left out on purpose: their CI is free on GitHub, and a
# runner there would let anyone's pull request run code on this PC.
#
# Adding a repo: add it to `repos`, nixos-sync, then github-runner-register
# (nixos/bin) — it puts a one-hour registration token in /etc/github-runners/.
# Once registered, a runner keeps its own credentials; the token isn't reused.
# =============================================================================
{ pkgs, lib, ... }:
let
  owner = "jad617";
  repos = [ "envelope-events" "goal-tracker" ];
in {
  virtualisation.docker.enable = true;

  services.github-runners = lib.genAttrs repos (repo: {
    enable          = true;
    url             = "https://github.com/${owner}/${repo}";
    name            = "hashirama-${repo}";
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
      python3 openssl which file findutils gnugrep gnused gawk diffutils
      procps chromium
    ];
    extraEnvironment = {
      # nix-ld for prebuilt binaries in the service (sessions get these from
      # programs.nix-ld; a systemd service doesn't).
      NIX_LD              = "/run/current-system/sw/share/nix-ld/lib/ld.so";
      NIX_LD_LIBRARY_PATH = "/run/current-system/sw/share/nix-ld/lib";
    };
    serviceOverrides = {
      SupplementaryGroups = [ "docker" ];
    };
  });
}
