Feature: Media item browser actions
  Photos and videos can be opened outside of chidori without modifying originals:
  Reveal in Finder shows the cataloged file, and videos can open in an external player such as IINA.

  @services
  Scenario: Resolve a cataloged item to its mounted path
    Given a cataloged present photo, video and unsupported file
    And the catalog volume is mounted
    When an item action is resolved
    Then the result carries the item, action and absolute path

  @services
  Scenario: Unsupported actions and unavailable files are rejected with typed errors
    Given a missing item, an unsupported file, a missing file and an unmounted volume
    When an incompatible or unavailable action is resolved
    Then a typed media item action error is returned
    And the action performer is never invoked

  @filesystem
  Scenario: The local file probe distinguishes present media from missing paths
    Given a temporary regular file, directory, symlink and absent path
    When the probe checks each path
    Then only the regular file is reported present

  @ui
  Scenario: The Photo menu
    When I open the Photo menu in the menu bar
    Then it has Color Label, and in a group below that Reveal in Finder and Open in External Player
    And nothing in it is about the list of keywords

  @ui
  Scenario Outline: The context menu of a photo or video
    When I right-click a photo or video in <place>
    Then I can choose Reveal in Finder, and for a video also Open in External Player
    And it is the active one. If others are selected with it, they stay selected, or else it alone is

    Examples:
      | place         |
      | the grid      |
      | the filmstrip |

  @ui
  Scenario: A right-click beside the photos
    Given several photos are selected
    When I right-click the space between photos in the grid or the filmstrip
    Then no menu opens, and my selection stays

  @ui
  Scenario: The folder is refreshed while a context menu is open
    Given the context menu of a video is open in the grid, the filmstrip or Loupe view
    When a check for changes finds other photos, and another one becomes active
    And I choose Reveal in Finder or Open in External Player
    Then it is done for the video that I right-clicked

  @ui
  Scenario: The context menu of a photo whose details are still loading
    When I right-click it in the grid, the filmstrip or Loupe view
    Then the menu has the same items, but none can be chosen

  @ui
  Scenario: The context menu of the large photo without the mouse
    Given a photo or a video is shown large
    When I press the key for context menus, such as Control-Return
    Then its context menu opens

  @ui
  Scenario: The app performs item actions using the system performer
    Given an open folder with a selected photo and a selected video
    When the user invokes Reveal in Finder or Open in External Player
    Then the resolved target is handed to the system performer
    And incompatible or failed actions show plain recovery copy
    And path resolution runs off the main actor

  @ui
  Scenario: The external video performer prefers an installed player and falls back
    Given a preferred video player application is available
    When a video opens externally
    Then the preferred player is used
    And when it is unavailable or fails the system default handler is used

  @services @ui
  Scenario Outline: The commands give up when the NAS doesn't answer
    Given the NAS doesn't answer when chidori looks for <what>
    When I choose Reveal in Finder or Open in External Player
    And the time limit has passed
    Then I see that the NAS doesn't answer, and not that the volume or file is gone
    And I can choose both commands again
    And they work once the NAS answers

    Examples:
      | what       |
      | the volume |
      | the file   |

  @services
  Scenario: The commands wait for a slow NAS after chidori starts
    Given the NAS needs a while to answer for the first time
    When I choose Reveal in Finder or Open in External Player
    Then the file is shown or opened once the NAS answers, instead of an error

  @ui
  Scenario: A command ends when I go on to another photo
    Given Reveal in Finder or Open in External Player waits for the NAS
    When I select another photo or video
    Then I can choose both commands for it at once
    And the first photo or video isn't shown or opened later
    And I see no error about it

  @ui
  Scenario: A command goes on when I click the same photo again
    Given Reveal in Finder waits for the NAS
    When I click the photo that is selected
    And the NAS answers
    Then Finder shows the file

  @ui
  Scenario Outline: A command goes on while its photo is the active one
    Given Reveal in Finder waits for the NAS
    When <change>
    Then the command for the active photo goes on

    Examples:
      | change                                                     |
      | I add another photo to the selection, or remove it         |
      | another selected photo is gone after a check for changes   |
      | a filter hides another selected photo                      |

  @ui
  Scenario: A command ends when its photo isn't the active one anymore
    Given Reveal in Finder waits for the NAS
    When its photo is gone after a check for changes, or a filter hides it, or another selected photo becomes the active one
    Then the file isn't shown later

  @ui
  Scenario: The window doesn't wait for another look at the file
    Given chidori has found the file of my photo or video
    When the NAS stops answering before the file is shown or opened
    Then chidori hands the file over without looking at it again
