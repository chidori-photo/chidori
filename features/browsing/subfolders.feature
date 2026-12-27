Feature: Photos in subfolders
  A folder shows its own photos, or also those of all folders below it. One switch,
  Show Photos in Subfolders, decides that for every folder and every sort order, and
  chidori remembers it.

  Rule: One switch counts for every folder and sort order

    @ui
    Scenario Outline: Turning the switch on
      Given a folder sorted by <order>, with photos of its own and in subfolders
      When I turn on Show Photos in Subfolders
      Then I see all of them in one order by <order>, and not folder by folder

      Examples:
        | order         |
        | filename      |
        | capture date  |
        | date modified |
        | date added    |
        | random order  |

    @ui
    Scenario: Turning the switch off
      Given I see the photos of a folder and its subfolders
      When I turn off Show Photos in Subfolders
      Then I see only the folder's own photos, in the same sort order as before
      And if I turn it on again, no photo of the subfolders stays blank

    @ui
    Scenario: The switch stays when I go on
      Given I turned on Show Photos in Subfolders
      When I choose another sort order, open another folder, or quit chidori and open it again
      Then the switch is still on, and I see the photos of subfolders there too

    @ui
    Scenario Outline: The first start with this version
      Given I left version 0.1.3 with photos <sorted>, and my shuffle settings <included> subfolders
      When I open this version
      Then the switch is <state>
      And my shuffle settings are as before

      Examples:
        | sorted             | included       | state |
        | in random order    | included       | on    |
        | in random order    | didn't include | off   |
        | sorted by filename | included       | off   |

  Rule: I find the switch and see its state

    @ui
    Scenario: The switch in the toolbar
      Given a folder is open, in the grid or in Loupe view
      When I look at the left end of the toolbar below the photos
      Then I see the switch there, and a filled symbol with a frame says that it is on
      And it stays there whatever I select or choose, in every window
      And its tooltip and VoiceOver say what it is, and VoiceOver says whether it is on

    @ui
    Scenario: The switch in the menu
      When I open the View menu
      Then it has Show Photos in Subfolders, with a check mark while it is on

    @ui
    Scenario: VoiceOver says what changed
      When I turn the switch on or off
      Then VoiceOver says once the photos are there whether those in subfolders are shown

  Rule: My place stays

    @ui
    Scenario Outline: The photos that I look at are still shown
      Given I selected some photos and see the active one, in <view>
      When I turn the switch on or off, and the photos are still shown
      Then the same photos are selected, and the same one is active
      And I still see it in the same place

      Examples:
        | view                          |
        | the grid, scrolled down       |
        | the filmstrip, scrolled along |
        | Loupe view                    |

    @ui
    Scenario: At the start of a folder, I see the photos that come first
      Given the grid and the filmstrip are at their very start, with or without a selected photo
      When I turn the switch on, and photos of subfolders come first
      Then both are still at their start and show those photos
      And no button says that there are new photos above
      But in Loupe view the filmstrip still shows my photo

    @ui
    Scenario: I scrolled away from the active photo
      Given I scrolled to other photos than the active one
      When I turn the switch on or off
      Then I still see the photos that I scrolled to, and not the active one

    @ui
    Scenario: The photos that I look at are in a subfolder
      Given I look at photos of a subfolder, and one of them is selected
      When I turn the switch off
      Then I see the nearest photos that are left
      And the photo isn't selected anymore

    @ui
    Scenario: A filter hides some photos
      Given I filter the folder by a color label
      When I turn the switch on or off
      Then I see only photos with that label, now with or without those in subfolders
      And the photo that I looked at keeps its place

    @ui
    Scenario: The filmstrip follows another active photo
      Given I look at a photo of a subfolder in Loupe view, and another one is selected
      When I turn the switch off, and the other photo takes its place in Loupe view
      Then I see that one in the filmstrip too

  Rule: I know what I see

    @ui
    Scenario: Subfolders are shown in any sort order
      Given the switch is on
      When I look at the window
      Then the status says that subfolders are shown, and the toolbar where the active photo is
      And if some subfolders aren't indexed, I read that too

  Rule: Photos that come and go appear in every sort order

    @ui
    Scenario: Photos appear while they are indexed
      Given a folder sorted by filename together with its subfolders
      When chidori indexes photos in a subfolder
      Then they appear in their places
      And once indexing ends or is paused, I see all of them

    @ui
    Scenario: Photos change on the NAS
      Given a folder sorted by filename together with its subfolders
      When chidori checks for changes and finds that a photo in a subfolder left and another arrived
      Then the first one disappears and the other one is in its place

  Rule: I don't have to wait for a large folder

    @ui
    Scenario: Sorting takes a while
      Given a large folder whose photos take longer than a moment to sort
      When I turn on the switch
      Then I read that the photos are being sorted, not shuffled, and can cancel that
      And until they are there, I see the photos from before, and the switch is still off

    @ui
    Scenario: Canceling
      Given a large folder that is being sorted together with its subfolders
      When I cancel that
      Then the photos, the sort order and the switch are as before, also after a restart

    @ui
    Scenario: Canceling the first folder after launch
      Given I left chidori in a large folder sorted by capture date together with its subfolders
      When I open chidori again and cancel the sorting
      Then I see only the folder's own photos by capture date until I quit
      And the next time, chidori tries again

    @ui
    Scenario: Choosing something else in the meantime
      Given a large folder that is being sorted together with its subfolders
      When I choose another sort order or shuffle strategy, turn the switch off again, or open another folder
      Then I see only what I chose last

    @ui
    Scenario Outline: What I see stays up to date
      Given I chose another order or turned the switch, and its photos are about to appear
      When <I do something else>
      Then the sort order, the switch and the photos that I see fit together
      And a photo that arrives in the folder appears

      Examples:
        | I do something else                                        |
        | I open another folder and cancel that                      |
        | I open another folder and it can't be shuffled or sorted   |
        | I open another folder, go back at once and cancel that too |
        | I choose the order again that I still see                  |

    @ui
    Scenario: The order that I chose before appears after all
      Given I chose a shuffle strategy, and its photos are about to appear
      When I choose another sort order, and that fails
      Then I see the photos in random order, and VoiceOver says so
      And the message doesn't say that nothing changed

    @ui
    Scenario: A reshuffle counts for the folder that I go back to
      Given I reshuffled and opened another folder, and its photos are about to appear
      When I go back to the first folder at once and cancel that too
      Then I see the first folder in a new random order, with the active photo in view
      And VoiceOver says that the order is new

    @ui
    Scenario: The order can't be worked out again
      Given I went back to a folder in random order, and working its order out again failed
      When chidori goes on indexing
      Then it doesn't try that again by itself, and the message stays
      But it does when I choose something, open a folder or refresh the library

    @ui
    Scenario: Giving up a shuffle that needs subfolders
      Given the switch is off, and I chose a shuffle strategy that turns it on
      When I choose to sort by capture date before the photos are shuffled
      Then the switch stays off

    @ui
    Scenario: Sorting fails
      Given a folder sorted by filename
      When its photos can't be sorted together with those of its subfolders
      Then I read that in plain words, and it doesn't say that they were shuffled
      And the photos, the sort order and the switch are as before

    @ui
    Scenario: A folder on its own can't be sorted
      Given the switch is off, and a folder is about to open in random order
      When I choose to sort by capture date instead, and that fails
      Then I read that in plain words, and nothing about subfolders
      And I am back in the folder from before
      But if it is the first folder after launch, I see it by filename

  Rule: A shuffle that balances folders needs the photos of subfolders

    @ui
    Scenario Outline: Choosing a shuffle
      Given the switch is off
      When I choose <shuffle> in the shuffle menu or the shuffle settings
      Then the switch is <state>

      Examples:
        | shuffle                    | state     |
        | Stratified by folder       | on        |
        | Hierarchical               | on        |
        | Stratified by capture year | still off |
        | Uniform                    | still off |

    @ui
    Scenario: Choosing to balance folders while the photos are sorted
      Given the switch is off, and the photos are sorted by filename
      When I choose Folder under Balance by in the View menu
      Then the photos are shuffled at once, and the switch is on

    @ui
    Scenario: The switch stays on after the shuffle
      Given shuffling by folder turned the switch on
      When I sort by filename, or choose the strategy Uniform
      Then I still see the photos of subfolders

    @ui
    Scenario: Turning the switch off while folders are balanced
      Given the photos are balanced by folder
      When I turn the switch off
      Then I see only the folder's own photos, and the strategy is still chosen
      But choosing the strategy again turns the switch on again

  Rule: A folder without photos of its own says where they are

    @ui
    Scenario: The photos are in the subfolders
      Given an indexed folder without photos or videos of its own, but its subfolders have some
      When I open it
      Then I read "The photos are in the subfolders." where the photos would be
      And Show Photos in Subfolders is a button there
      When I press it
      Then I see the photos of the subfolders
      And the switch is on, in other folders too

    @ui
    Scenario Outline: Some subfolders aren't indexed yet
      Given an indexed folder without photos, whose indexed subfolders have none either
      And <subfolders> indexed yet
      When I open it
      Then I read that there are no photos or videos in this folder, and that <subfolders> indexed yet
      And I can index the folder there

      Examples:
        | subfolders                       |
        | its subfolders aren't            |
        | some of its subfolders aren't    |

    @ui
    Scenario: The subfolders are being indexed
      Given an indexed folder without photos, whose subfolders a job is indexing
      When I open it
      Then I read that its subfolders are still being indexed, without a button
      But while the job is paused, I read that its subfolders aren't indexed yet

    @ui
    Scenario Outline: There are no photos
      Given a folder without photos or videos, and everything in it is indexed
      When I open it with Show Photos in Subfolders <state>
      Then I read "<text>"

      Examples:
        | state | text                                                          |
        | off   | No photos or videos in this folder.                           |
        | on    | No photos or videos in this folder or its indexed subfolders. |

    @services @persistence
    Scenario Outline: What counts as photos in the subfolders
      Given a folder whose subfolders have only <files>
      Then its photos are <where>

      Examples:
        | files                                   | where                 |
        | a photo or a video, however far down    | in the subfolders     |
        | unsupported files                       | not in the subfolders |
        | photos that are missing                 | not in the subfolders |

    @ui
    Scenario: The text is right from the first moment
      When I open a folder without photos
      Then the photos from before stay until I read where its photos are, and that text doesn't change
      And it doesn't change either when a refresh ends that began before the folder opened
      And VoiceOver reads it

    @ui
    Scenario: The photos of the open folder move into a subfolder
      Given the open folder has photos of its own
      When a refresh finds that all of them are in one of its subfolders now
      Then I read that the photos are in the subfolders

    @ui
    Scenario: The text follows what happens in the subfolders
      Given I read that there are no photos in the open folder
      When indexing or a check for changes finds the first photo in one of its subfolders
      Then I read that the photos are in the subfolders

    @ui
    Scenario: A filter that hides everything keeps its own text
      Given the open folder has photos, and a filter hides them all
      Then I read that no photo here fits the filter, and nothing about subfolders
