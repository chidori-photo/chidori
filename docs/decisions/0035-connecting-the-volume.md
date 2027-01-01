# 0035: macOS connects the share, and chidori never sees a password

- **Status:** Decided on 2027-01-01, finishing [#1456](https://github.com/nledford/chidori/issues/1456).
- **Date:** 2027-01-01
- **Decides:** how chidori connects the library's share when it isn't mounted.

## Context

Without its volume, chidori said to mount it in Finder and to choose Check Volume Again. The catalog knows a network volume by its server and share alone ([decision 0013](0013-volume-identity-on-smb.md)), case-folded, without user name or mount path.

macOS can connect a share for an app in two ways:

- `NetFSMountURLAsync` in NetFS.framework, which Finder's Connect to Server also uses. Without a password in the call, macOS looks in the keychain or shows its own dialog. It reports the result with an error number, and a request can be canceled, after which it no longer reports.
- Opening the `smb:` URL with `NSWorkspace`. That hands it to Finder, which opens a window and tells the app nothing about the result.

Measured on macOS 27.4, with names that lead to no server and without dialogs: the call returns within a millisecond; a name that can't be resolved reports error 65 (no route to host) after 0.05 s; an address that never answers reports error 60 (timed out) after 60 s; a canceled request doesn't report.

## Decision

- **Connect calls `NetFSMountURLAsync` without user name, password or mount path.** macOS alone asks for the password, offers to keep it in the keychain, and chooses the place in `/Volumes`.
- **The address is `smb://server/share` from the stored key.** chidori stores no user name and no address.
- **Only the volume check says that the library is there.** What macOS reports only decides which text appears while the volume is still away.
- **chidori gives a request up after 5 minutes,** far more than macOS takes and enough to type a password.
- **Only when chosen.** chidori doesn't connect by itself when it opens.
- A drive of this Mac keeps Check Volume Again: macOS connects no drive.

## Why

- The issue asks that chidori never asks for, sees or keeps a password, and NetFS with no password does exactly that.
- A result is needed to say why it didn't work, and canceling to stop waiting.
- Storing nothing new keeps the catalog as it is. SMB ignores case in server and share, so the key is enough for both, except as the limit below says.

## A known limit

The stored key is case-folded, which changes more than case for a few letters: a share “Straße” is stored, and asked for, as `strasse`, and the same goes for ligatures. A server may not know the share by that name, and Connect then says that there is no such share. Connecting in Finder still works, because the volume check folds both names. Connect can ask for the right name only once the catalog also keeps the original spelling.

## Alternatives not chosen

- **Open the URL with `NSWorkspace`:** no result, no cancel, and a Finder window nobody asked for.
- **Remember the user name, or macOS's own address of the share:** one more thing to store and to keep right. macOS's dialog already knows the user.
- **Keep a password in chidori's keychain item:** chidori would handle a secret for no gain.

## Revisit when

If macOS asks for the password at every Connect although it is in the keychain, which only a real server can show, remember the user name and put it in the address.
