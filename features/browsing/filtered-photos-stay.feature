Feature: Photos stay in a filtered folder until I update it
  I work through a filtered folder without a photo disappearing under my cursor, and correct a
  wrong label on the photo that I still see. chidori says when photos no longer fit, and I
  decide when they go. It is the same as in a smart collection (open-a-smart-collection.feature).

  Rule: My changes move no photo

    @ui
    Scenario Outline: A photo that no longer fits stays
      Given I filter by <filter> in any sort order, with or without subfolders
      When I <change> the selected photos
      Then all photos stay where they are, with my selection and the scroll position
      And the photo shows its new label, rating or keywords, and I can change them again

      Examples:
        | filter      | change           |
        | "no label"  | label            |
        | "no rating" | reject           |
        | Rome        | remove Rome from |

    @ui
    Scenario Outline: Nothing waits for the filter
      Given a filter in a very large view, which chidori is still searching
      When I <change> three photos one after another, as quickly as I like, with or without Shift
      Then exactly these three have it, and I read nothing about an earlier change

      Examples:
        | change                 |
        | label                  |
        | rate                   |
        | take a keyword from    |

    @ui
    Scenario: A change that is refused
      Given a selected photo of a filtered folder has moved or changed, and I don't see that yet
      When I press two keys right after each other
      Then neither changes a photo, and I read why
      And I can change photos again once the window shows them as they are now

    @ui
    Scenario: What counts as in view
      Given a photo in view no longer fits the filter
      Then the arrow keys, Select All, the filmstrip and Loupe view have it like the others
      And it counts in "12 of 240 photos" in the filter bar and below the title
      And what I do with all selected photos also happens to it

    @ui
    Scenario: Undo and redo
      Given I filter by "no label", and labeled a photo
      When I undo that
      Then all photos fit again, and nothing has moved
      Given I labeled a photo and chose Update Photos, so it is gone
      When I undo the label
      Then I read what was undone, and that 1 new photo fits
      And the photo is back in its place once I choose Update Photos

    @ui
    Scenario: A keyword is renamed, moved or deleted
      Given I filter by Rome
      When I rename Rome or move it into another keyword
      Then the same photos fit
      When I move Forum into Rome
      Then no photo comes, and Update Photos says how many new ones fit
      When I delete Rome
      Then the filter no longer has it, and I see what fits the rest of the filter

  Rule: I decide when photos go

    @services @ui
    Scenario Outline: Update tells what it would do
      Given a filtered folder whose photos all fit, <view>
      Then Update Photos is gray, beside the number of photos and in the View menu
      When some no longer fit, and others do
      Then a moment later Update Photos can be chosen, and nothing in the bar moves
      And its tooltip says "3 photos no longer fit, 12 new ones do", and VoiceOver says it once

      Examples:
        | view                               |
        | in the grid                        |
        | in Loupe view                      |
        | with the filter bar hidden         |

    @ui
    Scenario: Updating
      When I choose Update Photos
      Then those that no longer fit are gone, the others that fit are in their places, and it is gray
      And the photos in view stay where they are, and so does one that I label meanwhile
      And if the photos around my active photo go, it stays where it is in the grid and in the filmstrip, also in random order and in Loupe view
      And if none of the selected photos is left, the next one is selected, or else the last one before it
      And that one takes the place of the active photo that is gone, if that was in view
      And Loupe view shows that one, or I am back in the grid if no photo is left
      And VoiceOver says "Showing what fits now, 12 photos"

    @ui
    Scenario: Two keys during an update
      Given I chose Update Photos, and chidori is still working on it
      When I press a key for a photo, and another one once the next photo has taken its place
      Then the first key is for the photo that was active then, and the second one for the next photo

    @ui
    Scenario Outline: What I ask for shows what is true now
      Given photos in view no longer fit
      When I <ask>
      Then I see exactly the photos that fit, and Update Photos is gray

      Examples:
        | ask                                       |
        | choose another filter, or clear it        |
        | choose another sort order, or reshuffle   |
        | turn Show Photos in Subfolders on or off  |

    @ui
    Scenario Outline: The same order again
      Given photos in view no longer fit
      When I <choose>, and then go back to what I still see
      Then those photos stay, and Update Photos can be chosen

      Examples:
        | choose                    |
        | open another folder       |
        | choose another sort order |

    @ui
    Scenario: A filter right after a change
      Given a rating is still being saved
      When I filter by "no rating"
      Then the photo that I rated is gone as soon as its rating is saved
      But not if I changed other photos since, because those stay

  Rule: Indexing and checks bring and take only what is new or gone

    @domain @ui
    Scenario: New photos
      Given a photo in view no longer fits the filter
      When indexing or a check finds new photos
      Then those that fit come, as in a folder without a filter, and new photos above are announced by the button
      And no other photo comes or goes, except those that left the folder
      And VoiceOver doesn't say again how many no longer fit

    @ui
    Scenario: A photo that a check recognizes
      Given a photo that I see is in another place now
      When a check finds out that another item stands for it
      Then that one is in view and selected, whether it fits or not
      But if the photo is in its place again before I see that, nothing takes its place, also after an update

  Rule: chidori looks in the background

    @ui
    Scenario: Labeling quickly
      When I label photos one after another
      Then chidori only looks for what fits after I have paused for a second
      And not at all if the filter doesn't ask about what I changed

    @services @ui
    Scenario: What fits can't be found
      Given the catalog can't be read
      When I label a photo of a filtered folder
      Then all photos stay, and a message says that some may not fit, but not again after each label
      When I choose Try Again
      Then chidori looks again, and still no photo goes
      And I read the message again if that fails too, and VoiceOver says each time what came of it
      But after an update that failed, Try Again updates the photos

    @ui
    Scenario: What I asked for failed
      Given I chose Update Photos, and the catalog couldn't be read
      Then the photos stay, and so does the message, also after indexing or a check
      But once all photos fit again, the message is gone

    @ui
    Scenario Outline: Another order that failed
      Given photos in view no longer fit the filter
      When I <ask>, and the catalog can't be read
      Then I still see the photos from before, and a message says so
      When indexing or a check finds something, and the catalog can be read again
      Then I see exactly the photos that fit, in the new order, and the message is gone

      Examples:
        | ask                                       |
        | choose another sort order, or reshuffle   |
        | turn Show Photos in Subfolders on or off  |

    @ui
    Scenario: A new photo while my filters fail
      Given a filter is on, and chidori is looking for the photos of another one
      When a new photo that fits the first filter arrives, and I choose a third one, which fails
      Then I see the photos of the first filter, with the new one
      But if they can't be found either, chidori doesn't look again until something else is found or chosen
      And if a check gave a photo in view a label meanwhile, Update Photos says that it no longer fits

    @ui
    Scenario: Any order of changes, undo, updates and checks
      When I label, rate, add keywords, undo, redo, update, sort, filter and select in any order
      And photos come and go meanwhile, also while chidori is still searching or saving, or when a search fails
      And other photos are saved in the place of some
      Then only new photos that fit come by themselves, and only those that left the folder go
      And Update Photos can be chosen exactly when it would change something
      And what I change reaches only the photos that I saw when I selected them, or that were there when chidori selected them for me
