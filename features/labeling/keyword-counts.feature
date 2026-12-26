Feature: See how many photos a keyword has
  Each keyword in the Keyword List says how many photos and videos in the whole library
  have it or a keyword inside it, so that I find those that I rarely use or misspelled.
  Counting happens in the background and never holds me up.

  @domain @services
  Scenario Outline: The number of a keyword
    Given the keyword Italy with Rome inside it, and Forum inside Rome
    And <photos>
    When I look at the Keyword List
    Then Italy has <number>

    Examples:
      | photos                                              | number |
      | a photo and a video with Italy                      | 2      |
      | a photo with Italy, one with Rome, one with Forum   | 3      |
      | one photo with Italy, Rome and Forum                | 1      |
      | a photo with Rome, and a missing one with Italy     | 1      |
      | a photo with Rome, and an unsupported file with it  | 1      |
      | no photo with any of them                           | 0      |

  @ui
  Scenario: The number is about the whole library
    Given the open folder has one of the 3 photos with Rome
    When I look at the Keyword List
    Then Rome has the number 3
    And its tooltip has the whole path of the keyword and says "in the whole library"

  @ui
  Scenario: The number is easy to read
    Given a Keyword List with numbers
    When I look at a row
    Then the number is gray, right-aligned before the arrow
    And its digits are grouped as everywhere on this Mac
    And I can read it in light and dark, also in the highlighted row
    And with Increase Contrast it is as strong as the name

  @ui
  Scenario: A long name makes room for the number
    Given a keyword with a long name, deep inside others, that 1,234,567 photos have
    When I look at its row
    Then I see the whole number and as much of the name as fits on one line

  @ui
  Scenario: Long names that differ only at the end stay apart
    Given two keywords with long names that differ only at the end
    When I look at their rows
    Then their names are cut off in the middle, and I see both ends

  @ui
  Scenario: The highlighted keyword shows its whole name
    Given a keyword with a long name, deep inside others
    When I go to it with the arrow keys
    Then its whole name stands below the list
    And no row moves, and its own row stays in view

  @ui
  Scenario: A new number moves nothing
    Given I scrolled down in a long Keyword List and highlighted a keyword
    When numbers appear or change
    Then the marks, the names and the arrows stay where they are
    And so do the highlighted keyword and the place I scrolled to

  @ui
  Scenario: VoiceOver says what is counted
    Given the keyword Travel, which 348,141 photos and videos have
    When I go to it in the Keyword List with VoiceOver or the arrow keys
    Then I hear "Travel, 348,141 photos and videos in the whole library", and then its mark

  @ui
  Scenario Outline: The numbers follow what changes
    Given a Keyword List with numbers
    When <change>
    Then the numbers are right a few seconds later

    Examples:
      | change                                                         |
      | I add a keyword to photos, or remove it                        |
      | I undo or redo that                                            |
      | I delete a keyword                                             |
      | chidori finds that a photo with a keyword is missing           |

  @ui
  Scenario: What isn't known yet has no number
    When I show the Keyword List
    Then it appears at once, without numbers until they are counted
    And I can open folders and add keywords meanwhile
    And a new keyword has no number until chidori has counted again
    And if they can't be counted, there are none

  @ui
  Scenario: Labeling quickly doesn't keep chidori counting
    Given the numbers were just counted
    When I add keywords to one photo after another
    Then chidori counts only once more, after 5 seconds
    And the numbers are those after the last change

  @ui
  Scenario: Numbers that I can't see aren't counted
    Given the right panel or its Keyword List is closed
    When something changes
    Then chidori doesn't count the photos of the keywords
    But it does as soon as I open both

  @ui
  Scenario Outline: Opening the Keyword List again
    Given a Keyword List with numbers that I closed
    When <what happened> and I open it again
    Then I see <numbers> at once
    And chidori counts at once, also during the 5 seconds after an earlier count
    And there is never more than one count at a time

    Examples:
      | what happened                    | numbers          |
      | nothing changed                  | the same numbers |
      | a photo got a keyword meanwhile  | no numbers       |

  @ui @persistence
  Scenario: Counting never holds me up
    Given 3,500,000 photos, 1,000,000 of them with keywords, and 10,000 keywords
    When I add a keyword while chidori is counting
    Then that takes no longer than without counting
