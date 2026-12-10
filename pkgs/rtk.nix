{ lib, rustPlatform, fetchFromGitHub, pkg-config, sqlite }:

# rtk (Rust Token Killer) — CLI proxy that filters/compresses command output
# before it reaches an LLM's context. Not in nixpkgs, so it is built here.
# rusqlite asks for its "bundled" sqlite3, but nixpkgs' cargo hook (late
# 2026) sets LIBSQLITE3_SYS_USE_PKG_CONFIG=1, overriding that to link the
# system sqlite through pkg-config; provide sqlite and pkg-config for it.
rustPlatform.buildRustPackage rec {
  pname = "rtk";
  version = "0.44.0"; # actual `rtk --version` at the pinned rev; Cargo.toml's own
                       # version field lagged behind at fetch time (2026-07-27)

  src = fetchFromGitHub {
    owner = "rtk-ai";
    repo = "rtk";
    rev = "3fc407027589acef9579df5b2ad10b0f3042e030"; # master, pinned 2026-07-27
    hash = "sha256-Ev6w0Gi2y48DYi55GSciCoPgkUFaX44aH3UWGhs1OGk=";
  };

  cargoLock.lockFile = "${src}/Cargo.lock";

  nativeBuildInputs = [ pkg-config ];
  buildInputs = [ sqlite ];

  # rtk's test suite shells out to git (stash/worktree), curl, and writes
  # under $HOME to test its hook-install/uninstall flow — none of which work
  # in the Nix build sandbox (no network, no real git repo, restricted $HOME).
  # 2481 pass, 19 fail here for exactly those environmental reasons; skip.
  doCheck = false;

  meta = with lib; {
    description = "Rust Token Killer - high-performance CLI proxy to minimize LLM token consumption";
    homepage = "https://www.rtk-ai.app";
    license = licenses.asl20;
    mainProgram = "rtk";
    platforms = platforms.unix;
  };
}
