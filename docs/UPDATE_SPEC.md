# Nexus Commit-based Update System

## Version identity

The selected GitHub branch is resolved through `GET https://api.github.com/repos/<owner>/<repo>/commits/<branch>`. The full 40-character SHA is the installed version identity. The installer and updater fetch the manifest and every payload from `https://raw.githubusercontent.com/<owner>/<repo>/<sha>/<path>`; no mutable branch URL is used after resolution.

`/nexus/system/installed.json` stores `repository`, `branch`, `installed_commit`, and `channel`. An older installation without this state synchronizes the active profile from the current pinned commit, then writes state after successful installation. A failed API request is an error, never an indication that the installation is current.

## Manifest format 1

`files`, profile `files`, `config`, and `tests` map repository-relative paths to `true`. Legacy SHA-256 string values remain readable, but hashes are not required or checked. The manifest still determines install/update membership, profile choices, local configuration files, and optional tests.

## Installation and recovery

The bootstrap validates allowed path groups, stages all downloads, preserves existing local configuration and device identity, then backs up and installs. If file replacement or state persistence fails, it restores prior files and state. Config entries are only created when missing. `--profile`, `--branch`, `--base`, `--tests`, and `--yes` remain supported.

The updater checks the commit before fetching a manifest. Matching state returns `current` and prints `Already up to date`; a changed or missing commit installs the active device profile only. Its persistent journal restores changed files and prior state after interruption. It never replaces startup, updater code, updater support code, or `/nexus/system` files.

## Migrating existing devices

Run the current bootstrap again using the same source and desired profile. It will preserve `device.json`, existing configuration, network identity, and keys; stage and install the selected version; then create `installed.json`. Existing installations may also run `nexus update`: without a commit state the updater performs an initial profile synchronization and records the current SHA only after success.

## Verification

Run the offline installer and updater tests with the repository's supported Lua runner. In Minecraft/CC:Tweaked, verify first installation, update from an older SHA, a repeated no-op update, a profile-specific update, HTTP/API failure, and restart during installation followed by journal recovery. Also check that the second successful invocation reports current.
