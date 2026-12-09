# Nexus Starter — CC:Tweaked 1.21.1

A starter scaffold for the Nexus architecture. It currently contains:

- a minimal startup entry point and Core placeholder;
- a Rednet Network Service with one receive loop, authenticated discovery and asynchronous request/response;
- a pure-Lua SHA-256 implementation using `bit32`;
- a manual HTTPS file updater with file-level hash comparison, staging, backup, post-install verification, and interrupted-install recovery;
- floppy-disk provisioning: network initialization, device enrollment and device management (`nexus` command, see `docs/PROVISIONING.md`);
- example device/update configuration and a manifest template.

This is an initial development scaffold, not yet a production-secure distributed system.

## Requirements

- CC:Tweaked with HTTP enabled in the server configuration;
- a modem peripheral compatible with Rednet;
- HTTPS access to the raw GitHub repository;
- the standard `bit32` library provided by the target Lua runtime.

## Quick install (one command)

On a CC:Tweaked computer with HTTP enabled:

```text
wget run https://raw.githubusercontent.com/artinuwq/nexus-mesh/main/bootstrap/install.lua
```

The installer asks which **profile** this computer gets (or pass `--profile=NAME`). It installs the shared files on every computer, plus the code of the chosen profile only. It downloads `manifests/install.json`, fetches every needed file into a staging folder, verifies each SHA-256, and only then copies the files into place (with backup and automatic rollback). Nothing is installed if any download or hash check fails. Existing `/nexus/system/device.json` and `update.json` are never overwritten (created only if missing; only the `profile` field is changed when you choose one), `network.key` and other local state are never touched, and nothing is deleted. A different `startup.lua` is saved as `/startup.lua.bak`. Re-running is safe: without `--profile` it keeps the current profile.

Options go after the URL: `--profile=NAME`, `--branch=NAME`, `--base=URL` (forks/mirrors), `--tests` (also install the self-tests into `/nexus/tests`), `--yes` (no questions; fresh install defaults to `generic`).

After installing: run `nexus help`; on the Main Server `nexus network init`, on other computers `nexus join` (it keeps the installed profile unless you pass `--profile`).

## Where code lives

```text
nexus/lib/*.lua            shared libraries, installed on EVERY computer (nexus/lib/common.lua)
nexus/...                  Nexus itself (core, network, security, provisioning, updater)
profiles/<name>/main.lua   the program of a profile, runs at boot on computers with that profile
profiles/<name>/profile.json   {"description": "..."} shown in the installer menu
```

Nexus Core (`nexus/core/main.lua`, started by `startup.lua`) reads `profile` from `/nexus/system/device.json` and runs `/profiles/<profile>/main.lua`. Profile code loads shared libraries with `dofile("/nexus/lib/common.lua")` (or `common.use("name")` for other files in `nexus/lib`). Extra files inside a profile folder are installed with that profile only. To add a profile, create `profiles/<name>/main.lua` (copy `profiles/generic`), run `python tools/build_manifest.py`, and push. The updater (`nexus update`, same as `lua /nexus/updater/update.lua`) updates the shared files and only this computer's profile.

Before publishing a change, regenerate both manifests and push them together with the files:

```text
python tools/build_manifest.py
```

`.gitattributes` forces LF line endings so the hashes match what GitHub serves; the script also hashes text files with CRLF normalised, so it is safe to run on Windows. Offline tests: `python tests/offline/run_with_lupa.py install_test.lua`.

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

`python tools/build_manifest.py` (add `--include ...` to change the folders of the updater manifest)

It computes SHA-256 for files under the requested directories. Run it from the repository root before committing. It excludes updater internals and local system data.

## Provisioning with a floppy disk

Instead of copying the key by hand, the Main Server can create the network and write a provisioning floppy; new computers join from it:

```text
nexus network init            # Main Server: create network_id and the shared key
nexus provisioning write      # Main Server: write nexus-provision.json to the floppy
nexus server run              # Main Server: keep running to accept registrations
nexus join                    # New computer: enroll from the floppy
nexus update [--reboot]       # any computer: update Nexus + this computer's profile from GitHub
nexus peripherals            # any computer: browse attached peripherals and their actions
nexus devices                 # Main Server: list devices
nexus device info <id>        # Main Server: show a device
nexus device revoke <id>      # Main Server: revoke a device
```

Copy `startup.lua` again after updating (the updater does not touch it) so the `nexus` command is on the shell path, or run `/nexus/bin/nexus.lua <command>`. Details, file formats, security limits and troubleshooting: [docs/PROVISIONING.md](docs/PROVISIONING.md). The manual key setup below remains valid.

## Network setup

Create `/nexus/system/network.key` on every device. The file must contain the same randomly generated secret on all devices and must never be committed to GitHub. Generate a 256-bit key on a PC with:

`python -c "import secrets; print(secrets.token_hex(32))"`

Paste the output into the key file on each device. Keep a separate secure copy: losing the key means the network must be provisioned again.

Configure a unique Nexus `device_id` in `/nexus/system/device.json`, then start the Network Service from the application:

