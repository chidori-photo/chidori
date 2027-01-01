Feature: The library window
  The window is laid out like Lightroom Classic's Library: folders on the left,
  photos in the middle with their toolbar below, and a filmstrip. The photos keep
  most of it. No toolbar hides one that I'm looking for.

  Rule: The sidebar shows the folders

    @ui
    Scenario: Hiding the folders
      When I hide the sidebar with its button, in the View menu or with the keyboard
      Then the photos take its place
      When I show it again
      Then it is as wide as before

    @ui
    Scenario: The first folder is in view
      When I open chidori, hide and show the sidebar, or resize the window
      Then the topmost folder of the tree isn't covered by anything

    @ui
    Scenario Outline: The photos stay in view when their area changes
      Given I scrolled far down in a folder with 10,000 photos
      When I <change>
      Then I still see the photo that was at the top
      And when I undo that, I see the same photos as before
      But if I scroll meanwhile, I stay where I scrolled to

      Examples:
        | change                    |
        | hide the sidebar          |
        | drag the sidebar's edge   |
        | resize the window         |

  Rule: The toolbar says where I am

    @ui
    Scenario: The open folder is the window's title
      When I open a folder
      Then the window's title is the folder's name
      And below it I read how many photos I see
      And before that its state, unless it is indexed

    @ui
    Scenario Outline: What takes the place of the line below the title
      Given an indexed folder with 5 photos is open
      When there is <something>
      Then I read "<line>" below the title

      Examples:
        | something                                       | line                    |
        | a check for changes, also one that I started    | 5 photos                |
        | a backup, or photos are being read              | 5 photos                |
        | an index job that chidori started by itself     | 5 photos                |
        | an index job that I started                     | Indexing 1 of 7 folders |
        | an index job that I paused                      | Indexing paused         |
        | no volume                                       | Volume unavailable      |

    @ui
    Scenario Outline: The number of photos below the title
      Given a folder with 5 photos and videos, and 3 more in its subfolders
      When <I see>
      Then I read <number> below the title and in the details, as in the filter bar

      Examples:
        | I see                                             | number        |
        | the folder                                        | 5 photos      |
        | it with the photos in subfolders                  | 8 photos      |
        | only 2 of the 5, because I filter                 | 2 of 5 photos |
        | a folder in which nothing is indexed              | no number     |
        | an indexed folder without photos                  | 0 photos      |

    @ui
    Scenario Outline: I can read the title and the status whatever photos there are
      Given a folder with only <photos> photos
      When I scroll through them in light or in dark mode
      Then no photo is behind the window's title and the status below it
      And both have a contrast of at least 4.5 to 1

      Examples:
        | photos |
        | white  |
        | gray   |
        | black  |

    @ui
    Scenario Outline: The status stays readable when the toolbar comes back
      When I <change>
      Then the status below the title is as readable as before

      Examples:
        | change                          |
        | hide the toolbar and show it    |
        | enter full screen, and leave it |

    @ui
    Scenario: A long folder name
      Given the open folder's name or the status is longer than there is room for
      When I look at the window's toolbar
      Then it is shortened, and no button moves or goes away
      And its tooltip has the whole text

    @ui
    Scenario: The details say everything
      When I open the details with their button or in the Library menu
      Then I read first what is wrong with the library
      And then what chidori is doing, how much is indexed, what else I can do about it and when the catalog was last backed up
      And the paths, states and labels of the open folder and the selected photo

    @ui
    Scenario: The toolbar keeps still while something runs
      Given I started indexing, or a check for changes begins or ends
      When it moves on
      Then the symbol of the details shows it, and the subtitle too if it is indexing
      And no button of the toolbar moves

    @ui
    Scenario Outline: One symbol moves while something runs
      When chidori is <working>
      Then the symbol of the details in the toolbar moves, and nothing else that shows this work
      But if Reduce Motion is on in System Settings, or I turn it on, the symbol stays as it is without work
      And the toolbar stays as wide as it was

      Examples:
        | working                                    |
        | indexing                                   |
        | checking for changes                       |
        | reading photos after I chose Read Them Now |
        | backing up                                 |

    @ui
    Scenario: The symbol stays still while chidori reads photos by itself
      When chidori reads photos by itself
      Then the symbol of the details doesn't move
      And the details say that it reads photos

    @ui
    Scenario: The details open again
      Given I asked for the details while the toolbar was hidden, so they didn't open
      When I ask for them again with the toolbar in view
      Then they open

  Rule: The right panel has a button in the toolbar

    @ui
    Scenario: Showing and hiding the right panel with its button
      Given the photos or the folders have the keyboard
      When I click the button at the right end of the toolbar
      Then the right panel is there or gone at once
      And the photos are where F8 would have put them
      And the keyboard is where it was, or with the photos if the panel had it

    @ui
    Scenario: The button says what it does
      When I rest the pointer on the button or VoiceOver reads it
      Then I learn that it shows the right panel, or hides it while it is there
      And the tooltip names F8, and VoiceOver says whether the panel is shown

    @ui
    Scenario Outline: The button has one place
      Given the window is as small as it gets, with the widest sidebar
      And <something is so>
      When I show or hide the right panel
      Then neither this button nor any other in the toolbar moves or goes away
      And none stands across the edge of the panel

      Examples:
        | something is so                              |
        | nothing is going on                          |
        | indexing runs, or is paused                  |
        | the volume isn't mounted                     |
        | the details have a badge with many problems  |

  Rule: No toolbar hides a photo that I'm looking for

    @ui
    Scenario Outline: No photo is covered at rest
      Given a folder with more photos than fit
      When I scroll to its <end>
      Then I see the whole <photo> photo, with its name
      And photos go on under the toolbars above and below them only while I'm in between

      Examples:
        | end   | photo |
        | start | first |
        | end   | last  |

    @ui
    Scenario: Moving through the photos with the keyboard
      When I go from photo to photo with the arrow keys
      Then each selected photo is completely in view

    @ui
    Scenario: Selecting a photo in the filmstrip
      When I select a photo in the filmstrip that the grid doesn't show
      Then the grid shows the whole photo

    @ui
    Scenario: Returning to where I was
      Given I scrolled somewhere and quit chidori
      When I open it again, also while a message is shown
      Then I see the same photos in the same place

  Rule: Every control has one place

    @ui
    Scenario: One color label menu for the selected photo
      When I select a photo
      Then the toolbar below the photos shows its label
      And there is no second label menu in the window

    @ui
    Scenario: Labeling a folder
      When I choose a color label in a folder's context menu or in the Library menu
      Then the folder has the label
      And if I selected several folders, all of them have it

    @ui
    Scenario Outline: The name of a folder's label menu
      Given I selected <folders>
      Then its menu is called <in the context menu> in the context menu
      And <in the Library menu> in the Library menu, where it could also be about photos

      Examples:
        | folders       | in the context menu         | in the Library menu         |
        | one folder    | Color Label                 | Folder Color Label          |
        | three folders | Color Label for 3 Folders   | Color Label for 3 Folders   |

    @ui
    Scenario: Labeling several folders of which one is gone
      Given several selected folders, one of which is no longer in the catalog
      When I choose a color label
      Then the folders before that one show the label
      And the folders after it keep the label they had
      And I read that a folder is no longer in the catalog

    @ui
    Scenario: Everything works with the keyboard
      Given I don't use the mouse
      Then the menu bar has everything that the toolbars offer
      And each shortcut does only one thing
      And a tooltip names a shortcut only if it does the same as the button

    @ui
    Scenario: The View menu starts with what I use most
      When I open the View menu
      Then it starts with Grid and Loupe
      And after them come the items for going to another photo, those for which photos I see and how, those for the filter and those for the panels, with a line between these groups

    @ui
    Scenario: Reading a submenu that is off
      Given nothing is selected and no folder is open
      Then I can still open Color Label, Sort By, Filter by Color Label and Folder Color Label in the menu bar
      And everything in them is gray

    @ui
    Scenario: The Help menu
      When I open the Help menu
      Then I can search the menus there
      And no item offers a help that chidori doesn't have

    @ui
    Scenario: Larger and smaller thumbnails
      When I press Command and the key with the plus sign, without Shift
      Then the thumbnails get larger
      And Command and the minus key make them smaller

  Rule: Messages and the filter row don't move the photos

    Photos move only when I move them.

    @ui
    Scenario Outline: The photos stay where they are
      Given I look at the <place> of a folder, in a large window or in the smallest one
      When a message or the filter row appears, changes its height or goes away
      Then every photo stays in its place on the screen, also meanwhile
      And the message or the row covers what is below it

      Examples:
        | place  |
        | start  |
        | middle |
        | end    |

    @ui
    Scenario: A permanent scroll bar that appears with a message
      Given macOS always shows scroll bars, as it does with some mice
      And all photos of a folder fit into the window
      When a message covers a part of them, and a scroll bar appears for that
      Then every photo stays in its place on the screen

    @ui
    Scenario: Another width of the window below messages
      Given messages cover a part of the photos
      When I make the window wider, so that the messages have fewer lines, and then as wide as before
      Then every photo is in its place again, also with permanent scroll bars
      And also on a display with one pixel per point, after I made the thumbnails smaller meanwhile

    @ui
    Scenario: The sidebar below messages
      Given messages cover a part of the photos
      When I hide the sidebar, so that the messages have fewer lines, and show it again
      Then every photo is in its place again, also with permanent scroll bars

    @ui
    Scenario: A message at the top of a folder
      Given I see the first row of photos
      When a message appears
      Then it covers a part of that row
      When I scroll up
      Then I see the whole row below the message
      When the message goes away
      Then the row stays there until I scroll
      And if I pull it farther down on the trackpad, it goes back to that place

    @ui
    Scenario Outline: The photos stay after a message too
      Given a message has come or gone since I scrolled
      When <something else happens>
      Then the photos are where they were

      Examples:
        | something else happens                          |
        | a refresh finds nothing new                     |
        | I open Loupe view and go back                   |
        | I hide the sidebar and show it again            |
        | I make the thumbnails larger and smaller again  |

    @ui
    Scenario: A taller window after a message
      Given I scrolled to the end of a folder, and a message appeared
      When I make the window taller, little by little
      Then the last photos keep their distance from its lower edge

    @ui
    Scenario: Most photos are gone after a message
      Given I scrolled to the end of a folder, and a message appeared
      When a refresh finds only a few of the photos
      Then I see the last of them

    @ui
    Scenario: A folder that opens with a message
      When I open a folder that has something to tell me
      Then its first row is completely in view below the message

    @ui
    Scenario: Moving through the photos below messages
      Given messages and the filter row are shown
      When I go from photo to photo with the arrow keys, or select one in the filmstrip
      Then each selected photo is completely in view

    @ui
    Scenario: Clicking on a message
      When I click on a message or the filter row
      Then no photo behind it is selected
      But right beside it, I can click on the photos

    @ui
    Scenario: The place is remembered without the messages
      Given a message appeared after I scrolled
      When I quit chidori and open it again
      Then I see the photos as I had scrolled to them

    @ui
    Scenario: Messages in Loupe view
      Given Loupe view shows a photo
      When a message appears
      Then it stands above the photo and covers nothing of it
      When I go back to the grid
      Then the photos are where they were
      But if the message would cover the photo I looked at, that one is completely in view

    @ui
    Scenario: Messages without photos
      Given a folder without photos
      When a message appears
      Then I still read that the folder has none, below the message

    @ui
    Scenario: How they come and go
      When a message or the filter row appears
      Then it slides out from under the window's toolbar, and slides back faster
      And that is so too if another one comes at the moment when it goes
      But with Reduce Motion it fades

    @ui
    Scenario Outline: I can read a message over any photo
      When a message lies over <photos> photos in light or in dark mode
      Then its text has a contrast of at least 4.5 to 1

      Examples:
        | photos |
        | white  |
        | black  |

    @ui
    Scenario: A message with the keyboard goes away
      Given a button of a message has the keyboard
      When the message goes away
      Then the keys act on the photos

  Rule: Messages have one place

    @ui
    Scenario: Messages stand below the window's toolbar
      When something needs my attention
      Then I read it right below the window's toolbar
      And several messages stand below each other, each with its buttons
      And without any, they take no space

    @ui
    Scenario Outline: A message offers what I can do about it
      When I read that <problem>
      Then I can choose <action> beside it

      Examples:
        | problem                                                  | action             |
        | the volume isn't mounted                                 | Connect            |
        | a folder couldn't be loaded                              | Try Again, Dismiss |
        | a folder can't be the backup folder                      | Dismiss            |
        | the folder I chose is no longer there                    | Dismiss            |
        | a label couldn't be set                                  | Dismiss            |
        | the photos couldn't be sorted or shuffled                | Try Again, Dismiss |
        | a photo or folder couldn't be opened or shown in Finder  | Try Again, Dismiss |
        | the rules of a smart collection couldn't be read         | Try Again, Dismiss |
        | a smart collection couldn't be updated                   | Try Again, Dismiss |

    @ui
    Scenario: Try Again repeats what failed
      Given the photos couldn't be sorted or shuffled, or a photo couldn't be shown in Finder
      When I choose Try Again
      Then the same is tried, for the same folder or photo
      And if it fails again, I read that again

    @ui
    Scenario: Try Again is never about something that I left
      Given a photo couldn't be shown in Finder
      When I select another photo
      Then the message is still there, but without Try Again

    @ui
    Scenario: Escape in Loupe view goes back to the grid first
      Given Loupe view shows a photo and a message can be dismissed
      When I press Escape
      Then I see the grid and the message
      When I press Escape again
      Then the message is gone

    @ui
    Scenario: Opening a folder again that couldn't be loaded
      Given I chose another folder and it couldn't be loaded
      When I choose Try Again
      Then that folder opens, and not the one that is still shown
      And the message is gone

    @ui
    Scenario: No advice that can't be followed yet
      Given the volume isn't mounted
      When I open a folder that isn't completely indexed
      Then I still read that it isn't
      But nothing asks me to index it before the volume is back

    @ui
    Scenario: Many messages
      When there are more messages than fit into less than half of the height
      Then I scroll through them, and the photos keep the rest
      And I reach each of their buttons with the keyboard and with VoiceOver

    @ui
    Scenario: A message doesn't move the photos under my pointer
      Given a photo couldn't be opened
      When I select another photo
      Then the message stays and says which photo it is about
      And no photo moves
      When I press Escape
      Then the message is gone

  Rule: Problems of the library stand in the details

    @ui
    Scenario Outline: What is wrong with the library as a whole
      Given a folder without problems is open
      When <problem>
      Then no message is above the photos
      And the details button in the toolbar has a badge with the number of problems
      And its tooltip and VoiceOver say the problems in words, and VoiceOver says a new one once

      Examples:
        | problem                                    |
        | another folder can't be read               |
        | a name exists in two spellings             |
        | the catalog isn't backed up, or not lately |

    @ui
    Scenario: The number changes
      When the first problem comes, more follow and all are solved
      Then no button of the toolbar moves, and no photo

    @ui
    Scenario: Folders that couldn't be read in the details
      Given folders couldn't be read
      When I open the details
      Then each has its path, the reason, Show Folder and Try Again
      And one that can be read again is gone by itself
      But while indexing runs or is paused, one line says when I can try again

    @ui
    Scenario: Hundreds of folders couldn't be read
      Given 300 folders couldn't be read
      When I open the details
      Then I go through all of them with the arrow keys, and Return opens the chosen one
      And I can try all of them again at once
      And Escape closes the details, and no message goes away

    @ui
    Scenario: A backup that I asked for failed
      When I choose Back Up Now and that fails, for whatever reason
      Then the details open and say why
      And they still say so later, until the next backup or attempt in that folder

    @ui
    Scenario: The details close with the window
      Given I opened the details, also from the Library menu without the window
      When I close the window and open it again
      Then the details are closed

    @ui
    Scenario: The details without a toolbar
      Given I hid the window's toolbar
      When I choose Index Details in the Library menu
      Then the toolbar is back, and the details are open

  Rule: I can dismiss every message

    @ui
    Scenario Outline: A dismissed message about a folder stays away
      Given a message says that the open folder <state>
      When I dismiss it
      Then it is gone, also after I looked at other folders or opened chidori again
      But if <this happens>, I read it once more

      Examples:
        | state                                       | this happens                                      |
        | couldn't be read                            | indexing tries the folder again and can't read it |
        | is missing                                  | it comes back and goes missing again              |
        | isn't indexed yet or may have changed       | it is indexed and that is so again                |
        | is being indexed                            | it is indexed another time                        |

    @ui
    Scenario Outline: Escape isn't for a message about a folder
      Given a message about the open folder is shown
      And <something> uses Escape
      When I press Escape
      Then <it does what it does without a message>
      And the message stays

      Examples:
        | something                   | it does what it does without a message |
        | a selection of photos       | nothing is selected                    |
        | the field for keywords      | the photos have the keyboard           |
        | the field above the list    | its text is gone                       |
        | the filter bar's keywords   | their list is closed                   |
        | Loupe view                  | I see the grid                         |

    @ui
    Scenario: Dismissing a message about a folder without the mouse
      When I choose Dismiss Message about This Folder in the Library menu
      Then the message about the open folder is gone

    @ui
    Scenario Outline: Another catalog
      Given I dismissed messages about folders
      When I <do this> and open chidori
      Then I read the messages about its folders

      Examples:
        | do this                         |
        | start with an empty catalog     |
        | restore a backup of the catalog |

    @ui
    Scenario: A folder without photos never looks empty
      Given the open folder couldn't be read, and there are no photos of it
      When I dismiss the message
      Then I read the same in the place of the photos, with Try Again

    @ui
    Scenario: A filter that may lack photos
      Given a message says that the filter can't find everything yet
      When I dismiss it
      Then it stays away in this folder until I choose another filter

    @ui
    Scenario: Two messages stay as long as they are true
      Given the volume isn't mounted, or the catalog is damaged
      Then the message about it has no Dismiss

  Rule: Each message says what kind it is

    @ui
    Scenario Outline: The symbol of a message
      When a message is about <something>
      Then it has the symbol of <kind>, in the color of the text

      Examples:
        | something                                                     | kind             |
        | labels that could be lost, because the catalog is damaged     | danger           |
        | the volume that isn't mounted                                 | a volume away    |
        | something that didn't work                                    | a problem        |
        | files that were left out, by a change or by undoing one       | a problem        |
        | something that goes on by itself, such as indexing            | waiting          |
        | a change that changed nothing, or an undo that undid nothing  | a note           |
        | indexing that I asked for although it runs already            | a note           |
        | something I asked for that is finished                        | done             |

    @ui
    Scenario: The most important message comes first
      Given messages of several kinds
      Then danger comes first, and then a volume that is away, problems, what I wait for, notes and what is done
      And messages of the same kind keep their order

    @ui
    Scenario: A danger arrives below many messages
      Given I scrolled down in the messages, and a button there has the keyboard
      When a message about a danger arrives
      Then I see it at once, above all others
      And the button still has the keyboard
      And no photo moves

    @ui
    Scenario: VoiceOver tells the kinds apart
      When VoiceOver reads a message about a danger
      Then it says first that it is urgent
      And before a problem or a note it always says once that it is one, whatever names are in the text
