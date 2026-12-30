Feature: The context menu of a keyword
  Wherever I see one of my keywords, a right-click on it opens the same menu, and says how
  many photos it is about.

  Rule: The menu is the same in all places

    @ui
    Scenario Outline: A right-click on a keyword
      Given 2 selected photos that both have Rome, and I filter by Rome and Family
      When I right-click on Rome <place>
      Then the menu has these items, in three groups:
        | Show Only Photos with “Rome” |
        | Remove “Rome” from 2 Photos  |
        | Rename “Rome”…               |
        | Move “Rome”…                 |
        | Delete “Rome”…               |
      And neither the highlighted keyword nor a photo has changed, and the same photos are selected

      Examples:
        | place                           |
        | in the Keyword List             |
        | among the keywords of my photos |
        | in Recent Keywords              |
        | in the filter bar               |

    @ui
    Scenario: The items do what the box and the keys do
      When I open the context menu of Rome
      Then I can show only photos with it, add it to my photos, rename it, move it and delete it
      And it is about Rome, also while another keyword is highlighted
      And if only some of my photos have Rome, it goes to all of them
      But if all of them have it, I can remove it instead
      And if I filter by Rome alone, I can remove it from the filter instead
      And while a single photo is selected, no number is there

    @ui
    Scenario: A right-click below the last keyword of the Keyword List
      Given Rome is highlighted
      When I right-click below the last row
      Then no menu opens

    @ui
    Scenario: The menu without the mouse
      Then VoiceOver can open the menu at each keyword

    @ui
    Scenario: Another keyword has the same name
      Given the keywords Italy > Rome and Georgia > Rome
      When I open the context menu of the one in Italy
      Then its items name “Italy > Rome”, and so does the Keywords menu
      But the items of Family, whose name no other keyword has, name only “Family”

  Rule: An item only does what its title says

    @ui
    Scenario: Other photos are selected while the menu is open
      Given the open menu offers Remove “Rome” from 2 Photos
      When a refresh changes which photos are selected, and I choose the item
      Then no photo gets or loses a keyword, and chidori says that the selection changed

    @ui
    Scenario Outline: Other keywords are on the same photos while the menu is open
      Given the open menu offers <item>
      When it would offer the opposite by now, and I choose the item
      Then no photo gets or loses a keyword, and chidori says that the keywords changed

      Examples:
        | item                        |
        | Remove “Rome” from 2 Photos |
        | Add “Rome” to 2 Photos      |

    @ui
    Scenario: The filter changes while the menu is open
      When I choose Show Only Photos with “Rome”, and the filter has only Rome by now
      Then it stays that way
      And when I choose Remove “Rome” from the Filter, and Family is in it too by now, Family stays

  Rule: What is off for a moment is gray and says why

    @ui
    Scenario Outline: What the context menu can't do now
      Given <reason>
      Then adding and removing Rome is gray in the context menu, and its tooltip says why
      And everything else in it still works

      Examples:
        | reason                                                         |
        | no photo is selected                                           |
        | chidori is still reading the keywords of my photos             |
        | the keywords of my photos couldn't be read                     |
        | more photos are selected than can get a keyword at once        |
        | only files that can't get keywords are selected                |
        | the photos of a refused change are being read again            |

    @ui
    Scenario: The right panel is hidden
      Given I filter by Rome, and the right panel is hidden
      When I select 2 photos that have Rome
      Then the menu of Rome in the filter bar offers Remove “Rome” from 2 Photos

  Rule: Renaming always happens in the Keyword List

    @ui
    Scenario Outline: The keyword isn't in view there
      Given <hidden>
      When I choose Rename “Rome”… in another place than the Keyword List
      Then I can type in a field with its name in the list
      And after Return the keyboard is back with the photos

      Examples:
        | hidden                                              |
        | the right panel is hidden                           |
        | the section Keyword List is closed                  |
        | Italy, which Rome is in, is closed                  |
        | the list shows only keywords with "fam" in the name |
        | I choose it in the list for filtering by keywords   |

    @ui
    Scenario: The keyword is far down the list
      Given 300 keywords, and the right panel is hidden
      When I rename one of the last ones from the filter bar
      Then the field with its name is in view

    @ui
    Scenario: Deleting a keyword from the list for filtering by keywords
      When I choose Delete “Rome”… there
      Then I am asked first, as everywhere
