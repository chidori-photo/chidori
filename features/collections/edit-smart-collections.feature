Feature: Editing smart collections
  I build the rules of a smart collection in a sheet, and change them later. Nothing changes
  before I save.

  Rule: I open the editor where the smart collections are

    @ui
    Scenario: A new smart collection
      When I choose New Smart Collection… in the Library menu, press ⌘N or press + beside the heading
      Then a sheet asks for a name and has one rule to begin with
      And after saving, the smart collection is highlighted in the sidebar, and the photos stay

    @ui
    Scenario: No smart collections yet
      Given I have none
      Then the sidebar says so below the heading Collections, with a button for a new one

    @ui
    Scenario: Editing one
      When I choose Edit Rules… in its context menu or in the Library menu
      Then the sheet has its name and all its rules, as they are inside each other
      And a double-click on it does the same, and so does Return if it is open

    @ui
    Scenario: The one that is open
      Given a smart collection is open
      When I save other rules or another name for it
      Then its photos are those that the new rules find, and the title is the new name
      And those that stay are in their place, with my selection

    @ui
    Scenario: New rules during an update
      Given the photos of the open smart collection are being updated
      When I save other rules for it
      Then its photos are those that the new rules find once the update is over

    @ui
    Scenario Outline: One at a time
      Given <this> is open
      Then I can neither make nor edit a smart collection, nor save a filter or delete one

      Examples:
        | this                                                      |
        | the editor                                                |
        | the sheet that asks for the name of a filter              |
        | the question whether a smart collection can be deleted    |
        | the question whether rules can be replaced                |

  Rule: Rules and groups

    @domain @ui
    Scenario: What I see is what is saved
      Given a smart collection with rules of every kind, and groups inside each other
      When I open it in the editor and save it with another name
      Then it finds the same photos as before
      And rules that the editor can't change yet are shown in words and stay as they are

    @domain @ui
    Scenario: A filter by rating as rules
      Given I saved a filter by rating as a smart collection
      When I open it in the editor
      Then the rating is one rule, in the words of the filter, also "No rating"

    @ui
    Scenario Outline: The kinds of rules
      When I choose <kind> for a rule
      Then I can choose <relations>
      And its value is <value>

      Examples:
        | kind     | relations                                               | value                                    |
        | Label    | is, is not                                              | one of the five labels, or no label      |
        | Rating   | is, is not                                              | one to five stars or more, no rating or rejected, in the order of the filter |
        | Keyword  | has, doesn't have                                       | a keyword that I find by typing, nested ones included or not |
        | Keywords | has none, has any                                       | none                                     |
        | Date     | is between, is from, is before, and "is not" for each   | one day or two                           |
        | Kind     | is, is not                                              | photo, video or other file               |
        | Path     | contains, doesn't contain                               | a text                                   |

    @ui
    Scenario: Whole days
      When I choose photos from one day to another
      Then the last day counts in full, whatever time zone my Mac is in
      And with "is not", I read that photos without a date are found too

    @ui
    Scenario: Not so many stars
      When I choose photos whose rating is not 3 stars or more
      Then I read that rejected photos and those without a rating are found too

    @domain @ui
    Scenario: Not whole days
      Given a rule for photos from one time of a day to another
      Then I read both times, and the rule stays as it is

    @ui
    Scenario: Many levels
      Given groups inside each other, as deep as they can be
      Then all controls of each rule are in the sheet

    @ui
    Scenario: Groups
      Then a group says whether all, any, none or not all of its rules have to fit
      And I can add rules and groups to it, and close it

    @ui
    Scenario: Removing the last rule of a group
      When I remove the last rule of a group
      Then the group is gone too
      And the last rule of all can't be removed

    @ui
    Scenario: Too many rules
      Given a smart collection with as many rules or levels of groups as there can be
      Then I can't add another one, and read why

  Rule: I can only save what is complete

    @ui
    Scenario: A value is missing
      Given a rule for a keyword that I haven't chosen, or a path without a text
      Then Save is off, and I read what is missing

    @ui
    Scenario: A name that is taken
      When I type the name of another smart collection
      Then I read that below the name, and can't save

    @ui
    Scenario: A keyword was deleted
      Given a smart collection whose keyword was deleted
      When I open it in the editor
      Then that rule has a triangle, and I have to choose another keyword or remove it

    @services @ui
    Scenario: Saving fails
      When the catalog refuses the rules, or the name is taken by the time I save
      Then neither the name nor the rules have changed
      And the sheet stays with everything in it, and says why

    @ui
    Scenario: Canceling
      When I cancel or press Escape
      Then nothing is saved
      And I am asked first if I changed something

    @ui
    Scenario: Canceling while saving waits
      Given earlier changes are still being saved
      When I save, and then cancel or press Escape
      Then nothing is saved, and I am asked whether my changes can go
      And if I go on editing, I can save again
      But rules that are just being written can't be canceled

    @ui
    Scenario: Quitting while the sheet is open
      Given I changed something in the sheet
      When I quit chidori or shut down the Mac
      Then the sheet stays, and I am asked whether my changes can go
      And if they can, chidori quits
      And if I go on editing, chidori stays open, and asks again the next time
      But without changes, it quits at once

    @ui
    Scenario: The window goes away while saving waits
      Given earlier changes are still being saved, and I chose Save
      When the window closes, or chidori quits
      Then the sheet stays until the rules are saved, and only then I read that they are

    @ui
    Scenario: Rules that this version can't read
      Given a smart collection with a rule of a newer version
      When I edit it
      Then I am asked whether to replace its rules with new ones
      And its rules stay unless I save new ones

  Rule: The keyboard is enough

    @ui
    Scenario: Going through the rules
      Given the list of rules has the keyboard
      Then the up and down arrows go from rule to rule
      And the left arrow closes a group or goes to the one around it, and the right one opens it
      And VoiceOver reads each rule, and where it stands in its group
      And Delete removes the rule, and the next one is chosen

    @ui
    Scenario: Changing a rule
      When I press Return on a rule
      Then its first menu has the keyboard, and Tab goes to the next one
      And Space opens a menu or presses a button, whatever Keyboard Navigation is set to
      And Escape goes back to the rule

    @ui
    Scenario: Saving
      Then ⌘Return saves, wherever the keyboard is in the sheet
