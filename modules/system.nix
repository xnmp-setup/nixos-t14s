{ pkgs, lib, ... }:
let
  # CPU-intensive subprocesses spawned from an interactive terminal inherit the
  # terminal's elevated priority until Ananicy applies a more specific rule.
  # Keep this list to executables whose useful work is intrinsically batch-like;
  # editors, language servers, and terminal frontends must remain interactive.
  batchBuildProcesses = [
    "cargo"
    "rustc"
    "cc1"
    "cc1plus"
    "clang"
    "clang++"
    "ld"
    "ld.lld"
    "lld"
    "mold"
  ];

  # Records when a sudo password was last *typed*, for the lock-screen rule
  # further down. Run by pam_exec from sudo's auth stack, which sudo only
  # reaches when it decides to prompt — a run served from a valid timestamp
  # skips PAM auth entirely — so this file's mtime is authentication time.
  # (sudo's own /run/sudo/ts record is no good for this: it is refreshed on
  # every successful sudo, so it answers "when did you last *use* sudo".)
  #
  # `: >` rather than touch: PAM gives the helper no useful PATH, and this way
  # the stamp needs no runtime closure at all. umask leaves it root-owned 0644
  # under root-owned /run — readable by the lock script, writable by nobody but
  # root, so the rule below cannot be defeated by forging the mtime.
  sudoAuthStamp = pkgs.writeShellScript "sudo-auth-stamp" ''
    [ "$PAM_TYPE" = "auth" ] || exit 0
    umask 022
    : > "/run/sudo-auth-stamp.''${PAM_USER:-unknown}"
  '';
