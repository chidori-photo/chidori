# 0020: Liquid Glass

- **Status:** Accepted — 2026-12-22.
- **Date:** 2026-12-22
- **Decides:** that chidori uses macOS's Liquid Glass, and where.

## Context

The design seed ruled out glass, together with gradients and textures, to keep the attention on the photos. The app therefore grew its own bars: below an empty title bar, three strips with controls take about a fifth of a 900-point window before the first photo. They look like an older Mac app next to Photos on the maintainer's macOS 27, and they repeat what a toolbar and a sidebar do. The maintainer asked for Liquid Glass.

## Decision

- **Glass is the chrome's material, and only the chrome's:** toolbar, sidebar, the later right pane, menus, popovers, and Loupe's controls. Photos, cells, captions, the filmstrip and notices stay matte. [DESIGN.md](../../DESIGN.md) has the rules.
- **It comes from standard components:** a window toolbar, a navigation split view and later an inspector. They bring the right material, Reduce Transparency, Increase Contrast and keyboard access. A custom `glassEffect` is the exception. The toolbar below the grid is one, because macOS has no toolbar for the lower edge of a view.
- **The bars go away instead of turning into glass.** Their controls move to the toolbar, a toolbar over the lower edge of the grid as in Lightroom Classic, the menu bar and the context menus.
- **The oldest supported macOS is 26,** the first with Liquid Glass. The only Mac has 27, so older ones would only mean a second version of every view. 26 itself is accepted untested, because the only Mac and the hosted CI both run 27.

## Amended on 2026-12-24: photos end at the window's toolbar

The grid used to scroll under both toolbars. The buttons in the window's toolbar have glass, but its title and status have no background, only the system's scroll edge effect between them and the photos. Measured over white, gray and black photos, the status had a contrast of 2.8 to 4.0 in light mode and 2.3 to 4.1 in dark mode ([#363](https://github.com/chidori-photo/chidori/issues/363)); the accessibility floor is 4.5. A hard edge effect or a visible toolbar background changed nothing.

- **The grid ends at the lower edge of the window's toolbar.** It still scrolls under its own toolbar, whose glass is mixed with the window's background color.
- **The status has the color of all text.** macOS draws it in its secondary gray, which has only 4.0 in light mode even without photos behind it, and `navigationSubtitle` ignores a color. So chidori sets the color of macOS's own text field, and again whenever macOS makes a new one, as after hiding and showing the toolbar. macOS has no public way to reach it. If an update of macOS changes that, the status is gray again and a test fails.

A title of our own in the toolbar was rejected. SwiftUI's toolbar items don't shrink, so a long folder name pushed itself and all buttons out of the toolbar, and it would have had to imitate everything the system's title does: its place, dragging the window, and its look in an inactive window.

## Rejected

- **Glass backgrounds behind the present bars.** That is glass stacked on glass, takes as much space, and makes text harder to read.
- **A glass filmstrip or glass captions over photos.** They would tint and cover photos, against the Photo-Only Color Rule.
