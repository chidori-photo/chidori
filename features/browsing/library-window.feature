Feature: The library window
  The window is laid out like Lightroom Classic's Library: folders on the left,
  photos in the middle with their toolbar below, and a filmstrip. The photos keep
  most of it. Toolbars float above them and never hide one that I'm looking for.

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

  Rule: The toolbar says where I am

    @ui
    Scenario: The open folder is the window's title
      When I open a folder
      Then the window's title is the folder's name
      And below it I read how much of the folder is indexed
      But while something goes on in the library, I read that instead

    @ui
    Scenario: The details say everything
      When I open the details with their button or in the Library menu
      Then I read the whole index status and the folder counts
      And the paths, states and labels of the open folder and the selected photo
      And which folders couldn't be read and which names exist twice

    @ui
    Scenario: The toolbar keeps still while indexing runs
      Given indexing runs
      When it moves on
      Then the subtitle and a moving symbol show it
      And no button of the toolbar moves

  Rule: Photos scroll under the toolbars

    @ui
    Scenario Outline: No photo is covered at rest
      Given a folder with more photos than fit
      When I scroll to its <end>
      Then I see the whole <photo> photo, with its name
      And there are photos under the toolbars only while I'm in between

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
    Scenario: Everything works with the keyboard
      Given I don't use the mouse
      Then the menu bar has everything that the toolbars offer

  Rule: Messages have one place

    @ui
    Scenario: Messages stand above the photos
      When something needs my attention
      Then I read it between the window's toolbar and the photos
      And several messages stand below each other, each with its buttons
      And without any, they take no space

    @ui
    Scenario: A message doesn't move the photos under my pointer
      Given a photo couldn't be opened
      When I select another photo
      Then the message stays and says which photo it is about
      And no photo moves
      When I press Escape
      Then the message is gone
