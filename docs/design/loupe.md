# Loupe view

Part of [DESIGN.md](../../DESIGN.md#layout).

What else is about Loupe view is with the [toolbars](window.md), the [keys](keyboard.md) and the [context menu of a photo](menus.md#photos).

## Zoom

- **The zoom levels** are Fit, 50%, 100%, 200% and 400%.
  At 100%, one pixel of the photo is one pixel of the display, so a Retina display shows it small.
  A photo has only the levels that show more than Fit, and 100% also where Fit enlarges it and 100% is therefore smaller.
  `Space`, `Z` and a click go to the level used last, at first 100%, which chidori remembers.
  If the photo doesn't have that one, they go to the next larger one, or to 100% if there is none, but chidori still remembers the level that the user chose.
  Only a step with `⌘=`, `⌘-`, `=` or `-` chooses one.
  Above 100%, pixels stay squares with sharp edges, because there the user looks at pixels; an enlarged photo at Fit is smooth.
- **The zoom stays** when going to another photo, as in Lightroom.
  One that doesn't have the level is shown whole, and the next one that has it is at that level again.
  The same goes for a window that gets so large that Fit shows more than the level.
- **Fit enlarges small photos,** as in Lightroom.
  100% shows them at their own size, and turning off View > Enlarge Small Photos never enlarges them.
  chidori remembers that.

## A photo that can't be shown

Below the photo, one line says why, and what helps if something does, in the words of the tooltip of its thumbnail ([The Thumbnail Tooltip Rule](grid.md#the-thumbnail-tooltip-rule)).
It gets a second line where the photos have little room, and is never cut off.
If the same file could load the next time, Try Again is beside it instead of the advice to try again.
After an outage, the photo loads by itself once the connection check passes, once for each outage.
Try Again in its context menu, which the tooltip names, tries it again too, also if it is damaged, and so does Check for Changes.
