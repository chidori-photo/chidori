Feature: Read the event log and find an entry
  Library > Event Log shows what chidori did and what I changed, the newest first. Whatever I
  am looking for, one row above the table finds it.

  @ui
  Scenario: Open the log
    When I choose Library > Event Log
    Then a window has a table with the time, the category, the text and the folder of each entry
    And below it I can read the whole path of the selected entry's folder, and when it began and ended
    And I can read all of a text that is cut off in its row
    And I can copy the selected entries, each with its date and the whole path

  @ui
  Scenario: A heading for each day
    Given the log has entries of several days
    When I read it
    Then the entries of each day have a heading: "Today", "Yesterday", then "Monday, December 28"
    And a day of another year has the year too
    And the heading of the day that I see stays at the top while I scroll
    And right after midnight, "Today" is the new day
    But selecting all and copying leave the headings out

  @ui
  Scenario Outline: Go to the folder of an entry
    Given an entry about photos of the folder Harbor
    And <situation>
    When I double-click the entry, press Return or choose Go to Folder
    Then <result>

    Examples:
      | situation                                 | result                                                        |
      | the library's window is open              | it comes to the front and shows Harbor                        |
      | the library's window is closed            | it opens and shows Harbor                                     |
      | another folder is still opening there     | it shows Harbor, and the photos from before stay until then   |
      | Harbor is open there already              | it comes to the front, and what I selected there stays        |
      | Harbor was renamed or deleted since       | the log's window says that Harbor is no longer in the library |
      | chidori couldn't open the library         | the log's window says so                                      |

  @ui
  Scenario: An entry without a folder
    Given an entry that says that I quit chidori
    When I double-click it
    Then nothing happens, and Go to Folder is gray in its context menu

  @ui
  Scenario Outline: Find entries
    When I choose <filter>
    Then I see only the entries that fit, and how many of all there are

    Examples:
      | filter                                                                       |
      | a text, which can be in any part of an entry, in any case                    |
      | any part of a folder's path, or a date                                       |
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
  Scenario: I open the window again at once
    When I close the window and open it again right away
    Then it shows all entries, and I can search them

  @ui
  Scenario: The log can't be read
    Given the file of the log can't be read
    When I open the window
    Then it says so and offers to try again
    And everything else in chidori works as before
