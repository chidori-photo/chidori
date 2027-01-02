# 0018: Versions and releases

- **Status:** Accepted — 2026-12-22.
- **Date:** 2026-12-22
- **Decides:** how chidori is versioned, released and rolled back, and which builds may open the real catalog.

## Context

chidori has one user, one Mac and no public API, and isn't distributed. A version therefore has three jobs: say which build is installed, allow going back when a release breaks something, and protect the catalog, which holds the user's labels.

Until now the app only runs through `just run`, which opens the real catalog. An unfinished branch could change it for good.

## Decision

### Versions

Three numbers as in Semantic Versioning, but measured by the roadmap, because there is no public API:

| Version | When |
|---|---|
| `0.0.1`, `0.0.2`, … | Releases before the MVP is done, starting with the first `just release` |
| `0.1.0` | The MVP |
| `0.2.0` to `0.8.0` | The roadmap releases, [one promise each](../ROADMAP.md#summary) |
| `0.x.1`, `0.x.2`, … | Everything between two roadmap releases |
| `1.0.0` | After 0.8 |

- `just release` takes the next number, or the one it is given, writes the version into the app, and the Git tag `v<version>` records it. It must be newer than the latest tag. A build made any other way calls itself a development build.
- A pushed version tag is never moved or deleted. A bad release is replaced by the next number. The GitHub ruleset "Protect version tags" blocks both for `v*`, without exceptions.
- `v<version>` is the only kind of version tag, and only `just release` creates it. Milestones have none of their own (the MVP is `v0.1.0`), and there is no `latest`, `stable` or beta tag: GitHub marks the latest release, and there is nobody to test a beta.
- **The catalog has its own number:** its newest migration. The About window shows both. A catalog change doesn't decide the app version.

### Catalogs

- **Only an installed release opens the real catalog**, thumbnail cache and settings. Every other build, including `just run`, uses its own ("Chidori Dev"). The release build has to identify itself, so a build that doesn't can't open the real catalog by mistake. It does so with the bundle identifier `io.github.chidori-photo.chidori`, which only `just release` sets (`AppBuild.releaseBundleIdentifier`), and only as `/Applications/Chidori.app`. Since the release after 0.0.2, a copy anywhere else, such as a kept version, opens the development catalog; it still shares the settings, because macOS stores them by identifier. Versions 0.0.1 and 0.0.2 don't check where they are: move them to Applications before opening them.
- **The app refuses to open a catalog with changes it doesn't know**, usually because a newer version made them, and says so. It leaves the file unchanged. Every release has this check, so it comes before the first one ([#163](https://github.com/chidori-photo/chidori/issues/163)).
- **The first release starts with a new catalog.** The existing one was changed by development builds. Check it for color labels, then delete it.
- **After that, a catalog change keeps the data** (since 0.0.1, system invariant [S4](../ARCHITECTURE.md#system-invariants)). It is a new migration, which runs when the new version first opens the catalog, after `just release` has backed it up. A migration that a release contains is never edited. The tests compare what the migrations make with a recorded catalog for each catalog number (`Tests/ChidoriPersistenceTests/Catalog/RecordedCatalogs/`), so editing a released one fails. For those that write rows, they also compare every row of a small catalog, upgraded up to that migration only, with a recorded one, so that a released one can't write other data, also not through the Swift code that it calls. Each new one adds its record, one of the rows too if it writes any, and a test that opens the recorded catalog before it, with labels, missing items and an unfinished job.
- **If a migration would be too awkward,** a script written for that one change may move the data into a new catalog instead. It works on a copy, checks that every label and chosen folder arrived, leaves the old catalog in place, and is deleted once it has been used. Only what chidori can read again from the NAS may be left out, and only if that doesn't take hours.

### Releasing

Release when something merged is worth using, not after every merge. `just release` does all of it on this Mac:

1. Check that the checkout is clean, that its commit is the latest `origin/main` after a fetch, whatever the branch is called, and that `just check` passes, or that `just merge` noted on this Mac that it passed for the same files and tools.
2. Build `Chidori.app` in the release configuration and sign it with the same local certificate each time, so that macOS keeps its permissions, such as access to the NAS.
3. Ask the user to quit chidori if it is running, and back up the catalog to a local folder with SQLite's backup function, never by copying the file. The backup is named after the installed version and its catalog number. This happens for every release, because the daily backup to the NAS may be up to a day old.
4. Install the app in Applications. Keep the three previous versions and their backups, and also the one with the newest backup from before each of the two newest changes of the catalog: a fault of a migration can show only weeks and many releases later. It goes once two later releases have changed the catalog too.
5. Tag the commit and create a GitHub release with the catalog number and notes generated from the pull request titles. No app is attached.

A failed step stops the release and leaves the installed app working. If only step 5 failed, running it again for the same version and commit only does that step. The [roadmap](../ROADMAP.md#summary) says when agents may run it.

### Going back

Install a previous version again. If it refuses the catalog, also restore the newest backup whose catalog number it knows:

1. Move the current catalog folder aside. Never copy a backup over it: after a crash, SQLite could apply leftover changes to the restored file, and the newer labels would be gone for good.
2. Put the backup into a new, empty catalog folder.

Labels added since the backup are only in the folder that was moved aside. If the problem isn't urgent, fixing it in a new release is better.

## Not needed

- **Notarization, a paid developer certificate and downloads.** They matter for apps that other people download.
- **Release workflows in CI.** The app has to be installed on this Mac anyway, and signing here keeps the certificate off GitHub.
- **Pre-release suffixes, release branches and a changelog file.** There is one user and one line of development, and the GitHub releases list the changes.
- **Automatic updates.** `just release` installs the new version.
