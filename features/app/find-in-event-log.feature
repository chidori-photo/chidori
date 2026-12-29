Feature: Read the event log and find an entry
  Window > Event Log shows what chidori did and what I changed, the newest first. Whatever I
  am looking for, one row above the table finds it.

  @ui
  Scenario: Open the log
    When I choose Window > Event Log
    Then a window has a table with the time, the category and the text of each entry
    And below it I can read all of the selected entry, however long it is
    And I can copy the selected entries

  @ui
  Scenario Outline: Find entries
    When I choose <filter>
    Then I see only the entries that fit, and how many there are

    Examples:
      | filter                                                                       |
      | a text, which can be in any part of what an entry shows, in any case         |
      | one or more categories                                                       |
      | warnings and errors, or errors only                                          |
      | today, the last 7 days or the last 30 days, today included                   |
      | a date range, with its first and last day, also when the clocks change       |

  @ui
  Scenario: Everything applies together
    Given I search for a text
    When I also choose a category, a level and a time
    Then I see only the entries that fit all of it
    When I choose Reset
    Then I see all entries again

  @ui
  Scenario: An entry over midnight
    Given I rated photos from before midnight until after it
    Then I find that entry on both days

  @ui
  Scenario: More like this one
    When I choose Show Only This Category or Show Only This Folder in the context menu of an entry
    Then I see the entries of the same category, or of the same folder and those inside it

  @ui
  Scenario: No entries found
    When there is no entry of what I am looking for
    Then the window says "No entries found." and offers Reset

  @ui
  Scenario: Something happens while I read
    Given I scrolled down in the log
    When chidori notes something new
    Then the entry is at the top, and what I read stays where it is
    And an entry that doesn't fit what I am looking for doesn't come

  @ui
  Scenario: The log can't be read
    Given the file of the log can't be read
    When I open the window
    Then it says so and offers to try again
    And everything else in chidori works as before
