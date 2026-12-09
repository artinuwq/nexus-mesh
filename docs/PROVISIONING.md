# Nexus Provisioning (floppy-disk enrollment)

Provisioning connects a new CC:Tweaked computer to an existing Nexus network
without typing the network key by hand. It reuses the Nexus Network Service
(`nexus.v1` over Rednet, HMAC-SHA256 envelopes); there is no second network stack.

> Status: implemented and checked statically and in an offline simulator. It has
> **not** been run in Minecraft yet — see "Testing" for the in-game checklist.

## Roles

| Role | Does | Does not |
|---|---|---|
| Main Server | creates the network, writes provisioning floppies, registers and revokes devices | relay or inspect normal device-to-device traffic |
| Device | reads the floppy, registers once, then talks to peers directly through the Network Service | keep the floppy dependency after joining |

## Commands

| Command | Where | Purpose |
|---|---|---|
| `nexus network init [--force]` | Main Server | Create `network_id` + 256-bit key. Refuses if a network or key already exists. `--force` asks for the typed phrase `RESET <network_id>` and archives the old files in `/nexus/system/archive/<time>/`. |
| `nexus network info` | Main Server | Network ID, server ID, device counts (never the key). |
| `nexus provisioning write [--drive NAME] [--force]` | Main Server | Write `nexus-provision.json` to the inserted floppy. Checks drive, read-only state and free space; asks before overwriting. |
| `nexus server run` | Main Server | Start the Network Service with the registration handler. Must be running while devices join. |
| `nexus join [--name N] [--profile P] [--drive NAME] [--timeout S] [--force]` | New device | Enroll from the floppy. Refuses on a computer that already has an identity/key unless `--force` + typed `REJOIN`. |
| `nexus devices [--active]` | Main Server | List registered devices. |
| `nexus device info <device_id>` | Main Server | Details of one device. |
| `nexus device revoke <device_id> [--yes]` | Main Server | Revoke a device. |

The `nexus` command is added to the shell path by `startup.lua`
(`/nexus/bin/nexus.lua`). Without the new `startup.lua`, run
`/nexus/bin/nexus.lua <command>` directly.

On a basic (non-advanced) computer the running server occupies the terminal.
Use a second shell tab (advanced computer) or stop the server with Ctrl+T, run
the `nexus device ...` command, and start it again. The registry is re-read from
disk on every request, so a running server sees changes immediately.

## Typical session

```text
# Main Server (modem + disk drive attached)
nexus network init
nexus provisioning write          # floppy inserted
nexus server run                  # leave running

# New computer (modem + disk drive, same floppy inserted)
nexus join --name farm-01 --profile generic
```

## Provisioning file

`nexus-provision.json` on the floppy (the file contains the network key; keep the
disk safe):

```json
{
  "config_format": 1,
  "protocol": "nexus.v1",
  "network_id": "net-0123456789abcdef",
  "main_server_id": "srv-89abcdef",
  "network_key": "<64 hex characters>",
  "key_check": "<16 hex characters>",
  "created_at": 1760000000000
}
```

`key_check` is the first 16 hex characters of `SHA-256("nexus-key-check:" .. key)`.
It detects a damaged key on the disk; it is not a signature. `config_format` is
the schema version: an unknown value is refused.

## Enrollment flow

1. `nexus join` finds a drive with a floppy via the peripheral/disk API. The mount
   path comes from `disk.getMountPath()`; `/disk` is never assumed. Several disks
   need `--drive`.
2. The file is size-limited (4 KiB), parsed and validated (format, protocol, IDs,
   key shape, `key_check`). Error messages never include the key.
3. A random `device_id` (`dev-` + 12 hex) is generated.
4. The key is written to `/nexus/system/network.key.pending` and the Network
   Service is started with `key_path` pointing at it. Nothing else changes yet.
5. The device broadcasts `network.hello`, waits for the Main Server (by
   `main_server_id`) and sends the request `provisioning.register`.
6. Only after the server confirms, the device writes `network.key`,
   `device.json` and finally `network.json` (written last: its presence marks a
   completed join). If saving fails, previous files are restored and the message
   says which ID to revoke on the server. The pending key is always removed.

