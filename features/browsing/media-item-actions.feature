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
    Then it has Color Label and Rating, in a group below that Go to Folder, Reveal in Finder and Open in External Player, and last Try Again
    And nothing in it is about the list of keywords

  @ui
  Scenario Outline: The context menu of a photo or video
    Given only <item> is selected
    When I right-click it in the grid, the filmstrip or Loupe view
    Then the menu has <items>, in this order
    And no item shows a key

    Examples:
      | item                                      | items                                                                                                       |
      | a photo                                   | Color Label, Add Keywords…, Add Keywords of Active Photo (gray), a line, Reveal in Finder                                                        |
      | a video                                   | Color Label, Add Keywords…, Add Keywords of Active Photo (gray), a line, Reveal in Finder, Open in External Player                               |
      | a video of a subfolder of the open folder | Color Label, Add Keywords…, Add Keywords of Active Photo (gray), a line, Go to Folder, Reveal in Finder, Open in External Player                 |
      | an unsupported file                       | Color Label, a line, Reveal in Finder                                                                       |
      | a missing photo                           | Color Label, Add Keywords…, Add Keywords of Active Photo (gray)                                                                                  |

  @ui
  Scenario: A right-click on a selected photo
    Given several photos are selected
    When I right-click one of them in the grid or the filmstrip
    Then it becomes the active one, and all of them stay selected
    And the menu is about all of them

  @ui
  Scenario: A right-click on a photo that isn't selected
    Given several photos are selected
    When I right-click another photo in the grid or the filmstrip
    Then the menu is only about that one, and no number is there
    And the same photos are selected, the same one is active, and the toolbar is about them
    And instead of Add Keywords…, the menu has Select and Add Keywords…, because my selection never goes without a word
    And in Loupe view, I still see the same large photo

  @ui
  Scenario: I see which photo a menu is about
    When I right-click a photo that isn't selected
    Then it has a dashed outline while the menu is open, unlike the solid one of the active photo
    And I can see it in light and in dark mode, and it covers nothing of the photo
    And VoiceOver says the photo's name, and that it isn't selected
    When the menu closes, whether I chose something or not, or the photo leaves the view
    Then no photo has a dashed outline
    But a menu about the selection, as the one that a key opens, never shows one

  @ui
  Scenario Outline: What I choose for a photo that isn't selected
    Given several photos are selected, and the menu of another one is open
    When I choose <item>, also if other photos are selected by then
    Then <result>

    Examples:
      | item                                        | result                                                                          |
      | a color label                               | only that photo gets it, and my selection stays                                 |
      | Reveal in Finder or Open in External Player | it is done for that photo, and my selection stays                               |
      | Select and Add Keywords…                    | only that photo is selected, so the right panel is about it, and no photo moves |
      | Go to Folder                                | I see that photo in its folder, and only it is selected                         |

  @ui
  Scenario Outline: A photo that isn't selected is another one by the time I choose
    Given the menu of a photo that isn't selected is open
    When a check for changes finds another photo in its place, and I choose <item>
    Then nothing happens, my selection stays, and I read that the photo has moved or changed

    Examples:
      | item                                        |
      | a color label                               |
      | Select and Add Keywords…                    |
      | Reveal in Finder or Open in External Player |
      | Go to Folder                                |

  @ui
  Scenario Outline: The photo of a menu is gone by the time I choose
    Given the menu of a photo or video is open
    When it is gone from the view after a check for changes, and I choose <item>
    Then nothing happens, my selection stays, and I read that the photo has moved or changed

    Examples:
      | item                                        |
      | Reveal in Finder or Open in External Player |
      | Go to Folder                                |

  @ui
  Scenario: The context menu of several photos
    Given 3 selected photos and an unsupported file that is selected too
    When I right-click one of them in the grid or the filmstrip, or the large photo in Loupe view
    Then the menu starts with Color Label for 4 Photos and Add Keywords to 3 Photos…, and has Add Keywords of Active Photo to 2 Others
    And everything else in it but Try Again is about the photo that I clicked

  @ui
  Scenario: The context menu of photos that chidori doesn't know enough about
    Given I selected all photos of a view, and some of them aren't loaded
    When I right-click one of them, and the right panel hasn't counted those that can get keywords
    Then the menu has Add Keywords… and Add Keywords of Active Photo without a number
    But once the panel has counted them, that number is there

  @ui
  Scenario: The context menu of a photo that isn't selected while another folder opens
    Given 3 photos are selected, the right panel shows their keywords, and another folder is opening
    When I right-click a photo or an unsupported file that isn't selected
    Then the menu is only about that one, and no number is there
    And for the unsupported file, Select and Add Keywords… isn't there

  @ui
  Scenario: Adding keywords from the context menu
    Given the right panel is hidden
    When I choose Add Keywords… or Select and Add Keywords… in the context menu of a photo
    Then the panel is there, and I can type in the field for adding keywords

  @ui
  Scenario: Going to the folder of a photo
    Given I see the photos of a folder and its subfolders
    When I choose Go to Folder for a photo of a subfolder, in its context menu or in the Photo menu
    Then that folder is open and selected in the folder tree
    And only that photo is selected, and it is in view
    And no filter is on that could hide it

  @ui
  Scenario: The photo is another one once its folder is open
    When I choose Go to Folder, and its folder has another photo in its place by then
    Then that folder is open, and no photo is selected

  @ui
  Scenario: The folder of the photo can't be opened
    When I choose Go to Folder, and the folder can't be read
    Then I still see the photos from before, and the same ones are selected

  @ui
  Scenario: A right-click beside the photos
    Given several photos are selected
    When I right-click the space beside the photos in the grid or the filmstrip
    Then no menu opens, and my selection stays

  @ui
  Scenario: The folder is refreshed while a context menu is open
    Given the context menu of a video is open in the grid, the filmstrip or Loupe view
    When a check for changes finds other photos, and another one becomes active
    And I choose Reveal in Finder or Open in External Player
    Then it is done for the video that I right-clicked

  @ui
  Scenario: Other photos are selected while a context menu is open
    Given the context menu of 2 photos is open
    When a check for changes changes which photos are selected, and I choose a color label
    Then no photo gets a label, and I read that some of the photos have moved or changed

  @ui
  Scenario: The context menu of a photo whose details are still loading
    When I right-click it in the grid, the filmstrip or Loupe view
    Then I can label it and add keywords, as with the keys
    And Reveal in Finder is gray and says that the details are still loading
    And nothing is there that may not apply to the photo

  @ui
  Scenario Outline: What the context menu of a photo can't do now
    Given <reason>
    When I right-click a photo
    Then <items> gray, and the tooltip says why

    Examples:
      | reason                                         | items                                 |
      | another folder is opening                      | all items are                         |
      | Reveal in Finder waits for the NAS             | Reveal in Finder is                   |
      | an earlier color label is still being saved    | Color Label is                        |

  @ui
  Scenario Outline: The context menu of a photo without the mouse
    Given a photo is active <where>
    When I press the key for context menus, such as Control-Return
    Then the context menu of the active photo opens beside it, also if I had scrolled it out of view
    And without an active photo, none opens
    And VoiceOver can open the menu of every photo

    Examples:
      | where            |
      | in the grid      |
      | in the filmstrip |
      | in Loupe view    |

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
  Scenario: A command ends when its photo isn't there anymore
    Given Reveal in Finder or Open in External Player waits for the NAS, for a selected photo or for another one
    When its photo is gone after a check for changes, or a filter hides it, or a check finds another photo in its place
    Then the file isn't shown or opened later
    But if I chose the command in the menu of a photo that isn't selected, it goes on when only other photos are gone or hidden, and also when I select that photo

  @ui
  Scenario: A command ends when I take its photo out of the selection
    Given several photos are selected, and Reveal in Finder waits for the NAS
    When I click the active one with the Command key
    Then the file isn't shown later

  @ui
  Scenario: The catalog knows before the window that the photo is another one
    When I choose Reveal in Finder or Open in External Player before the window shows that
    Then no file is shown or opened, and I read that the photo has moved or changed

  @ui
  Scenario: The window doesn't wait for another look at the file
    Given chidori has found the file of my photo or video
    When the NAS stops answering before the file is shown or opened
    Then chidori hands the file over without looking at it again
