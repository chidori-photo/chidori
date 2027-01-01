Feature: Quit chidori
  Labels and keywords are added by hand. What I changed before I quit is in the
  catalog afterwards, also if it was still waiting to be saved. If it can't be saved,
  I learn that before chidori is gone.

  Logging out, restarting and shutting down the Mac ask chidori to quit in the
  same way as ⌘Q.

  @ui
  Scenario: Changes still wait when I quit
    Given a change to labels or keywords that is still being saved
    And I added a keyword to a photo and gave another one a label meanwhile
    When I quit chidori
    Then it quits once all of them are in the catalog
    And no question appears

  @ui
  Scenario: Nothing waits when I quit
    Given all my changes are in the catalog
    When I quit chidori
    Then it quits at once
    And the same goes while the catalog is still opening, and without a library

  @ui
  Scenario: Undo and redo wait when I quit
    Given a change is still being saved
    And I labeled photos, and pressed ⌘Z and ⇧⌘Z meanwhile
    When I quit chidori
    Then the photos have what they would have if I had waited

  @ui
  Scenario: I change something after I chose to quit
    Given I quit chidori, and it still saves a change
    When I give a photo a label
    Then that label is saved too before chidori quits

  @ui
  Scenario: A waiting change can't be saved
    Given a waiting change fails, or is refused because the photo has moved
    When I quit chidori
    Then the changes after it are saved
    And chidori stays open and says what failed, also if a later change was saved
    And also if a key did nothing meanwhile, because I selected no photo or too many
    And it quits at once when I quit it again

  @ui
  Scenario: A change failed before I quit
    Given a change failed, and chidori has said so
    And another change is still being saved
    When I quit chidori
    Then it quits once that change is in the catalog

  @ui
  Scenario: A waiting undo can't be done
    Given I pressed ⌘Z, and that waits and then fails
    When I quit chidori before that
    Then it stays open and says that nothing was undone

  @ui
  Scenario: Quitting waits for nothing but my changes
    Given a change is in the catalog or was refused
    And chidori still reads the library again, or looks for the photos that fit the filter
    When I quit chidori
    Then it doesn't wait for that, nor for the NAS

  @ui
  Scenario: A folder's label is still being saved
    Given I gave a folder a label that is still being saved
    When I quit chidori
    Then it quits once the folder has the label
    But if the label can't be saved, also only for some of several folders, chidori stays open and says so
    And it quits at once when I quit it again

  @ui
  Scenario: Text that I haven't added
    Given I typed a keyword or a new name for one, but didn't press Return
    When I quit chidori
    Then it quits without adding or renaming anything

  @ui
  Scenario: Rules that I haven't saved
    Given I changed the rules of a smart collection, but didn't save them
    When I quit chidori
    Then it saves what waits, and then asks me whether the new rules can go

  @ui
  Scenario: A waiting keyword needs an answer
    Given I added a keyword, and chidori has to ask me about it once its turn comes
    When I quit chidori before that
    Then it stays open and asks me
    And it quits at once when I quit it again

  @ui
  Scenario: I quit without the window
    Given I closed the window while a change was still being saved
    When I quit chidori
    Then it quits once the change is in the catalog
    And my place in the library is kept

  @ui
  Scenario: A change fails after I quit without the window
    Given I closed the window while a change was still being saved
    And I quit chidori
    When that change fails or needs an answer
    Then the window opens again and shows the message or the question

  @ui
  Scenario: Quitting twice
    Given I quit chidori, and it still saves a change
    When I quit it again
    Then it still saves the change first

  @ui
  Scenario: My place is kept
    Given I quit chidori, and it still saves a change
    When I select another photo before it is done
    Then that photo is selected when I open chidori again
