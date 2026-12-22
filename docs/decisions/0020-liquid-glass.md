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

- **The oldest supported macOS is 26,** the first with Liquid Glass. The only Mac has 27, so older ones would only mean a second version of every view.

- **The oldest supported macOS is 26,** the first with Liquid Glass. The only Mac has 27, so older ones would only mean a second version of every view.

## Rejected

- **Glass backgrounds behind the present bars.** That is glass stacked on glass, takes as much space, and makes text harder to read.
- **A glass filmstrip or glass captions over photos.** They would tint and cover photos, against the Photo-Only Color Rule.
