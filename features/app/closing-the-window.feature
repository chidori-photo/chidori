Feature: chidori works without its window
  Indexing, checks for changes and backups can take hours. They belong to chidori
  and not to the window that shows them.

  @ui
  Scenario: Checks and backups need no window
    Given chidori is open without any window
    When a check for changes and the daily backup are due
    Then both are made

  @ui
  Scenario: I close the window during a check
    Given a check for changes is running
    When I close the window
    Then the check goes on to its end
    When I open the window again
    Then nothing starts a second time
