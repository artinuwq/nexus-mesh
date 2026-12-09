# Nexus Starter — CC:Tweaked 1.21.1

A starter scaffold for the Nexus architecture. It currently contains:

- a minimal startup entry point and Core placeholder;
- a Rednet Network Service with one receive loop;
- a pure-Lua SHA-256 implementation using `bit32`;
- a manual HTTPS file updater with file-level hash comparison, staging, backup, post-install verification, and interrupted-install recovery;
- example device/update configuration and a manifest template.

This is an initial development scaffold, not yet a production-secure distributed system.

## Requirements

- CC:Tweaked with HTTP enabled in the server configuration;
- a modem peripheral compatible with Rednet;
- HTTPS access to the raw GitHub repository;
- the standard `bit32` library provided by the target Lua runtime.

## First installation

Copy `startup.lua` to the computer root, and copy the `nexus/` directory to `/nexus`. Configure:

1. `/nexus/system/device.json`: assign a unique `device_id`, a readable `name`, and a `profile`.
2. `/nexus/system/update.json`: replace `OWNER/REPOSITORY/BRANCH` with the raw-content base URL for your repository.
3. Publish a valid manifest at the configured manifest path.

Example base URL:

`https://raw.githubusercontent.com/OWNER/REPOSITORY/main`

Run the updater manually:

`lua /nexus/updater/update.lua`

It downloads only files whose SHA-256 differs from the local file. It does not delete files that disappear from the manifest yet; this is intentionally conservative for the first iteration.

## Publishing updates

The manifest format is:

```json
{
  "manifest_format": 1,
  "manifest_id": "optional-content-id",
  "channel": "stable",
  "files": {
    "nexus/core/main.lua": "64-character-lowercase-sha256",
    "nexus/network/network.lua": "64-character-lowercase-sha256"
  }
}
```

Paths are relative to the computer root. Do not include `startup.lua`, `nexus/updater/**`, or `nexus/system/**`: the updater intentionally protects its own recovery path and local identity/configuration.

The manifest is a content inventory, not a semantic version. The updater compares file hashes and downloads only changed files.

### Generate a manifest locally

A small Python helper is included:

`python tools/build_manifest.py --root . --output manifests/stable.json --include nexus/core nexus/network profiles applications`

It computes SHA-256 for files under the requested directories. Run it from the repository root before committing. It excludes updater internals and local system data.

## Network usage

Example:

```lua
local Network = dofile("/nexus/network/network.lua")
local h = fs.open("/nexus/system/device.json", "r")
local device = textutils.unserializeJSON(h.readAll())
h.close()
Network.setDevice(device)
local ok, modem = Network.open()
if not ok then error(modem) end

-- This is the single receive loop. Route actions to your services here.
Network.run(function(senderComputerId, message)
  print(senderComputerId, message.sender, message.action)
end)
```

To send to a known CC computer ID:

`Network.send(targetComputerId, targetDeviceId, "device.ping", {})`

The Rednet computer ID is used as a transport address; Nexus `device_id` is the logical identity. Discovery and a trusted ID-to-computer-ID registry will be added in a later iteration.

## Important limitations

- The starter Network Service validates message shape but does **not** authenticate messages or encrypt traffic. Do not expose privileged commands to untrusted networks.
- The shared-secret security layer, roles/permissions, request correlation manager, discovery, peer cache, dependency solver, and group fan-out are not implemented yet.
- The updater verifies file content against the manifest, but the manifest itself is not cryptographically signed. HTTPS protects transport; it does not protect against a compromised GitHub account/repository. Signed manifests are a required next security milestone.
- The updater intentionally performs file-level replacement, not binary delta patches.
- Removed-file cleanup is not implemented. No remote manifest can currently delete a local file.
- The updater does not update itself, `startup.lua`, or `/nexus/system/**`.
- A backup is retained during installation and rollback is attempted after detected failures or interrupted installations. CC:Tweaked does not provide a general atomic filesystem transaction; power-loss behavior must be tested on the target modpack.
- `startup.lua` starts the Core placeholder. It does not automatically start a profile or the network service yet.

## Suggested next steps

1. Test SHA-256 against known vectors (`""`, `"abc"`, and a longer test vector).
2. Test modem discovery and direct Rednet messaging with two computers.
3. Generate and publish the first real manifest.
4. Test an update that changes one file, then deliberately test a failed download and interrupted install.
5. Add authenticated messages and signed manifests before using Nexus for privileged remote control.
