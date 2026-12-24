Feature: The Keywording panel
  A panel on the right shows the keywords of what I selected, as in Lightroom
  Classic. In the grid it is about the whole selection, in Loupe view only about the
  photo I see.

  Rule: The panel shows the keywords of the selection

    @ui
    Scenario: Showing and hiding the panel
      When I press F8 or choose it in the View menu
      Then the panel appears beside the photos, or goes away
      And the photos I was looking at stay in view
      And pressing F8 twice quickly shows and hides it
      And while it is hidden, no keywords are read
      And it is as I left it when I open chidori again

    @ui
    Scenario: The panel has room of its own
      Given the window is as small as it can get
      When I show the panel
      Then the window gets wide enough for the folders, the photos and the panel
      And it stays on the screen
      And I still see a full row of photos, and nothing ends outside the window
      When I hide the panel
      Then the window has its former size and place, unless I changed them

    @ui
    Scenario: The keyboard stays with the photos
      Given the panel has the keyboard
      When I hide it
      Then the keys act on the photos

    @ui
    Scenario: The keywords of one photo
      Given a photo with the keywords Rome in Italy, and Family
      When I select it
      Then I read "Family" and "Italy > Rome"
      And Italy isn't shown as a keyword of its own

    @ui
    Scenario: The keywords of several photos
      Given three selected photos, all with Family and one with Rome
      Then I read that Family is on all of them and Rome on 1 of 3
      And VoiceOver says the same

    @ui
    Scenario: Loupe view is about one photo
      Given several selected photos
      When I open Loupe view
      Then the panel shows the keywords of the photo I see, and only that one
      When I go to the next photo
      Then it shows those of that one

    @ui
    Scenario: Moving on quickly
      When I go through photos faster than their keywords are read
      Then the panel never shows the keywords of another photo than the selected one

    @ui
    Scenario: The photos were read again
      Given the keywords of the selected photo are being read
      When the folder is read again and the photo has another keyword by then
      Then the panel shows that one, whichever read ends last

    @ui
    Scenario: Nothing is selected
      When no photo is selected
      Then the panel says so

    @ui
    Scenario: The keywords can't be read
      Given the catalog can't be read at the moment
      When I select a photo
      Then the panel says so instead of showing no keywords
      And I can try again
