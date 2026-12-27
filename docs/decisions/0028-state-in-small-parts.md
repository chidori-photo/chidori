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

There is no big rewrite. A part moves out when a feature changes it anyway, in a pull request of its own before the feature. The issue lists the parts and when each one is due.

## Alternatives not chosen

- **A framework with one store and reducers.** That is a new package and a new way of writing everything, for one window.
- **A view model for each view.** The grid, the filmstrip, Loupe view and the panel show the same selection, which would then be there several times.
- **A module for each feature.** The compiler would enforce the borders and build smaller pieces, but it isn't possible while everything needs `AppModel`. It is worth another look once most parts are out.