### Network actions

| Action | Type | Payload | Success data | Error codes |
|---|---|---|---|---|
| `provisioning.register` | request | `config_format`, `network_id`, `device_id` (must equal the envelope sender), `name`, `profile` | `network_id`, `main_server_id`, `device_id`, `status`, `registered_at`, `already_registered` | `wrong_network`, `unsupported_format`, `invalid_request`, `device_exists`, `device_revoked`, `registry_full`, `registry_*` |
| `provisioning.status` | request | `{}` | `network_id`, `device_id`, `status` | `unknown_device`, `device_revoked` |

The server records the Rednet computer ID of the sender as the device's computer ID
(not the value the client claims). Registering the same `device_id` from the same
computer again succeeds idempotently (`already_registered = true`); from another
computer it is refused (`device_exists`). The server's authorizer allows only
these two actions; every other action is answered `unauthorized`.

## Files

| File | Computer | Content |
|---|---|---|
| `/nexus/system/network.key` | all | 64-hex shared key (existing format, ≥ 32 bytes accepted) |
| `/nexus/system/network.json` | all | role, `network_id`, server/device IDs, `key_check` |
| `/nexus/system/device.json` | all | `device_id`, `name`, `profile` (existing file) |
| `/nexus/system/devices.json` | Main Server | device registry |
| `/nexus/system/archive/` | Main Server | files replaced by `network init --force` |

All files are written through temp file → read-back verification → swap; an
interrupted write is recovered from `<file>.old` on the next read. These files are
git-ignored and are never touched by the updater (`nexus/system/**` is protected).

## Security notes and limits

- The key is generated from clocks, computer identity, `math.random`, object
  addresses and scheduler jitter, hashed through SHA-256 in counter mode
  (`nexus/security/random.lua`). CC:Tweaked has no OS-level CSPRNG, so treat it as
  adequate for an in-game network, not for real-world secrets.
- The key is never printed or logged by Nexus code and never put in error text. It
  is stored in plain files and on the floppy; CC:Tweaked has no permission
  boundary between programs on one computer.
- **Anyone holding the floppy (or the key) can enroll.** There is no per-device
  credential or one-time token yet.
- **Revocation is registry-level.** All devices share one key, so a revoked device
  can still sign valid packets. The Main Server marks it `revoked`, refuses its
  `provisioning.*` requests and will never re-register that ID, but a device can
  rejoin under a fresh ID with a floppy. Actually excluding a device requires key
  rotation (not implemented). Other services should consult
  `Registry.isActive()` in their authorizer.
- `nexus join --force` leaves the previous `device_id` registered; revoke it.
- Traffic is still authenticated, not encrypted (unchanged from `NETWORK_PROTOCOL.md`).
- The Main Server is needed only for enrollment/status; it carries no device traffic.

## Troubleshooting

| Message | Cause |
|---|---|
| `No disk drive found` / `has no disk inserted` / `not a floppy disk` | no drive, empty drive, or a music disc |
| `Not enough free space` / `read-only` | full or locked floppy |
| `Invalid provisioning file: ...` | damaged, edited or newer-format file |
| `did not answer within N s` | server not running `nexus server run`, out of modem range, or the floppy carries an old key (a wrong key is silently dropped by HMAC) |
| `different network` | floppy `network_id` does not match the server |
| `already has a Nexus identity or network key` | use `--force` (and read the warning) |

## Testing

Offline (simulated CC:Tweaked; needs Lua 5.2 with `bit32`, or `pip install lupa`):

```sh
python3 tests/offline/run_with_lupa.py     # or: lua5.2 tests/offline/run.lua
```

The simulator models only the APIs Nexus uses and is not CC:Tweaked. In game, on one
computer: `lua /nexus/tests/provisioning_selftest.lua` and
`lua /nexus/tests/crypto_selftest.lua`.

Manual in-game checklist (not yet performed): two computers with modems and disk
drives; `network init`, `provisioning write`, `server run`, `join`; confirm
`devices`, `device info`, `device revoke`; remove the floppy and retry `join`;
stop the server and retry `join`; try a full and a locked floppy; reboot the Main
Server and confirm `devices` is unchanged.
