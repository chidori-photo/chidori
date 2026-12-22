# 0018: Versions and releases

- **Status:** Accepted — 2026-12-22.
- **Date:** 2026-12-22
- **Decides:** how chidori is versioned, released and rolled back, and which builds may open the real catalog.

## Context

chidori has one user, one Mac and no public API, and isn't distributed. A version therefore has three jobs: say which build is installed, allow going back when a release breaks something, and protect the catalog, which holds the user's labels.

Until now the app only runs through `just run`, which opens the real catalog. An unfinished branch could change it for good.

## Decision

### Versions

Semantic Versioning, with the roadmap as the measure:

| Version | When |
|---|---|
| `0.0.1`, `0.0.2`, … | Builds used before the MVP is done, starting with the first real group (step 8 of [#102](https://github.com/chidori-photo/chidori/issues/102)) |
| `0.1.0` | The MVP: M1 to M5 and the integration allowance |
| `0.2.0`, `0.3.0`, `0.4.0` | The roadmap releases v0.2 to v0.4 |
| `0.x.1`, `0.x.2`, … | Everything between two roadmap releases |
| `1.0.0` | After v0.4 and the final hardening |

- The Git tag `v<version>` is the only source of the version. A build made any other way calls itself a development build.
- **The catalog has its own number:** its newest migration. The app shows both, such as "0.1.3, catalog v8". A catalog change doesn't decide the app version, but the release notes name it.

### Catalogs

- **Only an installed release opens the real catalog**, thumbnail cache and settings. Every other build, including `just run`, uses its own ("Chidori Dev"). The release build has to identify itself, so a build that doesn't can't open the real catalog by mistake.
- **The app refuses to open a catalog from a newer version** and says so. It leaves the file unchanged.

### Releasing

Release when something merged is worth using, not after every merge. `just release` does all of it on this Mac:

1. Check that the checkout is clean and is the latest `main`, and that `just check` passes.
2. Build `Chidori.app` in the release configuration and sign it with the same local certificate each time, so that macOS keeps its permissions, such as access to the NAS.
3. Ask the user to quit chidori if it is running, and copy the catalog to a local backup folder. This happens for every release, because daily backups only arrive with M5.
4. Install the app in Applications. Keep the three previous versions, each with the backup made just before it was replaced.
5. Tag the commit and create a GitHub release with notes generated from the pull request titles. No app is attached.

A failed step stops the release and leaves the installed app working. Steps 1 and 2 change nothing outside the checkout. Agents run it only when the maintainer asks for a release.

### Going back

Open a previous version again. If the catalog changed in between, also restore the backup made before the update; labels added since then are lost. If the damage isn't urgent, fixing it in a new release is better.

## Not needed

- **Notarization, a paid developer certificate and downloads.** They matter for apps that other people download.
- **Release workflows in CI.** The app has to be installed on this Mac anyway, and signing here keeps the certificate off GitHub.
- **Pre-release suffixes, release branches and a changelog file.** There is one user and one line of development, and the GitHub releases list the changes.
- **Automatic updates.** `just release` installs the new version.
