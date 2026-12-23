Feature: Filmstrip
  The filmstrip shows the photos around the active one, without taking much space
  from the photos above it. It has no names, so each photo's marks have to tell
  what I would otherwise read there.

  @ui
  Scenario: The filmstrip leaves the window to the photos
    Given a folder with many photos is open
    When I look at a large window or at the smallest one
    Then the filmstrip is about half as high as a row of the grid
    And I see at least one full row of the grid above it

  @ui
  Scenario: No names below the photos
    Given the filmstrip shows photos and videos
    When I look at it
    Then there is no name below them
    And VoiceOver still reads name, kind, state and color label

  @ui
  Scenario: Videos have a mark
    Given a photo and a video with the same picture
    When I look at them in the filmstrip, in light or dark mode
    Then only the video has a small camera below it
    And a color label is next to the camera with its whole name

  @ui
  Scenario: Items without a thumbnail say why
    Given items that are missing, unsupported, loading or unavailable
    When I look at them in the filmstrip
    Then each has its symbol in place of the photo and the word for it below

  @ui
  Scenario: The active photo differs by its shape
    Given several photos are selected
    When I look at the filmstrip
    Then all of them have a blue outline
    And only the active one also has a filled line below it
    And I can still see its color label there, also the blue one
