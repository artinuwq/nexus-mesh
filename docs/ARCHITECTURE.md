# Nexus Starter Architecture

## Current implementation boundary

Implemented in this starter:
- a minimal boot entry point;
- a small Core placeholder;
- a Network Service that owns the only `rednet.receive()` loop;
- a manual file-level updater driven by a JSON manifest and SHA-256 file hashes.

Not implemented yet:
- device enrollment and discovery;
- authenticated message envelopes and authorization roles;
- request/response correlation and retry manager;
- signed manifests;
- update job distribution from Main Server;
- peer-to-peer file cache;
- profile manager, dependency solver, and application lifecycle.

## Architectural rules

1. Device ID is a Nexus logical identity, separate from the CC:Tweaked computer ID.
2. Profiles describe device capabilities and applications; they do not define identity.
3. Only Network Service receives Rednet messages.
4. Applications communicate through Network Service APIs, not direct Rednet calls.
5. Device-local identity and configuration are never overwritten by a shared manifest.
6. Updater and bootstrap recovery code are protected from ordinary manifest updates.
7. File hashes identify exact content; manifest format numbers exist only for schema compatibility.
