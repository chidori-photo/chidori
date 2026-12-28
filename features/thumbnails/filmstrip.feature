Feature: Filmstrip
  The filmstrip shows the photos around the active one, without taking much space
  from the photos above it. It has no names, so each photo's marks have to tell
  what I would otherwise read there.

  @ui
  Scenario: The filmstrip leaves the window to the photos
    Given a folder with many photos is open
    And I haven't changed the height of the filmstrip
    When I look at a large window or at the smallest one
    Then the filmstrip is about half as high as a row of the grid
    And I see at least one full row of the grid above it

  @ui
  Scenario: No names below the photos
    Given the filmstrip shows photos and videos
    When I look at it at its shortest or its tallest
    Then there is no name below them
    And VoiceOver still reads name, kind, state and color label

  @ui
  Scenario: The line below a video has room for its rating and its label
    Given a photo and a video with the same rating, color label and state
    When I look at them in the filmstrip
    Then the line below the video is the same as the one below the photo
    And at the smallest size, it has room for five stars with the whole name of each color
    And the badge over its thumbnail tells the video from the photo (badges.feature)

  @ui
  Scenario: Items without a thumbnail say why
    Given items that are unsupported, loading or unavailable, or missing and not in the cache
    When I look at them in the filmstrip
    Then each has its symbol in place of the photo and the word for it below

  @ui
  Scenario: The active photo differs by its shape
    Given several photos are selected
    When I look at the filmstrip
    Then all of them have the same outline
    And only the active one also has a filled line below it
    And I can still see its color label there, also the blue one

  Rule: I choose how tall the filmstrip is

    @ui
    Scenario: Drag its upper edge
      Given the grid or a large photo is shown
      When I drag the upper edge of the filmstrip up or down
      Then the edge follows the pointer, and the thumbnails grow and shrink with it
      And they stop at the smallest and the largest size
      And the large photo gets sharp again once I let go
      And a quick second press on it drags it too

    @ui
    Scenario: The edge is easy to hit and takes no other clicks
      When I point at the line above the filmstrip, or a few points beside it
      Then the pointer shows that I can drag it, and in which directions
      But a click on a photo or in the toolbar still goes there
      And scrolling there moves the photos under the pointer

    @ui
    Scenario: Another window interrupts dragging
      Given I am dragging the edge below a large photo
      When a sheet or another window comes to the front
      Then the filmstrip stays as tall as it is, and the large photo gets sharp again

    @ui
    Scenario: I don't lose my place while dragging
      Given a folder with many photos is open
      When I drag the edge
      Then the active photo stays in view in the filmstrip
      And the grid shows the same photos in the same place
      But if I scrolled away from the active photo, the one in the middle stays there
      And both stay when the folder is read again meanwhile, also with more photos in it

    @ui
    Scenario: Without the mouse
      When I choose Taller Filmstrip or Shorter Filmstrip in the View menu
      Then the filmstrip gets one step taller or shorter
      And at the largest size, the smallest one, or without a filmstrip, the item is disabled
      And VoiceOver reads the edge with its size, and can adjust it

    @ui
    Scenario: chidori remembers the height
      Given I made the filmstrip taller
      When I open chidori again
      Then the filmstrip is as tall as before
      But if what was saved makes no sense, it has a valid height

    @ui
    Scenario: A low window makes it shorter for the time being
      Given I made the filmstrip as tall as it gets
      When the window gets too low for that, or a message takes the room
      Then the filmstrip is shorter, and I still see a full row of the grid
      When there is room again
      Then the filmstrip is as tall as I chose
