<img src="Assets/AppIcon/chidori-icon.svg" alt="" width="96">

# chidori

A macOS app for browsing, labeling and organizing one very large photo library where it already is: about 3.5 million photos on a NAS.

chidori never changes a photo or video, and copies none on import. Keywords, color labels, ratings and collections are saved in a catalog of its own on the Mac.

> [!IMPORTANT]
> I build chidori for myself, for one Mac and one photo library. It comes without support, and it has never been tested anywhere else.

## What it does

- **Browse** folders with any number of photos in a grid, or one photo large, in a sorted or a random order that stays the same while you look around
- **Label** with a single key: stars, colors and rejected photos, for everything that is selected, and with undo
- **Add keywords** by typing, also nested ones such as Italy > Rome
- **Collect** photos in smart collections, by rules about folders, keywords, labels, ratings, dates and more
- **Keep up** with changes on the NAS: what you added follows photos that were moved or renamed outside of chidori
- **Back up** the catalog to the NAS and iCloud Drive

Renaming and moving files, and simple edits such as cropping, are [planned](docs/ROADMAP.md).

## Build it

You need a Mac with macOS 26 or later, Xcode 27.3 and [just](https://just.systems). For videos, chidori uses ffmpeg from Homebrew.

```sh
brew install just ffmpeg
just run
```

This opens a development build with a catalog of its own. `just --list` shows everything else.

## How it's built

Swift 6 with AppKit and SwiftUI, and SQLite through [GRDB](https://github.com/groue/GRDB.swift). Nearly all of the code is written by coding agents, which follow [AGENTS.md](AGENTS.md).

| Read | For |
|---|---|
| [PRODUCT.md](PRODUCT.md) | what chidori is, and what it isn't |
| [docs/ROADMAP.md](docs/ROADMAP.md) | what comes next, and the decisions so far |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | how the code is organized, and the rules it never breaks |
| [DESIGN.md](DESIGN.md) | how it looks and behaves |

## Contributing and license

I don't accept issues or pull requests from others, because I don't want to maintain what I don't need. You're welcome to [fork it](CONTRIBUTING.md) and make it the basis of your own project, under the [MIT License](LICENSE.md).
