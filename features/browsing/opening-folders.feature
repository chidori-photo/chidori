Feature: Opening a folder
  Photos only move when I move them. So the ones I see stay until those of the next
  folder are there, and what I do meanwhile is never done to photos that are about to
  go.

  Rule: The photos I see stay until the next ones are there

    @ui
    Scenario: Opening another folder
      Given I see the photos of a folder
      When I open another folder
      Then the folder tree shows the other one as selected at once
      And the photos, the filmstrip, the toolbars and the window's title stay as they are
      And once the photos of the other folder are there, they and its name take their place
      And I see them from the first one on

    @ui
    Scenario Outline: Opening takes longer than a moment
      Given I see the photos of a folder
      When I open another folder and that takes longer than a moment
      Then I read in place of the photos that <what goes on>, and can cancel that
      And the window's title is the name of the folder that is opening

      Examples:
        | what goes on                | because                                 |
        | the folder is opening       | it is sorted and shows only its own     |
        | its photos are being sorted | it also shows the photos of subfolders  |
        | they are being shuffled     | I chose random order                    |

    @ui
    Scenario: The progress appears gently
      When I read that something takes a while
      Then the text has faded in, and nothing else moved for that
      But with Reduce Motion it is there at once

    @ui
    Scenario Outline: The photos from before are gone
      Given I see the photos of a folder
      When <something> takes their place
      Then they are gone at once, also for the keys, the menus and VoiceOver

      Examples:
        | something                               |
        | what goes on while a folder opens       |
        | the problem that a folder can't be read |
        | another folder                          |

  Rule: What I do meanwhile isn't done to the photos from before

    @ui
    Scenario Outline: Doing something with photos while another folder opens
      Given a photo is selected, and I opened another folder whose photos aren't there yet
      When I <do something> with the mouse, a key or a menu
      Then nothing happens to the photos that I still see
      And nothing of it is done to the other folder's photos once they are there

      Examples:
        | do something                                        |
        | set a color label                                   |
        | add a keyword                                       |
        | select other photos, or none                        |
        | go to Loupe view or back, or zoom                   |
        | choose Reveal in Finder or Open in External Player  |
        | choose a filter or another thumbnail size           |

    @ui
    Scenario: What can't be used while a folder opens
      Given a photo is selected, and I opened another folder whose photos aren't there yet
      Then everything in the photos' context menu is gray and says that a folder is still opening
      And the buttons of the keywords and the filter stay as they are if the folder is there at once
      But they are disabled once I read that it is opening

    @ui
    Scenario: Choosing a sort order while a folder opens
      Given I opened another folder whose photos aren't there yet
      When I choose another sort order
      Then I see that folder in the new order
      And the photos from before stay as they are until then

  Rule: What changes meanwhile is there, and nothing is read or said without a reason

    @ui
    Scenario: The library is refreshed while a folder opens
      Given I opened another folder whose photos aren't there yet
      When a check finds a new photo in it, and the library is refreshed
      Then I see the folder with the new photo, whichever is ready first
      And I don't read that its photos are being sorted

    @ui
    Scenario: Sorting a folder whose photos are being indexed
      Given I see the photos of a folder that is being indexed
      When I choose another sort order
      Then I soon see the photos in that order, however many are added meanwhile
      And those that were added follow

  Rule: The folder I chose last counts

    @ui
    Scenario: Going on to a third folder
      Given I opened another folder whose photos aren't there yet
      When I open a third one
      Then I see only the third one, also if the second one is ready later
      And the photos of the first one don't come back in between

    @ui
    Scenario Outline: The folder doesn't open
      Given a photo is selected, and I opened another folder
      When <it doesn't open>
      Then the folder from before is selected in the tree again
      And I see its photos with the same one selected, and what changed in it meanwhile
      And I read a message only if something went wrong

      Examples:
        | it doesn't open                |
        | I cancel before it is there    |
        | it can't be read               |
        | it is no longer in the catalog |

    @ui
    Scenario: Quitting while a folder opens
      Given a photo is selected, and I opened another folder whose photos aren't there yet
      When I quit chidori and open it again
      Then I see the folder and the photo from before

  Rule: VoiceOver knows when the photos are there

    @ui
    Scenario: VoiceOver says that a slow folder is open
      Given VoiceOver said that a folder is opening, or that its photos are sorted or shuffled
      When its photos are there
      Then VoiceOver says that the folder is open, with its name
