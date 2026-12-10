{
  description = "NixOS + Hyprland for ThinkPad T14s Gen 3 AMD — mobile WezTerm + Claude Code box";

  # Packages + system only. Dotfiles are managed by chezmoi (Hyprland, WezTerm,
  # zsh/p10k, scratchpad scripts, etc.), so there is deliberately no Home Manager here.
  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    nixos-hardware.url = "github:NixOS/nixos-hardware/master";
    # Without this, nixos-hardware drags in a SECOND full nixpkgs — a needless
    # multi-hundred-MB fetch over Wi-Fi during the install.
    nixos-hardware.inputs.nixpkgs.follows = "nixpkgs";

    # Your own apps build against their OWN locked nixpkgs, deliberately not
    # `follows = "nixpkgs"`. Following made every system bump rebuild them
    # with an untested toolchain: the 2026-12 bump broke both (bun 1.4 changed
    # tauri-explorer's pinned bun-deps hash; the cargo hook's forced system
    # libgit2 broke keifu). The cost is a second nixpkgs evaluation and a
    # second webkitgtk in the store; the app repos own their nixpkgs bumps.
    tauri-explorer.url = "github:xnmp/tauri-explorer";

    # Your keifu fork (git-graph TUI) — development happens on chong-dev.
    keifu.url = "github:xnmp/keifu/chong-dev";

    # Rex Rune terminal (third-party), pinned to a release tag; bump the tag to
    # upgrade. Builds with its own locked nixpkgs + zig overlay, like the apps
    # above: its Zig/Ghostty pins are tested only against that lock.
    rex-rune.url = "github:shuv1337/rex-rune/v0.17.0";

    # Rex server (Superlogical, proprietary prebuilt) that Rex Rune attaches
    # to; see modules/rex.nix. The channel URL resolves to an immutable
    # per-release URL in flake.lock; `nix flake update rex` moves to the newest.
    rex.url = "https://pkgs.superlogical.com/rex/nix/stable.tar.gz";

    # Secure Boot. Replaces systemd-boot with a signed EFI stub so the firmware
    # verifies the whole boot chain. Enabled to make TPM2-backed LUKS
    # auto-unlock meaningful: the TPM releases the disk key against PCR 7
    # (Secure Boot policy), which only resists tampering if Secure Boot is
    # actually on. Pinned to a release tag, never master — this is boot path.
    lanzaboote.url = "github:nix-community/lanzaboote/v1.1.0";
    lanzaboote.inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs = { self, nixpkgs, nixos-hardware, ... }@inputs:
    let
      system = "x86_64-linux";
    in {
      nixosConfigurations.t14s = nixpkgs.lib.nixosSystem {
        inherit system;
        specialArgs = { inherit inputs; };
        modules = [
          # There is no `-amd-gen3` profile for the T14s. The generic one is the right
          # pick: it only adds `acpi_backlight=native` (its linuxPackages_latest line is
          # a dead `versionOlder "5.2"` guard).
          # Do NOT substitute `lenovo-thinkpad-t14s-amd-gen1` — it forces
          # `mem_sleep_default=deep`, and this CPU generation is s2idle-only. Setting
          # deep sleep here crashes on suspend.
          nixos-hardware.nixosModules.lenovo-thinkpad-t14s

          nixos-hardware.nixosModules.common-cpu-amd
          nixos-hardware.nixosModules.common-cpu-amd-pstate
          nixos-hardware.nixosModules.common-gpu-amd
          nixos-hardware.nixosModules.common-pc-laptop
          nixos-hardware.nixosModules.common-pc-laptop-ssd

          # Inert until `boot.lanzaboote.enable` is set (defaults to false), so
          # importing it alone changes nothing about how this machine boots.
          inputs.lanzaboote.nixosModules.lanzaboote

          ./hosts/t14s
        ];
      };
    };
}
