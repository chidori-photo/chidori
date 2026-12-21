Feature: App startup shell
  The app opens its local catalog before showing the Library workspace.

  @ui
  Scenario: Local catalog opens
    Given no catalog is open yet
    When I launch chidori
    Then the window shows that the local catalog is ready

  @ui
  Scenario: Local catalog cannot be opened
    Given the local catalog folder cannot be created
    When I launch chidori
    Then the window explains what failed and how to recover
    And the app stays open

  @ui
  Scenario: Startup opens the catalog only once
    Given the local catalog has finished opening
    When the window task runs again
    Then the catalog is not reopened
