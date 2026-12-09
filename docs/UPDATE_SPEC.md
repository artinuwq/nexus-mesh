# Nexus Update Engine — Starter Specification

## Manifest format 1

- `manifest_format`: integer schema version.
- `channel`: release channel label.
- `manifest_id`: optional identifier for the complete manifest content.
- `files`: mapping of root-relative file paths to lowercase SHA-256 hex digests.

## Update algorithm

1. Fetch the manifest over HTTPS.
2. Validate format and every path/hash entry.
3. Hash local files and build a changed-file plan.
4. Download changed files into staging.
5. Verify every staged file against the manifest digest.
6. Back up existing targets and persist an install journal.
7. Replace changed files.
8. Verify installed files again.
9. Write installed-state metadata and remove the journal.

If installation fails or the device restarts while the journal says `installing`, restore backups in reverse order.

## Safety boundaries

- No deletion of files in this starter.
- No update of updater/bootstrap/system identity/configuration.
- No binary delta patches.
- Manifest signature verification is not implemented yet and is required before privileged production use.
