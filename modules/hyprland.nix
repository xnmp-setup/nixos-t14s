{ pkgs, ... }:
let
  # Not in nixpkgs — built from source, see pkgs/pam_pwdfile.nix for provenance.
  pam_pwdfile = pkgs.callPackage ../pkgs/pam_pwdfile.nix { };
in
{
  # Hyprland session + portals. Your actual hypr config (keybinds, scratchpad
  # scripts, session save/restore) comes from chezmoi — this just provides the
  # compositor and the tools it calls.
  programs.hyprland.enable = true;
  programs.hyprlock.enable = true; # you use hyprlock; the module wires up PAM

  # Unlock hyprlock with a short PIN instead of the full account password.
  #
  # order 11500 places this ahead of pam_unix (11700) and `sufficient` means a
  # matching PIN unlocks immediately, while a non-match falls through to the
  # normal password — so a missing or malformed /etc/pinfile degrades to the
  # password prompt and cannot lock you out.
  #
  # Scoped to hyprlock ONLY. It is deliberately not added to login, sudo, or
  # sshd: the PIN is a weaker secret and must not become a path to root or to a
  # remote shell.
  #
  # /etc/pinfile is intentionally NOT declared in Nix — environment.etc copies
  # file contents into the world-readable /nix/store. Create it out of band:
  #   printf 'chong:%s\n' "$(mkpasswd -m sha-512)" | sudo tee /etc/pinfile
  #   sudo chown chong:users /etc/pinfile && sudo chmod 400 /etc/pinfile
  #
  # Ownership is chong, NOT root, and this is load-bearing. hyprlock is not
  # setuid — it runs as uid 1000 — so pam_pwdfile open()s this file as chong.
  # Root-owned 0600 yields "couldn't open password file" in the journal and a
  # silent fallthrough to the password prompt. (pam_unix survives the same
  # situation only because it shells out to the setuid unix_chkpwd helper to
  # read /etc/shadow; pam_pwdfile has no equivalent.)
  #
  # Consequence, accepted deliberately: the PIN hash is readable by your own
  # uid, so anything running as chong can brute-force a short PIN offline. That
  # is unavoidable for an unprivileged lock screen reading a flat file. It still
  # holds against the actual threat here — someone at the keyboard of a locked
  # session — but it is strictly weaker than pam_unix, which is why this is
  # confined to hyprlock.
  security.pam.services.hyprlock.rules.auth.pwdfile = {
    order = 11500;
    control = "sufficient";
    modulePath = "${pam_pwdfile}/lib/security/pam_pwdfile.so";
    # pwdfile= is the only argument wanted. sha-512 hashes are handled by the
    # system crypt_r by default (bigcrypt and broken-md5 are the only formats
    # upstream disables). Note the module also accepts `nodelay`, which removes
    # PAM's delay on auth failure — deliberately NOT set, since that delay is
    # the main thing slowing brute-force against a secret this short.
    args = [ "pwdfile=/etc/pinfile" ];
  };

  # Rate-limit PIN guessing with pam_faillock. The pwdfile delay above only
  # slows each individual attempt; this caps the total. After `deny` consecutive
  # failures the lock screen refuses ALL credentials — PIN and password alike —
  # for `unlock_time` seconds. That matters because with LUKS auto-unlocking at
  # boot (TPM2), this lock screen is the primary gate against someone who powers
  # on a stolen laptop, and the PIN is a low-entropy secret.
  #
  # Scoped to hyprlock, like the PIN itself — never login/sudo/sshd. The tally
  # lives in /run/faillock (tmpfs), so a reboot clears any lockout; that is fine,
  # since after a reboot an attacker faces the boot/LUKS gate anyway.
  #
  # Lock yourself out? Switch to a TTY (Ctrl+Alt+F2), log in with your account
  # password, and run `faillock --user chong --reset` — or just wait out
  # unlock_time. TTY/sudo/ssh never include faillock, so this is always reachable.
  #
  # Three integration points, mirroring the pam_faillock(8) reference config:
  #   preauth  — refuse when the tally is already over the limit. With `required`
  #              (not `requisite`) the rest of the stack still runs, so the denial
  #              lands after the prompt, not before it — matches the reference.
  #   authfail (after both auth modules) — record a failure
  #   account  — clear the tally on success. Required here specifically because
  #     pwdfile and pam_unix are both `sufficient`: a correct PIN short-circuits
  #     the auth stack before any auth-phase success handler could run, but the
  #     account phase always runs after a successful auth, so the reset lands.
  security.pam.services.hyprlock.rules.auth.faillock-preauth = {
    order = 11400; # ahead of pwdfile (11500) and pam_unix (11700)
    control = "required";
    modulePath = "${pkgs.pam}/lib/security/pam_faillock.so";
    args = [ "preauth" "deny=5" "unlock_time=300" ];
  };
  security.pam.services.hyprlock.rules.auth.faillock-authfail = {
    order = 12000; # after pam_unix (11700), before pam_deny (12500)
    control = "[default=die]";
    modulePath = "${pkgs.pam}/lib/security/pam_faillock.so";
    args = [ "authfail" "deny=5" "unlock_time=300" ];
  };
  security.pam.services.hyprlock.rules.account.faillock = {
    order = 11100;
    control = "required";
    modulePath = "${pkgs.pam}/lib/security/pam_faillock.so";
  };

  # Without this the block above is a silent no-op. pam_faillock opens the
  # per-user tally with O_CREAT but never mkdir()s the parent, and linux-pam
  # ships no tmpfiles rule, so /run/faillock simply does not exist. The
  # conventional root:root 0755 dir (created by a root login transaction) is
  # useless here: hyprlock runs as uid 1000, is not setuid, and faillock is
  # scoped to hyprlock alone — no privileged transaction ever creates it. Absent
  # a writable dir, open_tally() returns EACCES and authfail silently returns
  # PAM_SUCCESS: the counter stays 0, deny=5 is never reached, and guessing is
  # unlimited while *looking* rate-limited.
  #
  # So create it owned by chong. Tradeoff, accepted: a process running as chong
  # can reset its own tally — no worse than the PIN hash already being readable
  # by chong (see the pwdfile note above), and the threat is someone at a
  # *locked* keyboard with no shell. On tmpfs, so lockouts also clear on reboot.
  # After rebuild, verify empirically: 5 wrong PINs must actually lock the screen.
  systemd.tmpfiles.rules = [ "d /run/faillock 0700 chong users -" ];

  # GPU / Wayland acceleration for the Radeon 680M (amdgpu + RADV via mesa).
  hardware.graphics = {
    enable = true;
    extraPackages = with pkgs; [
      libva-utils # `vainfo` to confirm HW video decode (mesa/radeonsi provides the driver)
    ];
  };

  xdg.portal = {
    enable = true;
    extraPortals = [ pkgs.xdg-desktop-portal-gtk ];
  };

  environment.sessionVariables = {
    NIXOS_OZONE_WL = "1"; # Electron/Chromium (Claude Code env, Chrome) on native Wayland
    MOZ_ENABLE_WAYLAND = "1";

    # Without an XCURSOR theme on XCURSOR_PATH, Hyprland falls back to its own
    # compiled-in cursor — the blue teardrop — rather than to anything resembling
    # a normal pointer. Nothing was installed, so that fallback was all there was.
    # adwaita-icon-theme (below) puts Adwaita on the path; this selects it.
    XCURSOR_THEME = "Adwaita";
    XCURSOR_SIZE = "24";
  };

  # hyprland.conf runs `gnome-keyring-daemon --start --components=secrets`;
  # the module ships the package and wires up PAM unlock-on-login.
  services.gnome.gnome-keyring.enable = true;

  # File manager (matches your Thunar + plugins setup here).
  programs.thunar = {
    enable = true;
    plugins = with pkgs; [ thunar-archive-plugin thunar-volman ];
  };
  services.gvfs.enable = true;  # without this Thunar cannot mount USB drives or use trash
  services.tumbler.enable = true; # thumbnails

  # The shared Hyprland config starts this only on machines with a battery.
  # Applying the shader before native output cloning keeps laptop mirrors
  # color-matched; the timer reapplies the configured 19:00-07:00 schedule.
  systemd.user.services.hyprshade = {
    description = "Apply scheduled Hyprland screen shader";
    path = [ pkgs.hyprland ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.hyprshade}/bin/hyprshade auto";
    };
  };
  systemd.user.timers.hyprshade = {
    description = "Apply Hyprland screen shader on schedule";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = [ "*-*-* 07:00:00" "*-*-* 19:00:00" ];
      Persistent = true;
      Unit = "hyprshade.service";
    };
  };

  # Your Wayland toolkit — reflects what's installed on your desktop.
  environment.systemPackages = with pkgs; [
    # Status bar runtime. This is the engine only: the QML that actually draws
    # the bar lives outside this repo, in the quickshell-statusbar git repo that
    # chezmoi clones to ~/.local/share/quickshell-statusbar and symlinks to
    # ~/.config/quickshell/statusbar.
    #
    # Both halves are required and they fail differently. Without the checkout
    # there is no bar and `qs` exits; without this package the hyprland.lua
    # autostart (`qs -c statusbar`) hits a command that does not exist, and
    # since Hyprland's exec is fire-and-forget that failure is *completely
    # silent* — no error, no log line, just a desktop with no bar and no clue
    # why. That is exactly how it was missed for as long as it was.
    #
    # Ships both `qs` and `quickshell`; the config invokes `qs`.
    quickshell
    waybar        # predecessor to the quickshell bar above, not autostarted
    wofi          # fallback launcher
    vicinae       # your actual launcher — it IS in nixpkgs now; the README's
                  # "not packaged, bring your own" note was stale.
    # Screenshots: hyprshot only. hyprland.conf:130 binds
    #   $mainMod SHIFT, S -> hyprshot -m region --clipboard-only
    # and the nixpkgs wrapper already carries grim, slurp, wl-clipboard, jq and
    # libnotify, so that keybind works with nothing else installed. flameshot is on
    # the desktop but unused, and is deliberately not carried over.
    # Cursor theme. Provides share/icons/Adwaita/cursors, picked up via
    # XCURSOR_PATH (which already covers /run/current-system/sw/share/icons).
    # Selected by XCURSOR_THEME above — installing alone is not enough.
    adwaita-icon-theme
    hyprpaper     # wallpaper (you use this, not swww)
    hyprshot      # screenshots (you use this, not grim/slurp)
    wl-clipboard
    brightnessctl playerctl
    hyprshade     # pre-clone night-light for native mirrored outputs
    gammastep     # kept: the conf has a commented gammastep fallback line
    imv           # image viewer
    # polkit authentication agent. security.polkit is only the daemon; Hyprland
    # starts no agent of its own, so without this every GUI privilege prompt
    # (Thunar mounting a drive, fwupd, NetworkManager) fails silently.
    # Needs `exec-once = systemctl --user start hyprpolkitagent` in your chezmoi hypr config.
    hyprpolkitagent
    # F7 scratchpad app (same 2.0.11 as the desktop's ytmdesktop-bin). The wrapper
    # matches Arch's binary name, which the hyprland.conf bind invokes.
    ytmdesktop
    (writeShellScriptBin "youtube-music-desktop-app" ''exec ${ytmdesktop}/bin/ytmdesktop "$@"'')
    # Notification daemon. Until this there was none at all, so every desktop
    # notification on this machine went nowhere — including hyprctl notify, which
    # is the obvious channel for a script to report that it failed.
    #
    # Deliberately NOT autostarted, unlike quickshell above. mako ships a D-Bus
    # service claiming org.freedesktop.Notifications that delegates to its own
    # systemd user unit, so the session bus starts it on the first notification
    # and never runs it on a machine that sends none. NixOS finds both files
    # because systemPackages land on the unit and D-Bus search paths — the same
    # route hyprpolkitagent already relies on.
    #
    # The one prerequisite is that the user bus knows WAYLAND_DISPLAY, or
    # activation starts a daemon with no display to draw on. hyprland.lua
    # already handles that with dbus-update-activation-environment at startup.
    #
    # Unconfigured for now: no ~/.config/mako/config, so this is upstream
    # defaults (top-right, 5s timeout). Style it via chezmoi when it matters.
    mako
  ];
}
