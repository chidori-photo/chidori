Feature: Smart collections in the sidebar
  I turn a filter that I need again into a smart collection. All of them are in the
  sidebar, below the folder tree. How the two share its height is in
  browsing/shared-sidebar.feature.

  Rule: A filter can become a smart collection

    @services
    Scenario: The smart collection has what the filter shows
      Given a folder, shown with or without the photos in its subfolders
      And a filter with keywords, color labels, a rating or several of these
      When I save the filter as a smart collection
      Then it has exactly the photos and videos that the filter shows, also missing ones

    @domain
    Scenario: A filter with more keywords than a smart collection can have rules
      When I make rules of it
      Then it is refused

    @ui
    Scenario: Saving the filter
      Given a filter hides some photos of the open folder
      When I choose Save Filter as Smart Collection… and type a name
      Then I read which folder and which filter the smart collection is made of
      And after saving, I see it in the sidebar, and VoiceOver says that it is saved and where
      And the filter, the photos and my selection stay as they were

    @ui
    Scenario: Nothing to save
      Given no filter is chosen
      Then Save Filter as Smart Collection… is gray

    @ui
    Scenario: A name that can't be used
      Given a smart collection "Italy" at the top level
      When I type "ITALY", or nothing, as the name of another one
      Then I read why that can't be its name, and can't save it

    @ui
    Scenario: The keyword is gone
      Given I am typing the name for a filter by the keyword Rome
      When Rome is deleted before I save it
      Then a message says that the smart collection wasn't saved, and why
      And there is none in the sidebar

    @ui
    Scenario: Quitting right after saving
      When I save a smart collection and quit at once
      Then chidori quits once it is saved

  Rule: The sidebar has my smart collections

    @ui
    Scenario: Below the folder tree
      Given smart collections, also in collection folders
      When I open chidori
      Then the sidebar has them below the folder tree, as they are inside each other
      And collection folders come first, and both are in the order of their names
      And one whose name can't be read is there too, and says so

    @ui
    Scenario: No smart collections yet
      Given I never saved one
      Then below the folder tree, the sidebar says that there are none yet

    @ui
    Scenario: Hiding the list
      When I click the heading Collections
      Then only the heading is left, also after I open chidori again
      And saving another smart collection shows the list again

    @ui
    Scenario Outline: What is in the hidden list
      Given <state>
      When I hide the list with its heading
      Then the heading says <text>, and VoiceOver reads that with it

      Examples:
        | state                                                | text                           |
        | the smart collection "Italy" is open                 | "Collections · Italy"          |
        | "Italy" is open and I rename it to "Rome"            | "Collections · Rome"           |
        | a folder is open and I have 95 smart collections     | "Collections · 95"             |
        | a folder is open and they can't be read              | "Collections" and nothing else |

    @ui
    Scenario: A long name in the heading of the hidden list
      Given a smart collection whose name is longer than the sidebar is wide is open
      When I hide the list with its heading
      Then the name is cut off at its end, and the tooltip has all of it

    @ui
    Scenario: Highlighting a smart collection
      When I go to a smart collection with the mouse or the arrow keys
      Then only that one is highlighted
      And the open folder and its photos stay
      And VoiceOver reads its name and that it is a smart collection

    @ui
    Scenario: The smart collections can't be read
      When I open chidori, and the catalog can't be read
      Then the sidebar says so in the place of the list, and I can try again

  Rule: I can delete a smart collection

    @ui
    Scenario: Deleting one
      When I choose Delete… in its context menu, or the same in the Library menu for the highlighted one
      Then I am asked first, and read that no photo is deleted
      And only once I agree, it is gone, and VoiceOver says so

    @ui
    Scenario: Another one uses it
      Given "Italy" leaves out what is in "Already printed"
      When I delete "Already printed"
      Then it stays, and a message says that "Italy" uses it
