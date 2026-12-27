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
        | Number of Keywords | is, is not, is less than, is at most, is at least, is more than, is between | a whole number, or two |
        | Date     | is between, is from, is before, and "is not" for each   | one day or two                           |
        | Kind     | is, is not                                              | photo, video or other file               |
        | Folder   | is in, is not in                                        | a folder from the folder tree, its subfolders included or not |
        | Path     | contains, doesn't contain                               | a text                                   |
        | Collection | is in, is not in                                      | another smart collection, which I find in its collection folder |

    @ui
    Scenario: Choosing a folder
      When I press the button for a folder in a rule, or Space while it has the keyboard
      Then I see the folder tree, go through it with the arrow keys and take one with Return or a click
      And Escape takes none

    @ui
    Scenario: Choosing a folder without the NAS
      Given the NAS isn't there, and chidori hasn't looked into every folder yet
      Then the folders that chidori knows are there at once, and expanding one never asks the NAS
      And I read where to find the others

    @ui
    Scenario: Folders and smart collections with the same name
      Given two folders named "Winter", and a smart collection "Italy" in "Trips" and one in "Family"
      When a rule names one of them
      Then I see and hear in which folder or collection folder it is, as in "Trips/Italy"

    @services @ui
    Scenario: No smart collection uses itself
      Given "Winter" uses "Italy", and "Europe" uses "Winter"
      When I choose a smart collection for a rule of "Italy"
      Then "Italy", "Winter" and "Europe" aren't offered, but all others are

    @ui
    Scenario: Whole days
      When I choose photos from one day to another
      Then the last day counts in full, whatever time zone my Mac is in
      And with "is not", I read that photos without a date are found too

    @ui
    Scenario: Not so many stars
      When I choose photos whose rating is not 3 stars or more
      Then I read that rejected photos and those without a rating are found too

    @ui
    Scenario: What counts as a keyword
      When I choose Number of Keywords for a rule
      Then I read that a keyword counts as one with all those that it is in, such as "Places > Rome"
      And VoiceOver reads the rule as a sentence, such as "Number of Keywords is between 2 and 5"

    @domain @ui
    Scenario: Not whole days
      Given a rule for photos from one time of a day to another
      Then I read both times, and the rule stays as it is

    @ui
    Scenario: Many levels
      Given groups inside each other, as deep as they can be
      Then all controls of each rule are in the sheet
      And also if macOS always shows scroll bars, as it does with some mice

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
    Scenario Outline: A number that can't be used
      Given a rule for the number of keywords
      When I type "<typed>"
      Then Save is off, and I read which numbers I can enter

      Examples:
        | typed |
        |       |
        | -1    |
        | 2.5   |
        | many  |
        | 10000 |
        | 2,5   |

    Scenario: A large number as chidori writes it
      Given a rule for the number of keywords
      When I type "9,999"
      Then I can save

    Scenario: From one number to two
      Given a rule for photos with exactly 5 keywords
      When I choose "is between"
      Then it says between 5 and 5

    @ui
    Scenario: A name that is taken
      When I type the name of another smart collection
      Then I read that below the name, and can't save

    @ui
    Scenario: A keyword or folder is gone
      Given a smart collection with a rule for a keyword or folder that is no longer in the catalog
      When I open it in the editor
      Then that rule has a triangle, and I have to choose something else or remove it

    @ui
    Scenario: A folder is missing
      Given a smart collection with a rule for a folder that got another name on the NAS
      When I open it in the editor
      Then that rule has a triangle and its old name, and I read that the folder is missing
      And I can save it as it is, or choose the folder with its new name

    @ui
    Scenario: Something changes while the sheet is open
      Given a rule names a folder, a keyword and another smart collection
      When the folder goes missing, the keyword gets another name, or the other smart collection is
        renamed or deleted
      Then the rule stays in its place and says so without my doing anything
      And if the folder comes back, its triangle goes
      And what a refused save has marked stays marked

    @services @ui
    Scenario: A loop that nobody saw coming
      Given I chose "Winter" for a rule of "Italy", and since then "Winter" uses "Italy"
      When I save
      Then nothing has changed, and I read "“Italy” would use itself: it uses “Winter”, which uses “Italy”."
      And that rule has a triangle, and I have to choose another one or remove it

    @services @ui
    Scenario: Nobody knows which smart collections use which others
      Given chidori can't read that
      Then I can make a smart collection and edit the rules of any other
      And rules that would make a loop are still refused when I save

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
    Scenario: The rules can't be changed while saving waits
      Given earlier changes are still being saved
      When I save
      Then I can't change the rules until that is done or I cancel it
      And if I go on editing, the buttons are on and off as before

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
