Feature: Loupe view
  One photo is shown large in place of the grid, as in Lightroom Classic. The folder
  tree and the filmstrip stay. The large photo is always the active one.

  Rule: One key goes from the grid to a photo and back

    @ui
    Scenario Outline: Opening Loupe view
      Given a photo is active in the grid
      When I <action>
      Then I see it large in place of the grid
      And the folder tree and the filmstrip stay

      Examples:
        | action                                  |
        | press E, Return or Space                |
        | double-click it                         |
        | choose Loupe in the View menu           |
        | click Loupe in the window's toolbar     |

    @ui
    Scenario Outline: The View menu says what I see
      Given I see <what>
      When I open the View menu
      Then <item> has a check mark, and <the other> has none

      Examples:
        | what          | item  | the other |
        | the grid      | Grid  | Loupe     |
        | a large photo | Loupe | Grid      |

    @ui
    Scenario: Opening it without a selection
      Given nothing is selected and I scrolled into a folder
      When I open Loupe view
      Then I see the first photo large that was in view

    @ui
    Scenario: Going back
      Given I scrolled into a folder, selected several photos and opened Loupe view
      When I press G or Escape
      Then the grid shows the same photos in the same place
      And the same photos are selected, and the same one is active
      And the keys act on the grid again

    @ui
    Scenario: Going back from another photo
      Given I went to a photo in Loupe view that is far away in the grid
      When I go back to the grid
      Then I see that photo there

    @ui
    Scenario: Nothing is selected anymore
      Given Loupe view is open
      When I press Command-D
      Then I read that no photo is selected
      And Escape goes back to the grid

    @ui
    Scenario: Another folder
      Given Loupe view is open
      When I open another folder
      Then I see its photos in the grid

  Rule: The keys of the grid work here too

    @domain @ui
    Scenario: The next and the previous photo
      Given one photo is selected and shown large
      When I press the right or the left arrow key
      Then I see the next or the previous photo in the order of the folder, also a random one
      And it is the only one selected, in the filmstrip too
      But at the end of the folder nothing changes

    @domain @ui
    Scenario: Several selected photos
      Given several photos are selected and one is shown large
      When I press the arrow keys
      Then I only go through the selected photos, and they stay selected
      But Home and End select only the first or the last photo of the folder, as in the grid

    @ui
    Scenario: Only the photo I look at
      Given several photos are selected and one is shown large
      When I click one in the filmstrip, selected or not
      Then only that one is selected and shown large, and a change goes only to it
      But with the Command key or the Shift key, a click selects as in the grid

    @ui
    Scenario: Keys while I type
      Given I'm typing a name
      When I press G, E, Z or an arrow key
      Then it goes into the text, and the view stays

  Rule: I see the photo at once, and sharp as soon as possible

    @ui
    Scenario: The thumbnail comes first
      Given the NAS takes a while
      When I go to a photo in Loupe view
      Then I see its thumbnail at once
      And the sharp photo takes its place without moving or changing its size

    @ui
    Scenario: Displays with different resolutions
      When I show a photo on a display with one or with two pixels per point
      Then it has exactly as many pixels as the display can show

    @ui
    Scenario: Resizing the window
      Given a photo is shown large
      When I drag the edge of the window
      Then the photo gets smaller or larger with it
      And it is loaded again only once I let go
      And when I hide or show the sidebar, it is loaded again only once that has stopped sliding

    @ui
    Scenario Outline: Zooming
      Given a photo is shown as large as the view, and the level used last is 100%
      When I <action>
      Then one pixel of the photo is one pixel of the display
      When I do it again
      Then I see the whole photo

      Examples:
        | action               |
        | press Space or Z     |
        | click the photo      |

    @ui
    Scenario: Holding Space
      Given a photo is shown as large as the view, and the level used last is 100%
      When I hold Space down
      Then it goes to 100% and stays there

    @domain @ui
    Scenario: Enlarging small photos
      Given a photo with fewer pixels than the view has room for, and the level used last is 100%
      When I show it in Loupe view
      Then it is as large as the view, with the same proportions and nothing cut off
      And Space, Z or a click shows it at 100%, which is smaller, and the pointer says so
      When I turn off Enlarge Small Photos in the View menu
      Then it has its own size
      And chidori remembers the choice when I open it again

    @ui
    Scenario: The place I click
      Given a photo is shown as large as the view
      When I click something in it
      Then it is still under the pointer, at every level
      And I can drag and scroll to the rest of the photo
      And it goes exactly as far as my hand, however slowly I move it
      And nothing beside the photo comes into view where it is larger than the view

    @ui
    Scenario Outline: A photo that can't be shown large
      Given a photo that <problem>
      When I show it in Loupe view
      Then I keep seeing its thumbnail
      And I read why below it, with what helps if something does, and VoiceOver says it
      And the tooltip of its thumbnail says the same, and names a command where I have a button here
      And nothing of that is cut off in the smallest window
      And the next photo is shown

      Examples:
        | problem                            |
        | is missing                         |
        | is damaged                         |
        | is on a NAS that doesn't answer    |
        | takes too long                     |
        | needs more memory than there is    |

    @ui
    Scenario: Neither the photo nor its thumbnail can be shown
      Given a photo and a video without thumbnails
      When the photo is still being loaded
      Then I see the symbol for loading
      When it turns out to be damaged, and no thumbnail can be made of either
      Then I see the symbol for that in Loupe view, and not the one for loading

    @ui
    Scenario: Trying again
      Given a photo took too long, or there wasn't enough memory for it
      When I choose Try Again
      Then I see it sharp

    @ui
    Scenario: After an outage
      Given the photo in Loupe view couldn't be loaded, or not with every pixel, because the NAS was away
      When the connection check passes again and I do nothing
      Then I see the photo sharp
      But if it fails again, it isn't read once more before the next outage
      And a photo that I left meanwhile isn't read

    @ui
    Scenario: Checking for changes tries the photo again
      Given a photo in Loupe view is missing or couldn't be read, and then I put that right
      When I choose Check for Changes
      Then I see it sharp

    @ui
    Scenario: Zooming needs the photo
      Given a photo couldn't be loaded
      When I look at its thumbnail in Loupe view
      Then I can't zoom, and the button and the pointer say so
      When I choose Try Again and see it sharp, or go to the next photo
      Then I can zoom again

    @ui
    Scenario: A video
      When I show a video in Loupe view
      Then I see its still image
      And a button opens it in the external player

    @ui
    Scenario: A video that I filmed upright
      Given my phone stored it lying on its side, with a note to turn it
      When I show it in Loupe view
      Then its still image is higher than wide, and nothing in it is stretched
      And it has the same shape in the grid and in the filmstrip

  Rule: I look as closely as I want

    The levels are the whole photo (Fit), 50%, 100%, 200% and 400%. At 100%, one pixel of
    the photo is one pixel of the display.

    @ui
    Scenario Outline: One level after the other
      Given a photo is shown as large as the view, and has many more pixels
      When I <action>
      Then I see it at 50%, then at 100%, at 200% and at 400%
      And at 200% one pixel of the photo is exactly two by two pixels of the display, on every display
      And at 400% nothing happens anymore
      When I go the other way
      Then I see the same levels again until I see the whole photo

      Examples:
        | action                                 |
        | press = or Command-=                   |
        | choose Zoom In in the View menu        |

    @ui
    Scenario Outline: Only levels that show more
      Given a photo that is at <fit> when it is as large as the view
      Then its levels are <levels>

      Examples:
        | fit                         | levels                   |
        | 25%                         | Fit, 50, 100, 200, 400%  |
        | 67%                         | Fit, 100, 200, 400%      |
        | 100%                        | Fit, 200, 400%           |
        | 117%, because it is enlarged | 100%, Fit, 200, 400%    |
        | 233%, because it is enlarged | 100%, Fit, 400%         |

    @ui
    Scenario: Back to the level I used last
      Given I looked at a photo at 200%
      When I press Space or Z, or click the photo
      Then I see the whole photo
      When I do it again
      Then I see it at 200%
      And also after I have opened chidori again

    @ui
    Scenario: A photo without the level I used last
      Given I zoomed to 50% with =, -, Command-= or Command--
      When I press Space on a photo that is larger than that as a whole
      Then I see it at 100%, the next larger level that it has
      When I go back to a photo that has 50% and press Space until I see it larger than the view
      Then I see it at 50%, because that is the level I chose

    @ui
    Scenario: The keys in the grid
      Given I see the grid
      When I press =, -, Command-= or Command--
      Then the thumbnails get larger or smaller, and Zoom In and Zoom Out are gray

    @ui
    Scenario: A level that the window has outgrown
      Given a photo is shown at 50%
      When I make the window so large that the whole photo is larger than that
      Then I see the whole photo, without any motion
      When I make the window small again
      Then I see the photo at 50%

    @ui
    Scenario: The next photo
      Given a photo is shown at 50%
      When I go to a photo that is larger than that as a whole
      Then I see it whole
      And the photo after that is at 50% again

    @ui
    Scenario: Crisp pixels
      Given a photo is shown at 200% or 400%
      Then each of its pixels is a square with sharp edges
      But a thumbnail in its place and an enlarged small photo are smooth
      And when I move a photo at 50%, it doesn't flicker

    @services @ui
    Scenario: The levels need nothing more from the NAS
      When I go through all levels of a photo
      Then it was loaded with all its pixels only once

  Rule: Zooming shows which part of the photo I go to

    In these scenarios, the level used last is 100%.

    @ui
    Scenario: The photo grows and shrinks
      Given a photo is shown as large as the view
      When I press Space or Z, or click the photo
      Then it grows to 100% within 180 ms, fast at first and slower toward the end
      And it ends on whole pixels, where it would be without the motion
      When I do it again
      Then it shrinks to the whole photo in the same way

    @ui
    Scenario: The spot I click stays under the pointer
      Given a photo is shown as large as the view
      When I click a spot in it
      Then the spot stays under the pointer while the photo grows
      But near the photo's edge it goes straight to where the edge lets it be
      When I use a key instead
      Then the middle of the photo stays in the middle

    @ui
    Scenario Outline: I don't have to wait for it
      Given the photo is still growing
      When I <action>
      Then it is at 100% at once
      And <result>

      Examples:
        | action                       | result                                |
        | press the right arrow key    | I see the next photo                  |
        | click                        | it shrinks from there                 |
        | drag                         | it follows the pointer                |
        | scroll                       | it scrolls                            |
        | resize the window            | it has its place in the new size      |

    @ui
    Scenario: Another photo is there at once
      Given the photo is still growing
      When I go to another photo in any way
      Then that one is at 100% without any motion

    @ui
    Scenario: Only my own zooming moves the photo
      Given I look at photos at 100%
      When I go to a photo that can't be loaded and is therefore shown whole
      Then it is there without any motion
      And also when I choose Try Again and see it at 100%

    @ui
    Scenario: The sharp photo arrives while it grows
      Given the NAS takes a while
      When I zoom to 100% and the sharp photo arrives before the end
      Then I see it sharp at once, and it grows on without a jump
      And it was loaded as often and as soon as without the motion
      When I zoom back and the whole photo arrives before the end
      Then it shrinks on without a jump

    @ui
    Scenario: Everything else is there at once
      When I zoom
      Then the pointer, the button and VoiceOver say how the photo is shown before it has stopped growing

    @ui
    Scenario: Reduce Motion
      Given Reduce Motion is on in the system settings
      When I zoom
      Then the photo is at 100% at once
      And when I turn Reduce Motion on while it grows, it stops growing and is at 100%

  Rule: The large photo has the context menu of the grid

    @ui
    Scenario: The context menu
      Given a photo or a video is shown large
      When I right-click it
      Then I can choose the same as in the grid
      And what isn't possible isn't there
      And the choice is for the photo that I clicked, or for all selected photos if there are several

  Rule: What I change goes to all photos that I selected

    @ui
    Scenario Outline: A change with several photos selected
      Given Loupe view is open and I selected several photos in the filmstrip
      When I <change>
      Then all of them have it, and no other photo changes
      And one Undo gives each back what it had
      And all of them stay selected

      Examples:
        | change                                                             |
        | add or remove a keyword                                            |
        | press a key for stars, a label or rejecting                        |
        | choose one in the menu bar, below the photo or in the context menu |

    @ui
    Scenario: I see how many photos a change goes to
      Given Loupe view is open and I selected several photos
      Then I read below the photo how many are selected, also without the right panel and in the narrowest window
      And the panel, the menus and the boxes are about all of them

  Rule: VoiceOver can use it

    @ui
    Scenario: What VoiceOver reads
      Given a photo is shown large
      Then it is described by its name, date and color label
      And when I go to another photo, VoiceOver says the same about that one
      And it says whether I see the whole photo or at which level, such as 200%
      And the buttons for zooming and for the external player have names
      When I zoom
      Then VoiceOver says how the photo is shown now
