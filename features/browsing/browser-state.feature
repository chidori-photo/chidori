Feature: Remember the last folder, selection and scroll position
  The library reopens on the last browsed folder and selected item, with the
  grid and filmstrip scrolled back where the user left them.

  @ui
  Scenario: Relaunch restores a valid folder, selected item and scroll anchors
    Given a saved browser state for the catalog volume and root
    And the saved folder and selected item still exist
    When the app model starts again
    Then the saved folder and item are selected
    And the saved grid and filmstrip scroll anchors are queued for restore

  @ui
  Scenario: Missing, corrupt or mismatched saved state falls back cleanly
    Given saved state that is corrupt, from another catalog, or points at a missing folder
    When the app model starts
    Then it falls back to the default root folder with no error banner
    And no scroll anchors are restored

  @ui
  Scenario: Missing items drop only the invalid selection or scroll anchors
    Given saved state for an existing folder with a missing item and one missing scroll anchor
    When the app model starts
    Then the folder is restored
    And the missing selection and invalid scroll anchor are dropped silently
    And the valid scroll anchor is still restored

  @ui
  Scenario: Scroll changes are coalesced into one off-main save
    Given repeated scroll anchor changes in quick succession
    When the debounce interval passes
    Then one save runs off the main actor with the latest anchor
