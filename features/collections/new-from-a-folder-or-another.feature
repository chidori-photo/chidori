Feature: A smart collection for a folder, or one like another
  Most of my smart collections look alike: a folder's name in the path, and another collection.
  So a new one begins with the rules that I would otherwise put together again. The editor opens
  with them, and nothing is saved before I choose Save.

  Rule: I can make one for a folder

    @ui
    Scenario Outline: A smart collection for a folder
      Given a collection folder "Trips" is highlighted, and a folder "Winter" <is there>
      When I choose New Smart Collection for This Folder… <in a menu>
      Then the editor opens with the name "Winter" and the rule "Path contains /Winter/"
      And it will be in "Trips", as everything new
      And after saving, it has the photos of every folder called Winter, those in subfolders included

      Examples:
        | is there                    | in a menu                       |
        | in the folder tree          | that a right-click on it opens  |
        | selected in the folder tree | in the Library menu             |
        | but is missing on the NAS   | that a right-click on it opens  |

    @ui
    Scenario: Not for several folders
      Given I selected two folders
      Then the item is gray in both menus, and its tooltip says that it is for one folder
      And without a selected folder, it is gray in the Library menu

    @ui
    Scenario: The name is taken
      Given a smart collection "winter" is where the new one would go
      When I make one for the folder "Winter"
      Then I read that below the name, and can't save before I change the name or the place

    @ui
    Scenario Outline: A folder name that a rule can't have
      Given a folder whose name <is like this>
      When I make a smart collection for it
      Then the editor opens with it, and Save is off with the same reason as if I had typed it

      Examples:
        | is like this               |
        | has an invisible character |
        | is too long                |

  Rule: I can make one like another

    @ui
    Scenario Outline: One like another
      Given "Italy" in "Trips" has photos whose path contains "/Italy/" and that are in "Best"
      When I choose New One Like This… <in a menu>
      Then the editor opens with the same rules, in "Trips", without a name
      And after saving, "Italy" is as it was

      Examples:
        | in a menu                                           |
        | that a right-click on "Italy" opens                 |
        | in the Library menu, while "Italy" is highlighted   |

    @ui
    Scenario: The other one was moved
      Given I opened the context menu of "Italy", and an earlier change then moves "Italy" to "Work"
      When I choose New One Like This…
      Then the new one will be in "Work"

    @ui
    Scenario: A rule that names something deleted
      Given the rules of "Italy" name a deleted keyword
      When I make one like it
      Then the editor opens, and I have to choose another keyword or remove the rule

    @ui
    Scenario Outline: One whose rules can't be read
      Given "Italy" <is like this>
      When I make one like it
      Then no editor opens, and a message says why
      And I am never asked whether to replace the rules of "Italy"

      Examples:
        | is like this                           |
        | has rules that this version can't read |
        | is gone by then                        |

    @ui
    Scenario: Not for a collection folder
      Then the context menu of a collection folder doesn't have it, and in the Library menu it is gray

  Rule: Only the name and the text are left to type

    @ui
    Scenario: From the name to the path
      Given I make one for a folder, or like another one with rules for the path
      Then the name has the keyboard
      And Tab goes to the text of the first rule for a path, and typing replaces that text
      And if there is no such rule, or I edit an old smart collection, Tab goes on as before

    @ui
    Scenario: Canceling
      Given I make one for a folder or like another one
      When I cancel
      Then nothing is saved, and I am only asked first if I changed something
