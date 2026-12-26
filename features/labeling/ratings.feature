Feature: Ratings
  I give photos and videos one to five stars, or reject them. Rejected means that I want
  to delete the photo later. chidori deletes nothing.

  @domain
  Scenario: A rating is stars, rejected or nothing
    Then a photo is unrated, is rejected or has one to five stars
    And rejected isn't a number, so nothing takes it for few stars

  @domain
  Scenario: Other numbers of stars don't exist
    When I try to make a rating of -1, 0 or 6 stars
    Then there is none

  @services
  Scenario: Rating several photos at once
    Given a photo with three stars and an unrated one
    When I give both five stars
    Then both have five stars, and keep their labels and keywords
    When I reject both
    Then both are rejected and have no stars
    When I remove their ratings
    Then both are unrated

  @services
  Scenario Outline: One of the selected photos isn't the same anymore
    Given I selected several photos
    When one of them <has changed>
    And I rate them
    Then no rating changes

    Examples:
      | has changed                             |
      | is in another place or has another file |
      | is gone from the catalog                |

  @services
  Scenario: Files that chidori can't show get no rating
    Given a photo, a video and an unsupported file
    When I rate or reject all three
    Then the photo and the video have the rating, and the file has none
    And I can tell that one file was left out

  @services
  Scenario: A photo that can't be shown for a while keeps its rating
    Given a photo with a rating
    When chidori can't decode it anymore
    Then it still has its rating, and I can remove that and undo it

  @domain @services
  Scenario: Undoing and redoing a rating
    Given a photo with three stars, a rejected one and an unrated one
    When I reject all three and undo that
    Then each has what it had before
    When I redo it
    Then all three are rejected

  @domain @services
  Scenario Outline: What an undo leaves out
    Given I gave two photos four stars
    When one of them <has changed since>
    And I undo that
    Then it keeps what it has, and is counted as left out
    And the other one is unrated

    Examples:
      | has changed since                           |
      | has another file                            |
      | is gone from the catalog                    |
      | got another rating outside the undo history |
      | got the same rating from a match            |

  @services
  Scenario Outline: A rating stays with its photo
    Given a photo that <is rated> and has no label or keywords
    When <something happens>, and the folders are checked
    Then the rating is on that photo, wherever it is now
    And no other photo has it

    Examples:
      | is rated   | something happens                                     |
      | has stars  | it is moved or renamed                                |
      | is rejected | it is moved or renamed                               |
      | has stars  | another photo takes its place                         |
      | is rejected | another photo takes its place                        |
      | has stars  | it goes missing and comes back                        |
      | is rejected | it swaps its place with one of the same size and time |

  @domain @services
  Scenario: Two different ratings are never merged
    Given a photo with two stars that was moved, and that I rejected in its new place
    When a scheduled rescan runs
    Then both items stay, each with its rating

  @services
  Scenario: The first rating has the photo read
    Given a photo that no check has read yet
    When I rate it, reject it, or undo removing its rating
    Then chidori reads it in the background, so that the rating can follow it

  @persistence
  Scenario: Ratings are in the catalog and its backups
    Given I rated one photo and rejected another
    When I quit chidori and open it again, or open a backup
    Then both have what I gave them

  @persistence
  Scenario: The catalog refuses anything else
    When something other than -1 to 5 is written as a rating
    Then the catalog refuses it
    And a damaged one is an error, and never shown as another rating

  @persistence
  Scenario: Updating chidori keeps my catalog
    Given a catalog of the release before, with labels, keywords and missing photos
    When I open it with this version
    Then everything is still there, and every photo is unrated

  @persistence
  Scenario: Looking for photos with a rating stays fast
    Given a folder with many photos, of which hardly any has a label, rating or keywords
    When a check looks for those that have
    Then the catalog doesn't read the others
