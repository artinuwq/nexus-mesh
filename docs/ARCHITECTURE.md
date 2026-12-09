# Nexus Starter Architecture

## Current implementation boundary

Implemented in this starter:
- a minimal boot entry point;
- a small Core placeholder;
- a Network Service that owns the only `rednet.receive()` loop;
- authenticated HMAC-SHA256 message envelopes using a locally provisioned shared key;
- peer discovery and Device ID to Rednet computer ID mapping;
- asynchronous request/response correlation, timeout callbacks and replay filtering;
- a manual file-level updater driven by a JSON manifest and SHA-256 file hashes;
- floppy-disk provisioning: network initialization, shared-key generation, device enrollment through the Network Service, a Main Server device registry and the `nexus` CLI (`docs/PROVISIONING.md`).

Not implemented yet:
- authorization roles, per-device credentials and key rotation (enrollment itself exists);
- reliable delivery/retry manager and idempotency policy;
- signed manifests;
- update job distribution from Main Server;
- peer-to-peer file cache;
- profile manager, dependency solver, and application lifecycle.

## Architectural rules

1. Device ID is a Nexus logical identity, separate from the CC:Tweaked computer ID.
2. Profiles describe device capabilities and applications; they do not define identity.
3. Only Network Service receives Rednet messages.
4. Applications communicate through Network Service APIs, not direct Rednet calls.
5. Network messages are HMAC-authenticated; traffic is not encrypted.
6. The initial shared-key design proves network membership, not unique device identity.
7. Device-local identity and configuration are never overwritten by a shared manifest.
8. Updater and bootstrap recovery code are protected from ordinary manifest updates.
9. File hashes identify exact content; manifest format numbers exist only for schema compatibility.
10. The Main Server enrolls and tracks devices only; it is not a relay for device-to-device traffic.
11. Provisioning uses the existing Network Service and HMAC envelopes; it adds actions, not a second network stack.
