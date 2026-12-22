Feature: Folder and media item color labels
  Folders and media items share one set of five named color labels. A label can
  be set or cleared, persists in the catalog, survives rescans, and is always
  shown by name as well as color.

  @domain
  Scenario: Labels start unset and can be set or cleared
    Given a folder and a media item with no color label
    When each receives a color label
    Then both report that label
    When each is cleared
    Then both report no color label

  @persistence
  Scenario: Migrating from schema v5 adds optional labels without losing rows
    Given a schema version 5 catalog with a folder and a media item
    When the catalog opens and migrates
    Then existing rows have no color label
    And setting folder and media item labels survives reopening the catalog
    And clearing a label persists as unlabeled

  @persistence
  Scenario: The catalog rejects unknown and corrupt color labels
    Given a catalog database
    When a stored label is outside the five named colors
    Then the write is rejected
    And a corrupt stored label read back reports invalid stored data

  @services
  Scenario: The catalog adapters set and clear labels identically
    Given a fake and a GRDB catalog with a folder and media items
    When labels are set and cleared
    Then both adapters return the same labeled folders and items
    And rescanning or upserting an existing item preserves its label
    And setting labels for a batch with an unknown item rolls back every change

  @ui
  Scenario: The app updates folder and selected item labels
    Given an open library with a folder and a photo
    When the user labels the folder and the selected photo
    Then the folder tree, folder header, and grid cell show the label by name
    And the labels persist after reopening the library

  @ui
  Scenario: Clearing a label removes it everywhere
    Given a labeled folder and a labeled photo
    When the user clears each label
    Then both show no label

  @domain
  Scenario: Color labels use the five named colors
    Given the default color label set
    When I list the labels
    Then they are red, yellow, green, blue and purple