```lua
local Network = dofile("/nexus/network/network.lua")

local h = fs.open("/nexus/system/device.json", "r")
local device = textutils.unserializeJSON(h.readAll())
h.close()

local ok, err = Network.init(device)
if not ok then error(err) end

local opened, modemError = Network.open()
if not opened then error(modemError) end

Network.setAuthorizer(function(senderDeviceId, action)
  -- Replace this example with a role/action policy.
  return action == "device.ping"
end)

Network.on("device.ping", function(payload)
  return {
    device_id = device.device_id,
    name = device.name,
    profile = device.profile,
    echo = payload
  }
end)

local function appMain()
  Network.discover()
  while true do
    os.sleep(10)
    Network.discover()
  end
end

parallel.waitForAll(Network.run, appMain)
```

The Network Service is the only component allowed to call `rednet.receive()`. Keep it running alongside the application using CC:Tweaked's parallel API.

### Device discovery

`Network.discover()` broadcasts an authenticated `network.hello`. Other devices answer with `network.hello_ack`. Peers are indexed by Nexus `device_id`; the CC:Tweaked computer ID is retained only as a Rednet transport address.

`Network.getPeers()` returns recently discovered peers. A peer expires after 30 seconds without an authenticated packet by default. Call `Network.discover()` periodically to refresh discovery.

### Events and requests

Send a one-way event:

```lua
local ok, messageIdOrError = Network.send(
  "dev-a81f",
  "device.restart_notice",
  { reason = "maintenance" }
)
```

Send an asynchronous request:

```lua
local requestId, err = Network.request(
  "dev-a81f",
  "device.ping",
  {},
  function(data, requestError, response)
    if requestError then
      print("Request failed: " .. requestError)
    else
      print("Device name: " .. tostring(data.name))
    end
  end,
  5 -- timeout in seconds
)
```

A request handler can return a table to automatically reply:

```lua
Network.on("device.ping", function(payload, message, senderComputerId)
  return { online = true, received = payload }
end)
```

For asynchronous work, return `nil` and later call `Network.respond(originalMessage, data, error)` with the original request message.

`Network.broadcast(action, payload)` sends a signed event to all devices. Broadcast is intended for discovery and non-critical announcements; it does not provide per-device delivery confirmation.

### Security model

Remote application actions are denied by default until the application installs an explicit `Network.setAuthorizer(callback)` policy. The callback receives `(senderDeviceId, action, payload, message)` and must return `true` to allow the action. This is an action gate, not yet a full role/permission system.

Every network envelope is authenticated with HMAC-SHA256 using the shared key. The message is encoded using deterministic JSON before signing. The service rejects invalid signatures, stale timestamps, duplicate message IDs, unsupported protocol versions and oversized messages.

This provides message integrity and authentication that a sender possesses the shared network secret. It does not encrypt traffic. Since all devices share one key, any compromised member can potentially impersonate another member. This is a deliberate first-stage trust model, not per-device identity security.

## Important limitations

- HMAC-SHA256 authenticates network messages, but traffic is not encrypted.
- The shared-key model does not provide per-device cryptographic identity. The authorizer is an application-defined action gate, not yet a built-in role system. A compromised member can impersonate another member.
- Request correlation and discovery are implemented; automatic retries, group fan-out, role-based permissions and per-device keys are not implemented.
- Replay protection uses a bounded in-memory message cache plus a timestamp window. It is not a durable anti-replay ledger across device restarts.
- The updater verifies file content against the manifest, but the manifest itself is not cryptographically signed. HTTPS protects transport; it does not protect against a compromised GitHub account/repository. Signed manifests are a required next security milestone.
- The updater intentionally performs file-level replacement, not binary delta patches.
- Removed-file cleanup is not implemented. No remote manifest can currently delete a local file.
- The updater does not update itself, `startup.lua`, or `/nexus/system/**`.
- A backup is retained during installation and rollback is attempted after detected failures or interrupted installations. CC:Tweaked does not provide a general atomic filesystem transaction; power-loss behavior must be tested on the target modpack.
- `startup.lua` starts the Core placeholder. It does not automatically start a profile or the network service yet. It also adds `/nexus/bin` to the shell path for the `nexus` command.
- Provisioning has no per-device credentials: anyone with the floppy can enroll, and revoking a device does not stop it from signing packets with the shared key (see `docs/PROVISIONING.md`).
- Provisioning has been verified statically and in an offline simulator only, not yet in Minecraft.

## Suggested next steps

1. Test SHA-256 against known vectors (`""`, `"abc"`, and a longer test vector).
2. Test modem discovery and direct Rednet messaging with two computers.
3. Generate and publish the first real manifest.
4. Test an update that changes one file, then deliberately test a failed download and interrupted install.
5. Add signed manifests and role-based authorization before using Nexus for privileged remote control.
6. Copy `tests/crypto_selftest.lua`, `tests/provisioning_selftest.lua` and `tests/network_smoke.lua` to `/nexus/tests`. Run the crypto test on each device, then run the network smoke test on both devices while passing the other device's Nexus ID.
7. Test invalid signatures, stale packets, duplicate packets and timeout handling in the target modpack.
