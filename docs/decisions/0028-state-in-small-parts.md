# 0028: State of the window lives in small parts

- **Status:** Accepted — 2026-12-27.
- **Date:** 2026-12-27
- **Decides:** where new state of the window goes, and what keeps `AppModel` from growing ([#789](https://github.com/chidori-photo/chidori/issues/789)).

## Context

`AppModel` and its 29 extension files had 8,900 lines on 2026-12-26 and stored roughly 200 values. 55 of the 171 commits since 24 December changed `AppModel.swift`. An extension file moves code, not state, so every feature still met the others in one class. That limits what can be built at the same time, and rules about the state could only be tested through the whole model.

## Decision

`AppModel` stays the one model of the window, but it consists of parts, such as `FilterState`, `CollectionListState` and `ThumbnailsInMemory`.

1. **A part owns its state and the rules about it.** It is a small type in the folder of its feature, `@MainActor`, and `@Observable` where a view watches it.
2. **A part knows neither `AppModel` nor another part.** What it needs comes in as a port, a value or a function. So its tests need neither, and take milliseconds.
3. **What concerns several parts stays in `AppModel`,** such as opening a folder, a refresh, and quitting.
4. **What isn't about the window belongs in a service** ([#489](https://github.com/chidori-photo/chidori/issues/489)).
5. **`AppModel` never stores more values than today.** `AppModelSizeTests` counts them while it runs. It also fails when there are fewer, until its limit is lowered to the new number. Otherwise the room that one part made would be filled again. A new part takes one place in `AppModel`, so something else has to move out with it.

6. **A part is done when the tests of its rules build it without `AppModel`.** Values alone in a class of their own satisfy the count of rule 5, but no rule is easier to test or change for it ([#939](https://github.com/chidori-photo/chidori/issues/939)). Tests through the window stay for what only the window shows.

There is no big rewrite. A part moves out when a feature changes it anyway, in a pull request of its own before the feature. The issue lists the parts and when each one is due.

## Which parts are done

These are the parts that `AppModel` holds, as of 2026-12-27, by the code and its tests. Update a row when its part changes.

| Part | Done | Rules that are still in `AppModel`, or tested only through it |
|---|---|---|
| `ThumbnailsInMemory` | Yes | |
| `DockProgress` | Yes | |
| `NewPhotosAbove` | Yes | |
| `PlaceChanges` | Yes | |
| `PhotosInMenu`, `OpenedMenu` | Yes | |
| `ReplacedItems` | Yes | |
| `SeenPhotos` | No | When the details of photos that the user selected without seeing them are read (`UnseenSelection`). What pictures showed, which large photo is shown, and which photos were active, is tested without it |
| `WaitingFolderChecks` | Yes | |
| `ShownCheck` | Yes | |
| `LibraryWork` | Yes | |
| `CollectionCounts` | Yes | |
| `LastChange` | No | What happens to keywords that are new, renamed or deleted. Which change is repeated is tested without it |
| `RefusedChanges` | Yes | |
| `VolumeState` | Yes | |
| `ProblemState` | No | When a failure is news for VoiceOver, and that asking for the details again opens them again. Dismissing messages is tested without it |
| `FilterState` | No | When to search again and what ends a filter are in `AppModel+Filter.swift`. Only when the row above the photos is there, and which filter it names, is tested without it |
| `LoadedMediaItems` | No | What a menu is told about many photos, and which details have to be read again. Which ones are released is tested without it |
| `KeywordListState` | No | Nearly all. Only what happens to the rows when a keyword moves is tested without it |
| `CollectionListState` | No | All but which rows are open (`OutlineMemory`) |
| `FolderTreeState` | No | When to count. Which folders are open (`OutlineMemory`) is tested without it |
| `PhotoComparison` | No | When to compare is in an extension of `AppModel`. Only the pause before it is tested without it |
| `LabelNaming` | No | All. Saving a name is in an extension of `AppModel` |
| `FilmstripSize` | No | Steps, dragging and limits. Only reading a saved value is tested without it |
| `SideSections`, `SectionDivision` | No | Which sections are open, and when lines stay because of the pointer. Steps, dragging, limits and what is saved are tested without it |
| `LoupeZoom` | No | Which size of a photo counts, and which level is remembered. Only the setting for small photos is tested without it |
| `FolderList` | No | What Index Folder does with missing folders and those below the root folder, and new labels. The root folder and what a listing adds are tested without it |
| `PacedCount`, `KeywordEntry`, `KeywordsChangedDuringLoad` | No | All |
| `TryAgain` | No | When Try Again is offered and what it does |
| `OutageLosses` | No | All. They are in `AppModel+Recovery.swift` |

## Alternatives not chosen

- **A framework with one store and reducers.** That is a new package and a new way of writing everything, for one window.
- **A view model for each view.** The grid, the filmstrip, Loupe view and the panel show the same selection, which would then be there several times.
- **A module for each feature.** The compiler would enforce the borders and build smaller pieces, but it isn't possible while everything needs `AppModel`. It is worth another look once most parts are out.
