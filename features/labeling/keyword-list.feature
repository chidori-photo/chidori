Feature: The Keyword List
  Below Keywording, the right panel has all keywords as a tree, as in Lightroom Classic.
  There I see which of them my photos have, add and remove them, and filter by one.

  Rule: The list shows all keywords

    @ui
    Scenario: All keywords as a tree
      Given the keywords Family, and Rome in Italy
      When I show the right panel
      Then the Keyword List has Family and Italy, sorted as in Finder
      When I open Italy
      Then I see Rome below it, further to the right
      And closing Italy hides it again

    @ui
    Scenario: The section can be closed
      When I close the Keyword List
      Then it is still closed when I open chidori again, and Keywording isn't

    @ui
    Scenario: Finding a keyword by typing
      Given Italy is closed, and has Rome inside it
      When I type "ROM" in the field above the list
      Then I see only Italy with Rome inside it, without opening Italy
      When I empty the field
      Then I see all keywords again, and Italy is closed as before
      But if no keyword has the whole text in its name, I read that
      And this field has a magnifying glass, and the one for adding keywords has none

    @ui
    Scenario: Keywords that were added or are gone
      When I add a new keyword to a photo
      Then the list has it
      When I undo that
      Then the list doesn't have it anymore

    @ui
    Scenario: No keywords to show
      Then I read that there are none yet
      But if the catalog couldn't be read, I read that instead, and can try again

  Rule: A mark says which of my photos have a keyword

    @ui
    Scenario: The marks of several photos
      Given three selected photos, all with Family and one with Rome
      Then Family has a check mark and Rome a dash
      And a keyword that none of them has is an empty box
      And VoiceOver reads on how many of the three each of them is

    @ui
    Scenario: Only a keyword inside another one is on my photos
      Given my photos have Alfama, which is in Lisbon, Portugal and Places
      Then Lisbon, Portugal and Places have a mark that is no check, dash or empty box
      And it is the same whether they are open or closed, and while I narrow the list
      And its tooltip and VoiceOver say that a keyword inside it is on my photos
      And they say on how many, if that is certain
      When I click the mark of Portugal
      Then all of my photos have Portugal, which has a check mark
      And Places and Lisbon keep their mark

    @ui
    Scenario: The mark for what is inside follows my changes
      When I add a keyword inside Italy, remove it, undo that or select another photo
      Then Italy has the mark only while a keyword inside it is on my photos

    @ui
    Scenario: Loupe view is about one photo
      Given several selected photos
      When I open Loupe view
      Then the marks are about the photo I see

    @ui
    Scenario: No mark is about other photos
      When I select another photo
      Then there are no marks until its keywords are read
      And without a selection there are none either

  Rule: A click on the mark adds or removes the keyword

    @ui
    Scenario: Adding and removing with the mark
      Given three selected photos, one of them with Rome
      When I click on the mark of Rome
      Then all three have Rome
      When I click on it again
      Then none of them has it

    @ui
    Scenario: A mark that is out of date
      Given some of my photos have Rome
      When I click on its mark twice, before the list shows what the first click did
      Then all of them have Rome
      And a click right after undo doesn't take away what the undo gave back
      And while there are no marks, neither a click nor Return changes anything

    @ui
    Scenario: In Loupe view only the photo I see changes
      Given several selected photos
      When I click on a mark in Loupe view
      Then only the photo that I see changes

    @ui
    Scenario: The same rules as for the field
      Then I am asked before a change to many photos
      And if one of the photos isn't the one I selected, nothing changes, and I read why
      And I can undo each change
      And while I filter by the keyword, a photo that loses it makes room for the next one

    @ui
    Scenario: Nothing is selected
      When I press Return on a keyword
      Then I read that I have to select a photo first

    @ui
    Scenario: Photos and files that can't get keywords
      Given I selected two photos and an unsupported file
      When I click on the mark of a keyword
      Then both photos have it, and it has a check mark, because the other file doesn't count
      When I click on it again
      Then none of the three has it

    @ui
    Scenario: Only files that can't get keywords
      Given I selected only an unsupported file, which still has Rome
      Then Rome has a check mark, and a click takes it away
      But every other box is off, also in the context menu, and says why

  Rule: An arrow behind a keyword filters by it

    @ui
    Scenario: Filtering the open folder
      When I click on the arrow behind Italy
      Then I see only the photos with Italy or a keyword inside it
      And it takes the place of the keywords that I filtered by before, but not of the labels
      When I click on it again
      Then I see all photos

  Rule: A click on a name highlights the keyword

    @ui
    Scenario: Clicking on a name
      Given a selected photo, and the keyboard is with the photos
      When I click on the name of Rome, or on the empty space of its row
      Then Rome is highlighted, and VoiceOver reads it with its mark
      And the field above the list has the keyboard
      And no photo has changed, and the same photos are selected
      And Return, renaming, deleting and the arrow keys are about Rome
      When I press Escape
      Then the keyboard is back with the photos

    @ui
    Scenario: Clicking on a name while the list is narrowed
      Given I typed "rom" in the field above the list
      When I click on the name of Rome
      Then the text stays, and Return is about Rome
      And Escape empties the field first

    @ui
    Scenario: Clicking twice
      When I double-click on a name
      Then the keyword is highlighted, and no photo changes
      And the list doesn't scroll, also far down in it
      And the box, the triangle and the arrow do what they did before, and highlight nothing
      And a click on a box that is off does nothing

    @ui
    Scenario: Clicking beside the name that I am changing
      Given I am typing another name for Rome in its row
      When I click beside the field, or on what is wrong with the name
      Then the keyboard stays in the field with the name
      But a click on another name highlights that keyword

  Rule: The context menu has everything that a row can do

    @ui
    Scenario: The context menu of a keyword
      When I right-click on Rome
      Then I can show only photos with "Rome", add it to my photos, rename it and delete it
      And each does what the arrow, the box or the key does
      And it is about Rome, also while another keyword is highlighted
      But if all of my photos have Rome, I can remove it instead
      And if I filter by Rome alone, I can remove it from the filter instead

    @ui
    Scenario: What the context menu can't do now
      Given a click on the box of Rome does nothing now, such as without a selected photo
      Then adding and removing it is off in the context menu too
      And everything else in it still works

  Rule: Everything works without the mouse

    @ui
    Scenario: Going through the list
      When I choose Go to Keyword List in the Keywords menu
      Then the panel and the section are there, and I can type in the field above the list
      When I press the down arrow
      Then the first keyword is highlighted, and VoiceOver reads it with its mark
      And the right arrow opens a keyword, and the left one closes it or goes to the one it is in
      And Return does what a click on the mark does, and Option-Return what a click on the arrow does
      And holding one of them down does it only once
      And what is highlighted is always in view

    @ui
    Scenario: Going to the list again
      Given I typed "rom" in the field above the list, and went to Rome with the arrow keys
      When I press Shift-Command-K again
      Then I can still type in that field, and "rom" is still there
      And Rome is still highlighted and in view, and its name isn't being edited

    @ui
    Scenario: Leaving the list
      Given I typed something in the field above the list
      When I press Escape
      Then the field is empty, and I see all keywords
      When I press Escape again
      Then the keyboard is back with the photos

  Rule: It stays fast

    @ui
    Scenario: Thousands of keywords
      Given 2,000 keywords, all of them open
      Then only those in view are drawn
      And neither typing nor going to another photo reads all keywords from the catalog

    @ui
    Scenario: The smallest window
      Given the window is as small as it can get with the panel
      When the Keyword List is open
      Then I still see two columns of photos and a full row
