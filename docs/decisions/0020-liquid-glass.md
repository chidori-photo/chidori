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

Photos scroll beneath it again since 2026-12-31 (below). The color of the status stays.

The grid used to scroll under both toolbars. The buttons in the window's toolbar have glass, but its title and status have no background, only the system's scroll edge effect between them and the photos. Measured over white, gray and black photos, the status had a contrast of 2.8 to 4.0 in light mode and 2.3 to 4.1 in dark mode ([#363](https://github.com/chidori-photo/chidori/issues/363)); the accessibility floor is 4.5. A hard edge effect or a visible toolbar background changed nothing.

- **The grid ends at the lower edge of the window's toolbar.** It still scrolls under its own toolbar, whose glass is mixed with the window's background color.
- **The status has the color of all text.** macOS draws it in its secondary gray, which has only 4.0 in light mode even without photos behind it, and `navigationSubtitle` ignores a color. So chidori sets the color of macOS's own text field, and again whenever macOS makes a new one, as after hiding and showing the toolbar. macOS has no public way to reach it. If an update of macOS changes that, the status is gray again and a test fails.

A title of our own in the toolbar was rejected. SwiftUI's toolbar items don't shrink, so a long folder name pushed itself and all buttons out of the toolbar, and it would have had to imitate everything the system's title does: its place, dragging the window, and its look in an inactive window.

## Amended on 2026-12-29: the toolbar below the grid is a bar

It was a floating capsule of glass with 50 percent of the window's background color. Over photos in dark mode, its text had a contrast of only 4.1 to 4.3 ([#677](https://github.com/chidori-photo/chidori/issues/677)). The maintainer decided on 2026-12-27 to take macOS's own bar instead.

- **The toolbar is a bar with macOS's strong scroll edge effect,** 44 points high as before and as wide as the photos, also in Loupe view and with the filmstrip. Measured in pictures of chidori's window over white, black, colorful and busy photos, all texts and symbols have at least 8.0 in dark and 9.0 in light mode. So the toolbar no longer has a `glassEffect` of its own.
- **It is an accessory of a split view with a single item,** `PhotosAboveToolbar`. Only AppKit's accessory gives an AppKit grid this effect. The item that `NavigationSplitView` has for the photos can take one too, but it also has the filmstrip, so the bar would lie at the window's lower edge, over it.
- **The button for new photos above keeps a background of its own,** because it floats alone: 50 percent of the window's background color instead of 85. With that it has 5.2 over a white photo in dark mode, and with 40 percent only 4.2.

The effect with the hard style came with macOS 26.1. In 26.0 the bar has the default one, which was never tried.

## Amended on 2026-12-30: the right panel is an inspector

It was a plain column beside the photos, whose list had AppKit's older sidebar material. In dark mode that was `#585858` beside a sidebar of `#323232` ([#919](https://github.com/chidori-photo/chidori/issues/919)). macOS's inspector had been given up because it slides and ignores F8 meanwhile.

- **The right panel is macOS's own inspector,** around the whole split view, so its glass goes up to the window's upper edge as the sidebar's does. Measured in pictures of chidori's window, both sides are `#323232` in dark and `#f0f0f0` in light mode, and `#313131` and `#f4f4f4` in an inactive window. Beside white, black, red, blue and yellow photos, all texts in it have at least 6.3.
- **It doesn't slide,** because a SwiftUI transaction turns off its animation, and F8 pressed two, three, five or six times, 0 to 120 ms apart, always ended as it should.
- **It never makes the window wider.** AppKit would do that below 1,200 points, so chidori takes away the window's smallest width for the moment in which the panel appears.
- **What is behind the window** wasn't measured: the pictures are of windows away from every screen, which have nothing behind them.

A glass view of our own was not needed.

## Amended on 2026-12-31: photos scroll beneath the window's toolbar

They ended there since 2026-12-24, because the default scroll edge effect was too weak for the title. The strong one, which came with the toolbar below the grid, is enough. The maintainer decided on 2026-12-27 to use it here too if everything stays readable ([#922](https://github.com/chidori-photo/chidori/issues/922)).

- **An empty accessory asks for the strong effect.** It is the second one of the split view in `PhotosAboveToolbar`, as high as the window's toolbar and right beneath it. In a trial, an accessory of 1 point had made the bar about 20 points higher. macOS puts accessories below the toolbar; without the room that it leaves there, the bar is exactly as high as the toolbar.
- **Measured** on 2026-12-31 on macOS 27.4 in pictures of chidori's window, at 960, 1,100 and 1,440 points, over white, black, colorful, finely checkered and made-up photos: title and status have at least 7.0 in dark and 6.0 in light mode, and the buttons without color 4.9 and 10.7. With the default effect, the status had 5.0 over white photos in dark mode.
- **The blue button** for the next step of the index has white text on macOS's blue glass, which gets brighter over bright photos: 3.7 over white ones in dark mode, 4.8 without photos beneath it. In light mode it has 4.0 either way.
- **Scrolling takes as long as before,** measured on the same day in a debug build on a busy Mac, with 10,000 made-up photos at 120 frames per second, four times each way in turn. At 30, 120 and 600 points per frame, the main thread worked for 2.5, 4.8 and 9.4 ms per frame before (medians), and for 2.5, 4.7 and 9.2 ms now. That leaves out what the window server and the graphics chip do.
- **The messages aren't in the safe area,** only in the grid's `contentInsets`: macOS has the effect in all of the safe area, and photos were blurred there before a message had slid in.
- **What the toolbar covers counts apart from the messages,** because photos stay in place when a message comes but move along with the toolbar when it is hidden.

In macOS 26.0, which has no strong effect, the title lies over photos with the default one. That was never tried.

## Rejected

- **Glass backgrounds behind the present bars.** That is glass stacked on glass, takes as much space, and makes text harder to read.
- **A glass filmstrip or glass captions over photos.** They would tint and cover photos, against the Photo-Only Color Rule.
