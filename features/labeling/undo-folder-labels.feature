Feature: Undoing the color labels of folders
  ⌘Z takes back what I did last, also if that was the color label of a folder or of
  several, until I quit chidori. Undo never changes a folder whose label is another one
  by now.

  Background:
    Given the folders Trip and Other without a label

  Rule: There is one history for everything

    @services @ui
    Scenario: Folders and photos in the order in which I labeled them
      Given I gave a photo a red label
      When I make Trip green, and then Trip and Other blue
      Then the Edit menu has Undo Set Blue Label on 2 Folders
      When I press ⌘Z
      Then Trip is green again, Other has no label, and the photo is still red
      And the Edit menu has Undo Set Green Label on Folder
      When I press ⌘Z twice
      Then no folder and no photo has a label
      When I press ⇧⌘Z three times
      Then all of them have the labels that I gave them last

    @services
    Scenario: Changes of all kinds in any order
      Given many changes to photos, folders, keywords and smart collections, one after the other
      When I undo and redo some of them, again and again
      Then each time everything is exactly as it was at that point

    @ui
    Scenario: Undo while the folder still waits for its label
      Given I gave a folder a label, and an earlier change is still running
      When I press ⌘Z
      Then the folder gets its label after that change, and loses it again
      And nothing else is undone

    @ui
    Scenario: A folder that can't get its label
      Given I gave a photo a red label
      When I label a folder that is no longer in the catalog, and press ⌘Z at once
      Then nothing is undone, and a message says so

    @services @ui
    Scenario: Labeling several folders of which one is gone
      Given several selected folders, one of which is no longer in the catalog
      When I label them, so that only those before it have the label
      Then ⌘Z takes it away from those

    @services @ui
    Scenario: A folder that has the label already
      Given Other has a red label
      When I give it a red label
      Then a message says that nothing changed and why
      And ⌘Z is about the change before

  Rule: Undo changes only folders that still have the label that I gave them

    @ui
    Scenario: A folder that has its earlier label back already
      Given I gave a folder a green label
      And it has its earlier label again by now
      When I undo
      Then a message says that nothing was undone, and why

    @domain @services @ui
    Scenario Outline: A folder that is left out
      Given I gave Trip and Other a green label
      When Other <since>
      And I press ⌘Z
      Then Trip has no label, and Other stays as it is
      And a message says that one folder was left out, and why
      When I press ⇧⌘Z
      Then only Trip is green again

      Examples:
        | since                                  |
        | got another label without this history |
        | is gone from the catalog               |

    @services
    Scenario: A missing folder
      Given I gave a folder a green label, and it is missing since then
      When I press ⌘Z
      Then it has the label from before, as it would if it were there
      And it has that too when it is found again

    @services
    Scenario: A folder with another name
      Given I gave a folder a green label, and it has another name since then
      When I press ⌘Z
      Then the folder with the new name has the label from before

    @services
    Scenario: The catalog can't be written
      Given I gave two folders a green label
      When undoing it fails at the second one
      Then both are still green, and I can undo it once more

  Rule: I can see what was undone

    @ui
    Scenario: The folder tree and a message
      When I undo the label of a folder
      Then the folder tree and the details show the label from before at once
      And what I had selected stays selected
      And a message says what was undone, with the name of the folder

    @services @ui
    Scenario: The event log
      When I give the folder Harbor a red label and undo that
      Then the log says that Harbor got a red label
      And that I undid Set Red Label on Folder, for Harbor
