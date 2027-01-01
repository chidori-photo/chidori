Feature: Repeating my last change for other photos
  One key gives the selected photos what I gave to others last: a label, a rating, or all
  keywords that I added at once. Edit > Repeat says what that is. Which photos it may reach is
  the same as for the change itself: color-labels.feature, ratings.feature and
  keywording-panel.feature.

  @ui
  Scenario Outline: The same again for the next photos
    Given I gave a photo <what>
    Then the Edit menu has Repeat “<title>”
    When I select two other photos and press Command-Y
    Then both have <what>, and no other photo changes
    And one undo takes it away from both
    And that is also so in Loupe view

    Examples:
      | what                                | title                   |
      | the red label                       | Set Red Label           |
      | three stars                         | Set 3 Stars             |
      | Rome, Harbor and 2019, all at once  | Add Rome, Harbor, 2019  |

  @ui
  Scenario: Rejecting photos
    Given I rejected a photo
    Then the Edit menu has Repeat “Reject”

  @ui
  Scenario Outline: However I added the keywords
    When I add keywords with <how>
    Then Repeat adds the same ones
    And the recent keywords keep their numbers when I press Command-Y

    Examples:
      | how                          |
      | the field                    |
      | an answer to a question      |
      | the key of a recent keyword  |
      | Shift-K                      |
      | a box in the Keyword List    |
      | Add Keywords of Active Photo |

  @ui
  Scenario: What I asked for counts, not what changed
    Given a photo that has Rome and the red label already
    When I add Rome and Harbor to it
    Then Repeat adds both
    When I give it the red label
    Then Repeat gives the red label, although nothing changed

  @ui
  Scenario: What was refused counts too
    Given I added Boats to a photo, which was refused because its file is another one by now
    When I select another photo and press Command-Y
    Then that one has Boats

  @ui
  Scenario: After an undo
    Given I added the new keyword Harbor to a photo
    When I undo that, so that Harbor is gone
    Then the Edit menu still has Repeat “Add Harbor”
    When I press Command-Y
    Then Harbor exists again, and the selected photos have it
    When I undo and redo that
    Then it is still Repeat “Add Harbor”

  @ui
  Scenario Outline: What is never repeated
    Given I gave a photo the red label
    When I <do something else>
    Then the Edit menu still has the red label after Repeat

    Examples:
      | do something else                       |
      | remove a label                          |
      | remove a rating                         |
      | remove a keyword, also with Shift-K     |
      | undo or redo something                  |
      | label a folder                          |
      | cancel the question about many photos   |
      | leave a question about a name unanswered |

  @ui
  Scenario: Nothing to repeat
    Given I have just opened chidori
    Then Repeat in the Edit menu is gray and names nothing, whatever I did before I quit

  @ui
  Scenario: A long list of keywords
    Given I added many keywords at once
    Then the title of Repeat is cut off and ends with “…”
    And Command-Y adds all of them

  @ui
  Scenario: The same questions, limits and messages
    Given I gave a photo the red label
    When I press Command-Y with a hundred photos selected
    Then I am asked first, as for the label itself
    But if I added a keyword last, nothing is asked, and a message says how many photos got it
    And without a selected photo I read that I have to select one
    And files that can't get a keyword are left out, and I read how many

  @ui
  Scenario: A keyword has another name or place by now
    Given I added Harbor to a photo
    When I rename it to Port and move it into Places
    Then the Edit menu has Repeat “Add Port”
    And Command-Y adds that one, and no Harbor is created

  @ui
  Scenario: A keyword was deleted
    Given I added the new keywords Harbor and Ferry to a photo
    When I delete Harbor
    Then the Edit menu has Repeat “Add Ferry”
    And Command-Y adds only Ferry, and doesn't create Harbor again
    When I delete Ferry too
    Then Repeat is gray
    When I undo both
    Then the Edit menu has both again after Repeat
    When I also undo that I added them, so that both are gone
    Then Command-Y creates both again

  @ui
  Scenario: Another keyword has the name by now
    Given I added the new keyword "Travel > Harbor" and undid that
    And another keyword is called Harbor since then, somewhere else
    When I press Command-Y
    Then no photo and no keyword changes, and I read why
    And that is also so if it comes right before the change

  @ui
  Scenario: As quickly as I like
    Given the keywords that I typed are still being looked up
    When I select another photo and press Command-Y
    Then it gets them too, and not what I gave before
    But if chidori has to ask about one of them, nothing is repeated, and I read why

  @ui
  Scenario: Chosen in the open menu
    Given I opened the Edit menu, and Repeat is about what I typed last
    When it turns out only then that nothing was added, because chidori has to ask
    And I choose Repeat
    Then no older change is made, and I read that nothing was repeated
    But the key is always for the last change, whatever a menu was about

  @ui
  Scenario: Command-Y belongs to the photos
    When I press Command-Y in a text field, a sheet or another window
    Then no photo changes
    When I hold it down
    Then the change is made once