in
{
  # --- Boot ---
  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  # Secure Boot (lanzaboote) was evaluated and deliberately NOT adopted. The
  # whole point of it here was to make a TPM2 PCR-7 binding trustworthy so LUKS
  # could auto-unlock without a passphrase. Keeping the passphrase is the
  # stronger position: the disk key exists only in your head, so a stolen laptop
  # yields nothing, whereas TPM auto-unlock hands the key to hardware an
  # attacker physically owns.
  #
  # Accepted residual risk: /boot is unencrypted and unsigned, so an attacker
  # with repeated physical access could backdoor the initrd to capture the
  # passphrase (evil maid). That is the ONLY thing Secure Boot would have bought
  # here, and it is a targeted two-visit attack, not opportunistic theft.
  #
  # To revisit: `boot.lanzaboote = { enable = true; pkiBundle = "/var/lib/sbctl"; }`
  # plus `systemd-boot.enable = lib.mkForce false` (they collide on
  # system.build.installBootLoader). The flake input and sbctl stay for that; the
  # keys already exist in /var/lib/sbctl. Note the first lanzaboote install GCs
  # /boot/EFI/nixos and orphans the old loader entries, so a live USB is
  # mandatory before that reboot — there is no unsigned fallback afterwards.

  # Stage 1 is the systemd initrd. It is the prerequisite for TPM2-backed
  # LUKS auto-unlock: only systemd-cryptsetup honours the `tpm2-device=`
  # crypttab option. nixpkgs (2026-12) removed the scripted initrd, so the
  # former `boot.initrd.systemd.enable = true` is now the only mode and the
  # option is an error if set. Keep legacy hooks (postDeviceCommands /
  # preLVMCommands) out of this config: they no longer exist.

  # Failsafe for the systemd-initrd switch: force the internal (PS/2) keyboard's
  # modules into the initrd so the LUKS passphrase prompt is always typable.
  # Both initrd variants normally coldplug these via udev; this removes the one
  # empirically-unverified risk of the switch — a passphrase prompt appearing
  # with a dead keyboard. Merges with the list in hardware-configuration.nix and
  # costs nothing when the modules are already loaded.
  boot.initrd.availableKernelModules = [ "atkbd" "i8042" "serio_raw" ];

  # Always show the boot menu for 10s. If the new initrd ever misbehaves, the
  # previous (known-good) generation is one keypress away — and this menu runs in
  # firmware before Linux, so its keyboard works even when the initrd's does not.
  boot.loader.timeout = 10;

  # Deliberately the nixpkgs default kernel, NOT linuxPackages_latest. Rembrandt
  # (Radeon 680M) has been fully supported since ~5.17, so tracking mainline buys
  # nothing here and costs out-of-tree module breakage on a laptop with no fallback OS.
  # boot.kernelPackages = pkgs.linuxPackages_6_18; # pin explicitly if you ever need to

  # Panel Self Refresh on this model causes flicker, corruption, and post-suspend
  # `flip_done timed out` freezes. Still open upstream (drm/amd#2735). Drop this
  # param and rebuild if a future kernel fixes it — it costs a little idle power.
  boot.kernelParams = [ "amdgpu.dcdebugmask=0x10" ];

  # Wi-Fi/GPU/Bluetooth firmware + AMD microcode. The generated hardware-configuration.nix
  # normally brings this in via not-detected.nix, but it is far too important to inherit
  # implicitly: without it there is no Wi-Fi on first boot, and no Ethernet port to fall
  # back on.
  hardware.enableRedistributableFirmware = true;

  # 8GB swapfile. Declared here rather than created by hand at install time, because
  # `nixos-generate-config` deliberately ignores swap *files* and would silently leave
  # the system with no swap at all. NixOS creates the file on activation.
  swapDevices = [ { device = "/.swapfile"; size = 8192; } ];

  services.fstrim.enable = true; # NVMe longevity

  # --- Networking ---
  networking.networkmanager.enable = true;
  # Mesh VPN. Authenticate once after the first rebuild with `sudo tailscale up`;
  # the login persists in /var/lib/tailscale.
  services.tailscale = {
    enable = true;
    openFirewall = true; # UDP port for direct peer connections instead of DERP relays
    useRoutingFeatures = "client"; # loose rp_filter, needed for exit nodes / subnet routes
  };
  hardware.bluetooth.enable = true;

  # --- Locale / time (adjust to where you actually are) ---
  time.timeZone = "Australia/Sydney";
  i18n.defaultLocale = "en_AU.UTF-8";
  console.keyMap = "us";

  # --- Audio (PipeWire) ---
  security.rtkit.enable = true;
  services.pipewire = {
    enable = true;
    alsa.enable = true;
    pulse.enable = true;
    wireplumber.enable = true;
  };

  # --- Battery & thermals: matters for working away from a wall socket ---
  # Required: since TLP 1.6.0, TLP silently skips BOTH the platform-profile and
  # charge-threshold settings below if power-profiles-daemon is running.
  services.power-profiles-daemon.enable = false;
  services.tlp = {
    enable = true;
    settings = {
      # On AMD the platform profile IS the power-management path — setting
      # CPU_ENERGY_PERF_POLICY_* alongside it means the two stomp on each other
      # (see TLP's ppd FAQ). Platform profile only, deliberately.
      PLATFORM_PROFILE_ON_BAT = "low-power";
      PLATFORM_PROFILE_ON_AC = "performance";
      # Protect a used battery: only charge 75%->85% for daily desk use.
      # For a long day out run `sudo tlp fullcharge` — one-shot, no rebuild, and
      # TLP restores these thresholds by itself on the next unplug. Do NOT "just set
      # STOP to 100": on ThinkPads that *disables* the threshold rather than
      # setting a 100% target.
      #
      # These are a hysteresis band, not a target: charging stops at STOP and does
      # not resume until the level falls below START. A wide band (this was 40->80)
      # spares the charger constant small top-ups, but leaves the charge on unplug
      # anywhere in it — grabbing the laptop at the wrong moment gave 41%. Narrow
      # is the trade the other way: more top-up cycles, but a predictable ~75%+
      # whenever it comes off the wall.
      START_CHARGE_THRESH_BAT0 = 75;
      STOP_CHARGE_THRESH_BAT0 = 85;
    };
  };

  # Spurious wakeups from the touchpad drain the battery in a closed bag.
  services.udev.extraRules = ''
    KERNEL=="i2c-SYNA8018:00", SUBSYSTEM=="i2c", ATTR{power/wakeup}="disabled"
  '';

  services.fwupd.enable = true; # ThinkPad firmware updates from Linux

  # SSH in from the desktop, key-only. Note the TP-Link router blocks wired->wireless
  # traffic (AP isolation), so the desktop cannot connect directly; from the laptop run
  #   ssh -R 2222:localhost:22 chong@<desktop-ip>
  # and the desktop then reaches this machine via `ssh -p 2222 chong@localhost`.
  services.openssh = {
    enable = true;
    settings = {
      PasswordAuthentication = false;
      PermitRootLogin = "no";
    };
  };

  # Auto-renice/ionice processes by rules, same as the Arch desktop's ananicy-cpp.
  # The CachyOS ruleset is the maintained rules companion for ananicy-cpp.
  services.ananicy = {
    enable = true;
    package = pkgs.ananicy-cpp;
    rulesProvider = pkgs.ananicy-rules-cachyos;
    extraRules =
      map (name: {
        inherit name;
        type = "BG_CPUIO";
      }) batchBuildProcesses
      ++ [
        # Vitest changes argv[0], so the ruleset's exact `node` rule no longer
        # matches its workers. The periodic scan catches the renamed workers.
        {
          name = "vitest-worker";
          name_regex = ''^node \(vitest [0-9]+\)$'';
          type = "BG_CPUIO";
        }
      ];
  };

  # Fingerprint reader (T14s has one) — uncomment to enable:
  # services.fprintd.enable = true;

  # --- File sync between this laptop and your desktop ---
  services.syncthing = {
    enable = true;
    user = "chong";
    # Running as a normal user: the default /var/lib/syncthing is not writable by
    # chong, and the unit crash-loops with "mkdir: permission denied" on first boot.
    dataDir = "/home/chong";
    configDir = "/home/chong/.config/syncthing";
    openDefaultPorts = true;
    overrideDevices = false; # keep the devices/folders you set up in the UI
    overrideFolders = false;
  };

  # --- sudo credential caching ---
  #
  # Policy: one password per session, expiring only once BOTH of these are true
  #   1. the screen has been locked since the password was typed, and
  #   2. more than an hour has passed since it was typed.
  # Neither alone expires it — a lock and immediate unlock keeps you signed in,
  # and so does a long uninterrupted stretch at the keyboard.
  #
  # sudo can express neither condition, so it is taken out of the decision
  # entirely: the ticket never times out on its own, and ~/.config/hypr/lock.sh
  # (from chezmoi) runs `sudo -K` when the rule above says it should. The two
  # halves are coupled — if that script stops running, sudo caches forever.
  #
  # timestamp_type=global makes the ticket cover the whole login session rather
  # than one tty at a time, which is the point of "one password per session".
  # The cost, accepted deliberately: any process running as chong in any
  # terminal can then sudo without a prompt for as long as the ticket lives.
  security.sudo.extraConfig = ''
    Defaults timestamp_type=global
    Defaults timestamp_timeout=-1
  '';

  # order 11600 is deliberate: it puts this ahead of pam_unix (11700), which is
  # `sufficient` and so returns before anything after it ever runs. The stamp is
  # therefore written when the prompt *starts*, not when it succeeds. That is
  # harmless — a prompt only happens when there is no valid ticket to protect —
  # and `optional` means a failure here can never block sudo.
  #
  # seteuid is load-bearing: without it pam_exec drops to the real uid (chong),
  # the write to /run fails silently, and the lock script then sees no stamp.
  security.pam.services.sudo.rules.auth.stamp = {
    order = 11600;
    control = "optional";
    modulePath = "${pkgs.pam}/lib/security/pam_exec.so";
    args = [ "quiet" "seteuid" "${sudoAuthStamp}" ];
  };

  # --- Login: greetd + tuigreet launches Hyprland straight into your session ---
  #
  # start-hyprland, not Hyprland: it is the watchdog wrapper Hyprland ships and
  # expects to be started by (it supervises the compositor and cleans up after a
  # crash). Launching the binary directly works, but Hyprland warns on every
  # startup that it was started without it.
  services.greetd = {
    enable = true;
    settings = {
      default_session = {
        command = "${pkgs.tuigreet}/bin/tuigreet --time --cmd start-hyprland";
        user = "greeter";
      };
      # Boot straight into Hyprland with no password prompt. default_session
      # above still applies after logout, so tuigreet remains the way back in
      # once this first session ends.
      initial_session = {
        command = "start-hyprland";
        user = "chong";
      };
    };
  };

  # --- User ---
  users.users.chong = {
    isNormalUser = true;
    description = "chong";
    extraGroups = [ "wheel" "networkmanager" "video" "audio" ]; # add "docker" if you enable it
    shell = pkgs.zsh;
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAX2u1QV0nRFAohKc9dP/PgrM2wjfUY4Cshz7Ba/ds7K chong@desktop"
    ];
  };
  programs.zsh.enable = true; # install + login shell; your .zshrc/p10k come from chezmoi

  # --- Fonts (your actual coding font + icon glyphs) ---
  fonts.packages = with pkgs; [
    commit-mono
    nerd-fonts.symbols-only # icon glyphs for waybar/prompt
    # The rest of the desktop's font set — without these, anything in your chezmoi
    # configs that names a font you don't have here silently falls back.
    cascadia-code
    nerd-fonts.jetbrains-mono
    nerd-fonts.victor-mono
    nerd-fonts.fantasque-sans-mono
    nerd-fonts.hack         # wezterm tab-bar fallback: per-app tab icons (PUA glyphs)
    adwaita-fonts           # Adwaita Mono — the ✢✶✻✽ Claude spinner ramp + ❋✹ status stars
    inter                   # UI font
    ubuntu-classic          # renamed from ubuntu_font_family in nixpkgs
    font-awesome            # waybar/wofi icon sets
  ];

  # --- Nix ---
  nix.settings = {
    experimental-features = [ "nix-command" "flakes" ];
    auto-optimise-store = true;
    # Trust store paths signed by the desktop (key in ~/.config/nix/ there), so
    # heavy builds can be done on the desktop and `nix copy`'d here.
    trusted-public-keys = [
      "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
      "chong-desktop-1:X7LJ/VvDmuD+iYolAeJB3Q6RLFLKvCmH0buNtUidbRE="
    ];
  };
  nixpkgs.config.allowUnfree = true; # obsidian, google-chrome, etc.

  # Base: chezmoi first so you can lay down all your dotfiles on first boot.
  # sbctl manages the Secure Boot keys lanzaboote signs with (see flake.nix) and
  # is the tool for inspecting/repairing that state — keep it installed, not
  # nix-shell'd, since it may be needed when the machine will not boot.
  environment.systemPackages = with pkgs; [ chezmoi git vim wget curl sbctl ];
}
