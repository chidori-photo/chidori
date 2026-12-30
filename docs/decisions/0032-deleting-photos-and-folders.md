# 0032: chidori deletes photos and folders when I order it

- **Status:** Accepted — 2026-12-30, by the maintainer. Nothing of it is built yet; the rules below are the agent's proposal and can change with the trial on the NAS ([#1227](https://github.com/nledford/chidori/issues/1227)).
- **Date:** 2026-12-30
- **Decides:** that chidori gets commands that delete photos, videos and folders from the NAS and from the catalog ([#1226](https://github.com/nledford/chidori/issues/1226)). It changes system invariant S1.

## Context

- Rejected means "to be deleted later" ([decision 0025](0025-ratings-and-rejected-photos.md)), but chidori deleted nothing, on purpose. Finder is the only way today, one photo at a time.
- chidori is the only photo app since 0.2, so tidying up belongs here.

## Decision

**chidori deletes a photo, video or folder only when the user orders it, and only what he chose.** Until that is built, it deletes none.

1. **Never by itself.** No check, index job, search for copies or clean-up deletes a file.
2. **It says first what goes:** how many photos and videos, how much space, how many of them have a label, stars or keywords, and that this can't be undone. Return cancels.
3. **As the user saw it (S9).** Right before a file goes, chidori looks at it again. If another one is there by now, it stays, and chidori says so.
4. **The file first, then the catalog.** A photo leaves the catalog, with its labels, stars and keywords, only once its file is gone. If the NAS goes away in the middle, the rest is untouched in both.
5. **Each order is recorded (S3, D14),** so after a crash chidori knows what is gone, and asks before it goes on.
6. **A folder goes only with everything in it named,** also files that chidori doesn't show. It is listed on the NAS right before the question. Never the root folder, a volume, or anything through a link.
7. **Undo doesn't bring files back,** and leaves out what concerned photos that are gone.
8. **One place in the code may do it.** The adapters that read stay without any function that writes, and the triggers that protect labels stay too.
9. **The catalog is backed up before a large order,** and the event log has each one.

If the NAS has a Trash that chidori can use, it uses that, and rules 2 and 7 change.

## Alternatives not chosen

- **Moving rejected photos into a folder on the NAS** and deleting that in Finder. The agent proposed it, because ⌘Z could take it back. The maintainer wants chidori to delete them itself.
- **Taking photos only out of the catalog.** The next check would find them again, without their labels.

## When

After 0.5, whose record of file steps it needs. It is planned as part of 0.6.
