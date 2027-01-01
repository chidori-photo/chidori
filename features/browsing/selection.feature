Feature: Select several photos
  I select photos as in Lightroom Classic. One of the selected photos is active: it
  is the one that Loupe view and the details show. The grid and the filmstrip
  always show the same selection.

  Rule: The mouse and the keyboard select in the grid and in the filmstrip

    @domain @ui
    Scenario: Clicking
      When I click a photo
      Then only that photo is selected, and it is active
      When I click another one with the Command key
      Then both are selected, and the first one stays active
      When I click one of them with the Command key again
      Then it isn't selected anymore
      When I click empty space or press Escape
      Then nothing is selected

    @domain @ui
    Scenario: Another active photo
      Given several photos are selected
      When I click one of them, or open its context menu
      Then it becomes the active one, and all of them stay selected
      But in Loupe view, a click selects only that one

    @ui
    Scenario: The context menu of a photo that isn't selected
      Given several photos are selected
      When I open the context menu of another photo in the grid or the filmstrip
      Then the menu is only about that one
      And the same photos stay selected, and the same one is active

    @domain @ui
    Scenario: The active photo leaves the selection
      Given several photos are selected
      When I click the active one with the Command key
      Then the nearest selected photo becomes the active one

    @domain @ui
    Scenario: A range
      Given I clicked a photo
      When I click another one with the Shift key
      Then both and all between them are selected, in the order I see
      And the photo I clicked first stays active
      When I click a photo between them with the Shift key
      Then the range ends there

    @domain @ui
    Scenario: A range with the keyboard
      Given I clicked a photo
      When I press the arrow keys with the Shift key
      Then the range grows and shrinks photo by photo, or row by row in the grid
      And I see the whole photo at its end
      When I press an arrow key without the Shift key
      Then only the photo beside the active one is selected

    @ui
    Scenario: The keyboard starts with what I see
      Given nothing is selected and I scrolled into a folder
      When I press an arrow key
      Then the first photo that I see is selected

    @ui
    Scenario: A photo I select elsewhere
      Given I scrolled into a folder
      When I select a photo with a menu or in the filmstrip, also one that is in view
      Then it comes to the middle of the grid, as far as the folder goes on

    @ui
    Scenario Outline: The selection is gray where the keys don't go
      Given photos and a folder are selected
      When <what> has the keyboard
      Then the selection is blue <where>, and gray everywhere else, also on photos that come into view later

      Examples:
        | what            | where            |
        | the grid        | in the grid      |
        | the filmstrip   | in the filmstrip |
        | the folder tree | in the tree      |
        | the large photo | nowhere          |
        | another window  | nowhere          |

    @ui
    Scenario Outline: The keys of Lightroom Classic
      Given several photos are selected
      When I press <key> or choose <item> in the <menu> menu
      Then <result>

      Examples:
        | key                 | item                     | menu | result                                                       |
        | Command-D           | Select None              | Edit | nothing is selected                                          |
        | Shift-Command-D     | Select Only Active Photo | Edit | only the active photo is selected                            |
        | the slash           | Deselect Active Photo    | Edit | the nearest selected photo becomes active                    |
        | the left arrow key  | Previous Photo           | View | only the photo before the active one is selected             |
        | the right arrow key | Next Photo               | View | only the photo after the active one is selected              |
        | Home                | First Photo              | View | only the first photo of the view is selected, and I see it   |
        | End                 | Last Photo               | View | only the last photo of the view is selected, and I see it    |

    @ui
    Scenario: Those keys while I type
      Given I'm typing a name
      When I press the slash, Home or End
      Then it goes into the text, and the selection stays

    @ui
    Scenario: The arrow keys, Home and End outside the photos
      Given something other than the photos has the keyboard, such as the folder tree
      When I press an arrow key, Home or End
      Then that gets the key, and the selected photos stay the same

    @ui
    Scenario: Choosing an item with a key in the open menu
      Given a text or something else has the keyboard
      When I open a menu, go to an item with the arrow keys and press Return, Enter or the space bar
      Then the item does the same as with the mouse, and the text stays as it is

    @domain @ui
    Scenario: The whole view
      Given a folder with 10,000 photos, most of which aren't loaded yet
      When I press Command-A
      Then all of them are selected without being loaded
      And the photos stay where they are

    @ui
    Scenario Outline: Select All means the photos
      Given I opened a folder and <place> has the keyboard
      When I press Command-A or choose Select All in the Edit menu
      Then all photos of the folder are selected
      And <place> keeps the keyboard, and the grid stays where it is
      And the same folders are selected in the folder tree
      When I press Command-D
      Then no photo is selected

      Examples:
        | place               |
        | the folder tree     |
        | the Keyword List    |
        | the grid            |
        | the filmstrip       |
        | Loupe view          |
        | nothing             |

    @ui
    Scenario: Select All while I type
      Given I'm typing in a text field
      When I press Command-A or choose Select All in the Edit menu
      Then the text is selected, and the selected photos stay the same

    @ui
    Scenario: Select All while a sheet or a question is open
      Given a sheet or a question is open
      When I press Command-A or Command-D
      Then the selected photos and folders stay the same

    @ui
    Scenario: Select All without photos
      Given no folder is open, or the open folder shows no photos
      Then Select All is disabled in the Edit menu
      And Command-A doesn't select the folders in the folder tree

  Rule: The selection stays with its photos

    @domain @ui
    Scenario Outline: The view changes
      Given several photos are selected
      When <change>
      Then the same photos are selected, and the same one is active

      Examples:
        | change                                     |
        | new photos appear in the folder            |
        | I choose another sort order                |
        | I shuffle the photos                       |
        | I change the size of the thumbnails        |

    @domain @ui
    Scenario: A photo takes the place of a selected one
      Given several photos are selected, in any sort order, with or without the photos of subfolders
      When chidori finds out that one of them is a photo that was moved here
      Then that photo is selected in its place
      But if the selected one is there again before I see that, it stays selected, and nothing takes its place later

    @ui
    Scenario Outline: Another photo is saved where the selected one was
      Given a photo is selected, in any sort order, with or without a filter and the photos of subfolders
      And chidori finds out that it is a photo that was moved here
      When another photo is saved in its place <when>
      And I label the selected photo
      Then the other photo gets no label, and I have to select it before I can label it

      Examples:
        | when                                       |
        | before chidori finds that out              |
        | after that, before the window shows it     |
        | while the filter is still looking          |

    @domain @ui
    Scenario: A selected photo is gone
      Given several photos are selected
      When one of them leaves the view
      Then the others stay selected
      And if it was the active one, the nearest selected photo becomes active

    @domain @ui
    Scenario Outline: The order changes under a range
      Given I selected a range with the Shift key
      When <change>
      Then the same photos stay selected
      When I select with the Shift key again
      Then a new range starts at the active photo, and only what I see in it is added

      Examples:
        | change                                                                   |
        | indexing ends and the photos are shuffled again                          |
        | an order that was ready before I canceled another one appears            |
        | I reshuffle the photos                                                   |
        | I choose another sort order                                              |
        | a photo gets another date and leaves the middle of the range or joins it |
        | I clear a filter and hidden photos appear in the range                   |

    @domain @ui
    Scenario: A range goes on while its photos stay together
      Given I selected a range with the Shift key
      When photos appear outside it, or some of its photos leave the view
      And I click a photo in it with the Shift key
      Then the range ends there

    @ui
    Scenario: Opening chidori again
      Given several photos were selected when I quit
      When I open chidori again
      Then the same photos are selected, and the same one is active
      But if there were more than 1,000, only the active one is
      And a photo that is gone, or that isn't the same one anymore, isn't selected

  Rule: I can tell what is selected

    @ui
    Scenario: The active photo looks different
      Given several photos are selected
      Then their cells are lighter than the others in dark mode, and darker in light mode
      And the cell of the active one goes a step further
      And only the active one has an outline, which fills the space around it and covers nothing of the photo
      And I can tell all of this in the grid and in the filmstrip, whatever the photos show, whether they are rejected, missing or still loading, and whether the outline is blue or gray
      And I can read what is there

    @ui
    Scenario: A single selected photo is the active one
      When I select only one photo
      Then it looks like the active one of several

    @ui
    Scenario: The number of selected photos
      When I select several photos, in the grid or in Loupe view
      Then I read how many of all that I see are selected, such as "12 of 240 selected"
      And where there is no room for that, I read how many are selected, also in the narrowest window
      And its tooltip and VoiceOver say all of it
      And nothing else in the toolbar moves when I select several photos, more, or only one again

    @ui
    Scenario: VoiceOver
      When the selection changes
      Then VoiceOver says how many photos are selected and which one is active
      And I can select a photo, and add it or remove it, with VoiceOver's own commands

  Rule: The photos have the keyboard unless I am somewhere else

    @ui
    Scenario Outline: Photos that come into the window
      Given nothing else in the window has the keyboard
      When <this happens>
      Then the photos have the keyboard: the selected one is blue, and all keys work

      Examples:
        | this happens                                                        |
        | I open chidori, and the photo from last time is selected            |
        | I close the window and open it again                                |
        | I open another folder without the folder tree                       |
        | I take off a filter that hid all photos                             |
        | I hide the folder tree in an empty folder, and open one with photos |

    @ui
    Scenario Outline: Staying where I am
      Given <place> has the keyboard
      When another folder opens, or photos come back into the window
      Then <place> keeps the keyboard

      Examples:
        | place                         |
        | the folder tree               |
        | the list in the right panel   |
        | the field for adding keywords |
        | a sheet                       |

    @ui
    Scenario: Going on with the folder tree
      When I click a folder in the tree, and its photos appear
      Then the arrow keys go to the next folder

    @ui
    Scenario: Switching between the grid and Loupe view
      Given the folder tree has the keyboard
      When I switch to Loupe view or back with the buttons in the toolbar
      Then the photos have the keyboard, because I go on with them

    @ui
    Scenario: A menu below the photos
      Given the menu for the rating or the color label below the photos has the keyboard
      When I choose something in it
      Then the photos have the keyboard, and the next key is about them
      But if I use the menu with the mouse, the keyboard stays where it is

  Rule: What is about one photo uses the active one

    @ui
    Scenario: Actions with several photos selected
      Given several photos are selected
      When I use Loupe view, Reveal in Finder or Open in External Player
      Then only the active photo is used
