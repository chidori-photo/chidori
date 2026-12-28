Feature: Browsing in random order
  Random order shows the photos of the open folder shuffled the way I chose in the
  shuffle settings, with those in subfolders if subfolders.feature says so. The
  settings and the seed count for every folder. Opening chidori makes a new order.
  After that, it only changes when I ask for another one.

  Rule: Random order uses my shuffle settings

    @ui
    Scenario: I used random order before there were shuffle settings
      Given I left chidori in random order and never chose shuffle settings
      When I open chidori
      Then I see the folder's own photos in random order, without balancing

    @ui
    Scenario: The settings count for every folder
      Given I chose the strategy Stratified in one folder
      When I open another folder
      Then its photos are shuffled in the same way

    @ui
    Scenario: Reshuffling counts for every folder
      Given two folders I opened in random order
      When I reshuffle one of them
      Then I see it in another order at once
      And the other one has another order too the next time I open it

    @ui
    Scenario: Choosing a strategy while photos are sorted by filename
      Given a folder sorted by filename
      When I choose a shuffle strategy, or apply the shuffle settings
      Then I see the folder in random order
      And the toolbar shows random order and the strategy as chosen

    @ui
    Scenario: Applying the settings as they are
      Given a folder sorted by filename
      When I open the shuffle settings and apply them without a change
      Then I see the folder in random order
      But if it already was in random order, all photos stay in place

  Rule: Each time I open chidori, random order is a new one

    @ui
    Scenario: Opening chidori
      Given I left chidori in random order
      When I quit it and open it again
      Then I see the photos of the folder in another random order
      And the other folders and smart collections have another order too
      But they are shuffled in the way I chose before

    @ui
    Scenario: My photo is still there in the new order
      Given I left chidori in random order with a photo selected, and scrolled away from it
      When I open chidori again
      Then the photo is selected and in view, wherever it is in the new order

    @ui
    Scenario: Nothing was selected
      Given I left chidori in random order without a selected photo, and scrolled far down
      When I open chidori again
      Then I see the new order from its start

    @ui
    Scenario Outline: I choose another order before the first one is there
      Given I left chidori <in one order> without a selected photo, and scrolled far down
      When I open it again, and choose <another order> before I see the photos
      Then I see the folder in the order that I chose, from its start

      Examples:
        | in one order       | another order |
        | in random order    | Filename      |
        | sorted by filename | Random        |

    @ui
    Scenario Outline: The order stays while chidori is open
      Given a folder in random order
      When <something happens>
      Then the seed is the same
      And the folder has the same order when I see it again

      Examples:
        | something happens                                  |
        | I open another folder or a smart collection        |
        | I choose another strategy, and then the one before |
        | I sort by filename, and then choose random order   |
        | I turn Show Photos in Subfolders on, and off again |
        | chidori indexes the folder and finds nothing new   |
        | I close the window and open it again               |

    @ui
    Scenario: A seed that I entered
      Given I entered a seed in the shuffle settings
      When I quit chidori and open it again
      Then photos are shuffled with another seed
      But if I enter mine again, I see the order from before

    @ui
    Scenario: The first folder is shuffled only once
      Given I left chidori in random order
      When I open chidori again
      Then the photos of the folder are read and shuffled once, and don't change their order after that

    @ui
    Scenario: A seed that an earlier version saved
      Given version 0.1.27 saved its seed
      When I open this version
      Then photos are shuffled with a new seed
      And chidori saves none

  Rule: Photos of subfolders can be browsed like the others

    @ui
    Scenario: Seeing the photos of all subfolders
      Given a folder with photos of its own and in subfolders
      When I turn on Show Photos in Subfolders
      Then I see all of them, and I read that subfolders are included
      And I can select them, label them and open them as usual

    @ui
    Scenario: Telling where a photo comes from
      Given the photos of subfolders are shown, in any sort order
      When I select a photo from a subfolder
      Then I read which subfolder it is in

    @ui
    Scenario: Only the subfolders are indexed
      Given a folder that isn't indexed but has indexed subfolders
      When I open it while photos of subfolders are shown
      Then I see the photos of the subfolders
      And I read that the folder isn't indexed itself

    @ui
    Scenario: Returning to a photo in a subfolder
      Given I left chidori with a photo from a subfolder selected
      When I open chidori again
      Then the photo is selected and in view

  Rule: The order only changes when I ask for it

    @ui
    Scenario: Looking around
      Given a folder in random order with a photo selected
      When I scroll, load more photos and thumbnails, or set color labels
      Then all photos keep their places

    @ui
    Scenario: Asking for another order
      Given a folder in random order with a photo selected
      When I reshuffle it or change the shuffle settings
      Then I see another order
      And the photo is still selected if it is still shown

    @ui
    Scenario: Photos appear while they are indexed
      Given a folder in random order
      When chidori indexes the folder, or one below it whose photos are shown
      Then new photos follow at the end, and those already there keep their places
      And they still do once indexing ends or is paused, however often that happens

    @ui
    Scenario: Most photos appear while they are indexed
      Given I opened a folder in random order before most of its photos were indexed
      When indexing ends or is paused
      Then all photos are shuffled again once, so that the new ones aren't only at the end

    @ui
    Scenario: Photos change on the NAS
      Given a folder in random order
      When chidori checks for changes and finds that a photo left and another arrived
      Then the first one disappears and the other one follows at the end
      And all others keep their places

    @ui
    Scenario: The volume is disconnected
      Given a folder in random order
      When the volume is disconnected
      Then I still see all its photos in the same order

  Rule: I don't have to wait for a large folder

    @ui
    Scenario: Shuffling takes a while
      Given a large folder that takes longer than a moment to shuffle
      When I choose another way to shuffle it
      Then I see that it is being shuffled, and can cancel that
      And I can use the order from before until the new one is there

    @ui
    Scenario Outline: VoiceOver says how a slow shuffle ended
      Given VoiceOver said that the photos are being shuffled
      When <it ends>
      Then VoiceOver says only "<message>"

      Examples:
        | it ends                                     | message                |
        | the new order is there                      | New random order       |
        | I cancel it                                 | Shuffling has ended.   |
        | it fails                                    | why, in plain words    |
        | I choose the order that I still see         | Shuffling has ended.   |
        | I choose to sort by capture date instead    | Sorted by capture date |
        | the photos of a folder that I opened appear | Other is open.         |

    @ui
    Scenario: Canceling
      Given a folder that is being reshuffled
      When I cancel that
      Then I see the order from before
      And the other folders have theirs from before too

    @ui
    Scenario: Canceling with the Escape key while a message is shown
      Given a folder that is being reshuffled
      And a message that indexing is done
      When I press Escape
      Then the reshuffle is canceled, and the message stays
      And pressing Escape again dismisses the message

    @ui
    Scenario: Canceling while a folder opens
      Given I opened another folder that takes a while to shuffle
      When I cancel that
      Then I am back in the folder from before

    @ui
    Scenario: The first folder after launch takes a while
      Given I left chidori in a large folder in random order
      When I open chidori again
      Then I can already open another folder instead
      And if I cancel, I see the folder sorted by filename until I quit
      But if I then choose to sort by filename, that is remembered

    @ui
    Scenario: Choosing something else in the meantime
      Given a folder that is being shuffled
      When I open another folder, or choose another sort order or shuffle strategy
      Then I see only what I chose last
      And if I was reshuffling and opened another folder, that one has a new order

    @ui
    Scenario: Photos arrive before the first order is there
      Given a large folder that is being shuffled for the first time
      When chidori indexes more photos in the meantime
      Then the order still appears
      And the new photos follow at the end

    @ui
    Scenario: Labeling photos in the meantime
      Given a folder that is being shuffled or sorted
      When I set a color label
      Then the photo still has it once the new order is there

    @ui
    Scenario: Shuffling fails
      Given a folder in random order
      When another way to shuffle it, or a reshuffle, fails
      Then I read that in plain words
      And I still see the order from before
