# Forms and sheets

## Shuffle settings: editing a draft

`ChidoriApp/Browser/Shuffle` has a form that changes nothing until the user applies it:

- **A draft is a value.** `ShuffleSettingsDraft` is a struct with all rules for editing, so tests need no window. The view keeps it in `@State`. SwiftUI sets that from the initializer only when the view first appears, so later updates from the app don't overwrite what the user typed.
- **`$draft.strategy`** is a `Binding`: it lets a control read and change one property of the draft.
- **Values in, closures out.** The view gets the draft as a value and reports what the user applied through a closure. It doesn't know `AppModel` or `UserDefaults`, so previews and tests can show it with anything.
- **`tag` in a `Picker`** must have exactly the type of the selection. Otherwise the picker shows nothing as selected, without an error.
- **What is remembered** is a value of its own, `ShuffleOptions`. The draft and the menu both ask it for the settings of a strategy, so they can't differ.
- **`UserDefaults(suiteName:)` with a file path** keeps settings in that file. The tests use it to stay out of `~/Library`.

## Rules of a smart collection: AppKit controls in a SwiftUI list

`CollectionEditorView` is SwiftUI, but the menus, buttons and fields in its rows are AppKit's (`RuleControls.swift`). SwiftUI's buttons and menus take the keyboard only while Keyboard Navigation is on in System Settings, and rules have to work with the keys alone.

- `NSViewRepresentable` puts an AppKit view into a SwiftUI one. SwiftUI calls `makeNSView` once and `updateNSView` after each change. The `Coordinator` lives as long as the view and is the target of its action, because a `struct` can't be one.
- Every AppKit window has a *first responder*, the view that gets the keys. `RuleFocus` remembers the controls of each row and makes one of them that, or the list. It keeps only `weak` references: they become nil when SwiftUI throws a view away.
- `RuleDraft` is an enum inside a struct inside an enum: a group holds rows, and a row can be a group. A change goes down to the row with a number and builds the groups on the way again. All of this is a value, so the tests need no window.

## Quitting while a sheet is open

AppKit refuses `⌘Q`, logging out and shutting down while a window has a sheet, without a word, unless the sheet's `preventsApplicationTerminationWhenModal` is false. SwiftUI has no modifier for that, so `.letsQuit()` puts an empty `NSView` into the sheet that sets it. AppKit then closes the sheet first, which sets the binding of `sheet(item:)` to nil, and only then asks the app delegate. So that binding decides whether something has to be saved or asked first. A `confirmationDialog` must not get this: AppKit closes an alert by choosing its first button, such as Delete.
