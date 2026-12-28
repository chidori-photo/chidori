Feature: See how many photos a folder has
  The folder tree says how many photos and videos are in each folder and all its
  subfolders. What chidori doesn't know has no number. Counting happens in the
  background and never holds me up.

  @domain @services
  Scenario Outline: The number of a folder
    Given a folder with <inside>
    When I look at the folder tree
    Then its row has <number>

    Examples:
      | inside                                                         | number         |
      | 3 photos and a video                                           | 4              |
      | 3 photos, and a subfolder with 2, whichever way photos are shown | 5            |
      | 3 photos and an unsupported file                               | 3              |
      | 3 photos, one of which is missing                              | 2              |
      | 3 photos, and a missing subfolder that had 2                   | 3              |

  @domain
  Scenario Outline: What isn't known has no number
    Given a folder where <inside>
    When I look at the folder tree
    Then its row has <number>

    Examples:
      | inside                                                    | number                     |
      | nothing is indexed, at any depth                          | no number                  |
      | nothing is indexed yet, although it waits for indexing    | no number                  |
      | everything is indexed, and there are no photos            | 0                          |
      | no photo was found again yet, and it may have changed     | no number                  |
      | only a subfolder is indexed                               | the number of that one     |
      | indexing has found 7 photos so far                        | 7                          |
      | nothing can be found anymore, because it is missing       | no number                  |

  @ui
  Scenario: The number is easy to read and moves nothing
    Given a folder tree with numbers
    When I look at a row
    Then the number is gray, at the right end of the row
    And its digits are grouped as everywhere on this Mac
    And I can read it in light and dark, also in the selected row
    And with Increase Contrast it is as strong as the name
    When a number changes
    Then the names, the selection, the folders I opened and the place I scrolled to stay

  @ui
  Scenario Outline: The numbers are in one column
    Given a folder with <what> and one with nothing but its number
    When I look at their rows, also in the narrowest sidebar
    Then both numbers end at the same edge, whether they are 1 or 3,500,000
    And <what> is before the number, where the name is cut off no sooner than without a column

    Examples:
      | what                     |
      | a mark                   |
      | a color label            |
      | a mark and a color label |

  @ui
  Scenario: A folder without a number
    Given a folder that isn't indexed
    When I look at its row
    Then its mark is where the numbers of the other folders end
    And with a color label, its dot is there, and the mark before it

  @ui
  Scenario: Marks come and go while indexing runs
    Given a folder with a number and a color label
    When its mark appears or goes, or chidori looks for its subfolders
    Then its number stays where it is
    And the dot of its color label does too

  @ui
  Scenario: A narrow sidebar cuts off the name first
    Given the sidebar is as narrow as it gets, and a folder with a long name has 1,234,567 photos
    When I look at its row
    Then I see the whole number and as much of the name as fits
    And its tooltip has the whole name, the number and the state of the folder

  @ui
  Scenario: VoiceOver says what is counted
    Given the folder "Travel" with 348,141 photos and videos
    When I go through the folder tree with VoiceOver
    Then I hear "Travel, 348,141 photos and videos", and then its state and color label

  @ui
  Scenario: The numbers are there when the library is
    When I open chidori
    Then the folder tree appears without numbers
    And the numbers appear as soon as they are counted

  @ui
  Scenario Outline: The numbers follow what changes
    Given a folder tree with numbers
    When <change>
    Then the numbers are right a few seconds later, without opening chidori again

    Examples:
      | change                                                                    |
      | indexing ends                                                             |
      | a check for changes finds that a photo is in another folder now           |
      | I open a folder and one of its photos is missing                          |
      | I open a folder, and another one before chidori has found a new photo in it |

  @ui
  Scenario: The numbers grow while indexing runs
    Given indexing is running
    Then I see the numbers grow before it ends

  @ui
  Scenario: Many changes don't keep chidori counting
    Given the numbers were just counted
    When much changes within a few seconds
    Then chidori counts only once more, after 5 seconds
    And the numbers are those after the last change

  @ui
  Scenario: Only the newest count stays
    Given chidori is counting, and something changes meanwhile
    Then it finishes that count and then counts again
    And I never see older numbers replace newer ones

  @ui @persistence
  Scenario: Counting never holds me up
    Given a library with 3,500,000 photos in 40,000 folders, and chidori is counting
    When I open a folder or change a color label
    Then that takes no longer than without counting
