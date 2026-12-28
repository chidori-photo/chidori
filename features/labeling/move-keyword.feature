Feature: Moving a keyword
  I can put a keyword into another one, or at the top level, with everything inside it. That
  tidies my keywords, and no photo gains or loses one by it.

  Rule: I choose the place by typing

    @ui
    Scenario: Moving a keyword without the mouse
      Given no photo is selected, and I went to Rome in the Keyword List with the arrow keys
      When I choose Move “Rome”… in the Keywords menu
      Then a sheet asks where Rome goes, says where it is now, and I can type
      When I type "fam"
      Then I see Family, and it is highlighted
      When I press Return
      Then Rome is in Family, and no photo has got it or lost it
      And I can go on in the Keyword List, where Rome is highlighted and in view

    @ui
    Scenario: The places that fit
      Given 10,000 keywords
      When I type a part of a name, or a path
      Then I see at most eight keywords, each with the ones it is in, and how many others fit
      And the first one is highlighted, and the arrow keys go to the others
      And chidori doesn't read all keywords from the catalog again for that
      But if no keyword has the text in its name, I read that

    @ui
    Scenario: The top level
      Given Rome is in Italy
      Then the top level is above the keywords that fit
      When I go there with the arrow keys and press Return
      Then Rome is at the top level
      And if I move it again, the top level isn't offered

    @ui
    Scenario: Changing my mind
      When I press Escape in the sheet
      Then nothing has changed, and the keyboard is where it was

    @ui
    Scenario: The sheet with VoiceOver
      Then the title, the field, the places and the buttons have names
      And it says which place is highlighted, which one of how many that is, and why Rome can't go there

  Rule: A place that a keyword can't get is refused with the reason

    @ui
    Scenario Outline: A place that a keyword can't get in the sheet
      Given the keywords Rome in Italy, Forum in Rome, and another Rome in Travel and at the top level
      When I move the one in Italy <where>
      Then I read <reason>, and neither Return nor Move does anything

      Examples:
        | where              | reason                                                  |
        | into itself        | that it can't go into itself or a keyword inside it     |
        | into Forum         | that it can't go into itself or a keyword inside it     |
        | into Travel        | that another keyword in Travel has this name            |
        | to the top level   | that another keyword at the top level has this name     |
        | into Italy         | that it is there already                                |

    @ui
    Scenario: The place was taken meanwhile
      Given an earlier change is still running, which puts another Rome into Family
      When I move Rome into Family
      Then Rome stays where it is, and a message says why
      And undo is about the change before

  Rule: Everything stays about the same keyword

    @ui
    Scenario: What uses the keyword
      Given I filter by Travel, and Rome is the keyword for Shift-K and a recent one
      When I move Italy, which Rome is in, into Travel
      Then I see the photos with Rome too, and the box of Travel has the dot for a keyword inside it
      And Shift-K and Recent Keywords have the same Rome, with its new path

    @ui
    Scenario: The numbers of photos
      When I move a keyword from Italy to Travel
      Then its photos count for Travel and no longer for Italy

    @ui
    Scenario: Undoing a move in the window
      Given I moved Rome into Family
      Then the Edit menu has Undo Move Keyword
      When I undo that, and redo it
      Then Rome is in Italy, and then in Family

  Rule: The Keyword List shows the keyword at its new place

    @ui
    Scenario Outline: The keyword wasn't in view
      Given <hidden>
      When I move Rome from the filter bar into a keyword far down the list
      Then the Keyword List shows Rome there, highlighted, and I can go on with the arrow keys

      Examples:
        | hidden                             |
        | the right panel is hidden          |
        | the section Keyword List is closed |
        | the keywords around it are closed  |

    @ui
    Scenario: The list keeps its place
      Given I scrolled down in the Keyword List
      When I move a keyword into one beside it
      Then the list hasn't scrolled

    @ui
    Scenario: Going on before the keyword is moved
      Given an earlier change is still running
      When I move Rome, and then type in another field
      Then the keyboard stays in that field once Rome is moved

    @ui
    Scenario: Only one question at a time
      Given the sheet for Rome is open, or about to open
      When I want to move or delete Family, or press Return in the Keyword List
      Then no photo gets a keyword, and the sheet is still about Rome
