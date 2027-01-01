Feature: Undoing changes to smart collections and their folders
  ⌘Z takes back what I did last, whether that was to photos, keywords, smart collections
  or their folders, until I quit chidori.

  Background:
    Given the collection folder Trips with the smart collection Italy
    And Trips also has the collection folder Europe with the smart collection Alps
    And Alps uses the smart collection Printed

  Rule: There is one history for everything

    @services @ui
    Scenario Outline: Each change can be undone and redone
      Given I gave a photo a red label
      When I <change>
      Then the Edit menu has Undo <name>
      When I press ⌘Z
      Then everything in the list is as before, and the photo keeps its label
      And the Edit menu has Undo Set Red Label and Redo <name>
      When I press ⇧⌘Z
      Then my change is there again, with the same rules and the same place

      Examples:
        | change                                   | name                      |
        | save a filter as a smart collection      | New Smart Collection      |
        | duplicate Italy                          | Duplicate Smart Collection |
        | rename Italy                             | Rename Smart Collection   |
        | move Italy to the top level              | Move Smart Collection     |
        | edit the rules and the name of Italy     | Edit Smart Collection     |
        | delete Italy                             | Delete Smart Collection   |
        | make the collection folder Asia          | New Collection Folder     |
        | rename Trips                             | Rename Collection Folder  |
        | move Europe to the top level             | Move Collection Folder    |
        | delete Trips with everything in it       | Delete Collection Folder  |

    @services
    Scenario: Changes of all kinds in any order
      Given many changes to photos, keywords, labels of folders, smart collections and their folders, one after the other
      When I undo and redo some of them, again and again
      Then each time everything is exactly as it was at that point

    @services
    Scenario: A deleted smart collection that names a deleted keyword
      Given I deleted the keyword Rome, and then the smart collection that names it
      When I undo the second change
      Then the smart collection is back with the rule for Rome, although Rome is still gone
      When I undo the first change too
      Then it finds the photos with Rome again

    @services
    Scenario: A smart collection that this version of chidori can't read
      Given the rules or the name of a smart collection are from a newer version
      When I delete it, or replace its rules, and undo that
      Then it is exactly as before

  Rule: Undo changes only what is still as my change left it

    @services @ui
    Scenario Outline: Undo that no longer fits
      Given I <change>
      When <since> without this history
      And I press ⌘Z
      Then nothing changes, and a message says why
      And ⌘Z goes on with the change before

      Examples:
        | change                       | since                                            |
        | made a smart collection      | another one uses it                              |
        | made a smart collection      | it got other rules                               |
        | made a collection folder     | something was put into it                        |
        | renamed Italy to Rome        | it got other rules                               |
        | renamed Italy to Rome        | another one got the name Italy                   |
        | moved Italy out of Trips     | Trips was deleted                                |
        | changed the rules of Italy   | the smart collection that they named was deleted |
        | changed the rules of Printed | its rules from before would make it use itself   |
        | deleted Italy                | another one got the name Italy                   |
        | moved Europe out of Trips    | Trips was moved into Europe                      |

    @services
    Scenario: The catalog can't be written
      Given I deleted Italy
      When undoing it fails
      Then nothing has changed, and I can still undo it

    @ui
    Scenario: A change that is refused
      Given I gave a photo a red label
      When I move Italy to where its name is taken, and press ⌘Z at once
      Then nothing is undone, and a message says so

  Rule: The window shows it at once

    @ui
    Scenario: The list after an undo
      Given the list of collections is hidden
      When I undo deleting Italy
      Then the list opens and scrolls to Italy
      But what I had highlighted stays highlighted
      And a message says what was undone, with its name

    @ui
    Scenario: The open smart collection gets its old rules back
      Given Italy is open, and I saved other rules for it
      When I undo that
      Then it shows the photos that fit the old rules
      And its number in the list is counted again

    @ui
    Scenario: Undo takes the open smart collection away
      Given I made a smart collection and opened it
      When I undo making it
      Then the folder from before opens

    @ui
    Scenario: Deleting says that it can be undone
      When I am asked before a smart collection or a collection folder is deleted
      Then the question says that I can undo it until I quit chidori

    @services @ui
    Scenario: The event log
      When I delete Italy and undo that
      Then the log says that I deleted the smart collection Italy
      And that I undid Delete Smart Collection for Italy
