{ inputs, lib, pkgs, ... }:

# Rex (superlogical.com), the terminal multiplexer that Rex Rune (dev.nix)
# attaches to. Rex Rune is only a client: without a server it shows "Host
# unavailable · No such file or directory" because no socket exists.
#
# Uses the vendor's flake (prebuilt, proprietary binary patched for NixOS).
# Its NixOS module runs a *shared* server under a `rex` system account; on a
# single-user machine the documented setup is a *personal* server running as
# your own account, which the vendor ships only as a home-manager module. This
# repo has no home-manager, so the same user unit is declared here, mirroring
# that module's systemd.user.services.rex (home-manager-module.nix in the flake).
let
  rex = inputs.rex.packages.${pkgs.stdenv.hostPlatform.system}.rex;
in
{
  environment.systemPackages = [ rex ];

  # Rex's ssh guard: inside a Rex terminal, ssh announces xterm-256color to
  # hosts that lack the xterm-rex terminfo entry. Same wiring as the vendor's
  # NixOS module; NixOS never reads /etc/ssh/ssh_config.d.
  programs.ssh.extraConfig = lib.mkAfter ''
    Include ${rex}/share/rex/ssh_config.d/50-rex.conf
  '';

  # Personal server. Starts with the user session; sessions end at logout
  # unless lingering is on (`loginctl enable-linger`), which is left to you.
  # No --listen/--state-dir: the user manager sets XDG_RUNTIME_DIR, so the
  # server uses the same socket every `rex` command and Rex Rune look for.
  systemd.user.services.rex = {
    description = "Rex Server";
    documentation = [ "https://superlogical.com" ];
    after = [ "network-online.target" ];
    wantedBy = [ "default.target" ];
    # A restart ends every session; never restart it on nixos-rebuild switch.
    restartIfChanged = false;
    environment = {
      # NixOS gives user units a minimal PATH (coreutils/grep/sed/systemd);
      # the vendor's home-manager unit inherits the session's instead. Rex
      # runs your terminals and helpers (ssh, shells), so use the NixOS
      # session PATH. %u/%h are systemd specifiers for the user and home.
      PATH = lib.mkForce (lib.concatStringsSep ":" [
        "/run/wrappers/bin"
        "%h/.nix-profile/bin"
        "/etc/profiles/per-user/%u/bin"
        "/nix/var/nix/profiles/default/bin"
        "/run/current-system/sw/bin"
      ]);
      TERMINFO_DIRS = "${rex}/share/terminfo:";
      # Go refuses to start on removed GODEBUG values a session may export.
      GODEBUG = "";
      # Safe only together with Delegate below: per-terminal cgroups.
      REX_CGROUP_DELEGATED = "1";
    };
    serviceConfig = {
      Type = "notify";
      NotifyAccess = "main";
      ExecStart = "${lib.getExe rex} server run";
      Restart = "on-failure";
      RestartSec = "5s";
      # SIGTERM the server alone so it saves sessions before terminals close.
      KillMode = "mixed";
      # One terminal's OOM kill must not take down the whole server.
      OOMPolicy = "continue";
      OOMScoreAdjust = 0;
      Delegate = true;
      DelegateSubgroup = "server";
    };
  };
}
