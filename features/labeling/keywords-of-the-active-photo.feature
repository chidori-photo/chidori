Feature: Giving the keywords of the active photo to all selected ones
  I give one photo of a series its keywords and select the rest. With one command, all of them get
  what they lack.

  Rule: It only adds

    @ui
    Scenario: The others get what they lack
      Given the active photo has Family and Rome, and another selected one has Family and Boats
      When I choose Add Keywords of Active Photo in the Keywords menu or in the photo's context menu
      Then the other one has Family, Rome and Boats
      And the labels, the ratings and the active photo are as before
      And the numbers of the recent keywords too

    @ui
    Scenario: Taking it back
      When I undo it, with Command-Z or in the message
      Then each photo has the keywords it had before, all in one step

    @ui
    Scenario: What I read and hear about it
      When several photos got several keywords
      Then a message says to how many photos how many keywords went, as for any keyword that I add
      And VoiceOver says the same, and I am asked nothing, however many are selected
      And if some had a part of them before, it says up to how many keywords a photo got
      And if all of them have all the keywords already, I read that nothing changed

  Rule: The active photo is as I see it

    @ui
    Scenario: Right after adding a keyword
      Given I press Return on another keyword for the active photo, which was selected alone
      When I select the others too and choose the command at once
      Then they also get that keyword

    @ui
    Scenario: One of them was replaced on the NAS
      Given a selected photo without keywords was replaced by another photo since I selected it
      When I choose the command
      Then no photo changes, and I read why
      But if another photo took the place of the active one, the others still get what the one I saw has
      And the photo that took its place gets nothing

    @ui
    Scenario: The keywords are gone
      Given something else took the keywords of the active photo away, and I don't see it yet
      When I choose the command
      Then I read that it has none, and Command-Z right after that takes nothing back

  Rule: The menu says what it will do

    @ui
    Scenario: The number of photos
      Given 4 selected photos and a file that can't get keywords
      Then the item is called Add Keywords of Active Photo to 3 Others
      But if chidori doesn't know how many can get keywords, it has no number

    @ui
    Scenario: The active file can't get keywords
      Given chidori can't show the active file anymore, but it still has Rome
      When I choose the command for it and 2 photos
      Then the item says to 2 Others, and both photos get Rome

    @ui
    Scenario: In Loupe view
      Given several photos are selected and the active one is shown large
      When I choose the command
      Then the others get what they lack, as in the grid

    @ui
    Scenario Outline: When there is nothing to give
      Given <case>
      Then the item is gray, and its tooltip says why

      Examples:
        | case                                |
        | only one photo is selected          |
        | the active photo has no keywords    |
        | none of the others can get keywords |

    @ui
    Scenario: Another selection by then
      Given the menu is open for some photos
      When others are selected, or another one is active, before I choose the item
      Then nothing changes, and I read why
