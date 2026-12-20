# 0013: Volume identity on SMB

- **Status:** Accepted — 2026-12-20.
- **Date:** 2026-12-20
- **Decides:** the Volume ID strategy on SMB open decision in [docs/ROADMAP.md](../ROADMAP.md) (domain invariant D1 and system invariants S4–S5).

## Context

The catalog lives on the Mac's local SSD and tracks NAS volumes by ID, so rescans and disconnects must recognize the same volume after an SMB mount is re-established. The M0 remount test (see [docs/benchmarks/m0.md](../benchmarks/m0.md)) found:

- `statvfs.f_fsid` changes on every mount.
- `URLResourceValues.volumeIdentifierKey` changes on remount.
- `volumeUUIDStringKey` is `nil` and `diskutil info` cannot see the network volume.
- The mount source and `smbutil statshares` server/share names stayed the same across remounts.

## Decision

Identify an SMB volume by a normalized logical key derived from the **SMB server name + share name** (for example `server/share`), stored in the volume record. Normalize each component with NFC and locale-independent case folding, and join them with a single `/`.

- Do **not** include the username in the key. Authentication identity is not volume identity; mounting the same share under a different account must still match the existing catalog volume.
- Treat the mount path, `f_fsid` and `volumeIdentifier` as ephemeral session/display data only; never use them as persistent volume identity.
- For non-network volumes that expose a real volume UUID, use that UUID; SMB uses the server/share fallback.
- When the same server and share are remounted at a different path, match the existing volume record. When the volume is absent, mark it offline rather than deleting catalog items.
- If the server or share is renamed, do not guess. Require the user to manually relink/update the volume record.
