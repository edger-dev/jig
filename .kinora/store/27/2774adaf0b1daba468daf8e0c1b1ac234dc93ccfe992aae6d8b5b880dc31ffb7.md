# Plan — Rust source fixtures and macOS arm64 builds

## Phase 1 — source paths

Add the `rust.extraSrc` path-list contract, compose it with crane's existing
Cargo source filter, and verify selected fixtures appear while unrelated files
remain excluded.

## Phase 2 — macOS arm64

Add the conditional rustc wrapper and libiconv to common build arguments. Verify
wrapper call semantics directly and inspect Darwin derivations; run a real
Darwin build only if a suitable builder is available.

## Phase 3 — Kudo integration

Update Kudo's jig input, declare its fixture paths, remove the node package's
`doCheck = false` override, and run the Nix package and workspace checks.

## Status

Ready to implement; no further design is required.
