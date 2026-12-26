Feature: Opening a smart collection
  I click a smart collection in the sidebar and see its photos, wherever they are in my
  library. I work with them as in a folder.

  Rule: A smart collection opens like a folder

    @services @ui
    Scenario Outline: Its photos in the order that I chose
      Given a smart collection with photos and videos of several folders, some of them missing
      And I sort by <order>
      When I open it
      Then I see exactly what its rules find, sorted across all folders
      And equal names are in the order of their folders

      Examples:
        | order         |
        | filename      |
        | capture date  |
        | date modified |
        | date added    |

    @services @ui
    Scenario: Random order
      When I open a smart collection in random order, with any shuffle settings
      Then all its photos are there, balanced from the root folder down
      And it has the same order each time, also after I open chidori again
      And a folder with the same photos has another order

    @ui
    Scenario: The window says what is open
      When I open the smart collection "Italy"
      Then its name is the title, and the subtitle has the number of its photos
      And the subtitle says if not everything in my library is indexed
      And the details have the collection folders that it is in
      And the folder tree has no highlight, but is expanded and scrolled as before
      And VoiceOver reads "Italy, Smart collection, open" in the list

    @ui
    Scenario: A smart collection and a folder that chidori could mix up
      Given a folder and a smart collection that have the same number in the catalog
      When I go from one to the other
      Then I see the photos of that one from its start, and none is selected

    @ui
    Scenario: Going back to a folder
      Given a smart collection is open
      When I click a folder
      Then I see its photos, and the smart collection has no highlight

    @ui
    Scenario: A collection folder opens nothing
      When I go to a collection folder
      Then it is highlighted, and the photos stay

    @ui
    Scenario: No photo fits
      When I open a smart collection whose rules find nothing
      Then I read "No photo fits the rules of this collection."

    @ui
    Scenario: One that I just saved
      Given I saved a filter as a smart collection, so it is highlighted but not open
      When I click it, or press Return in the list
      Then it opens

    @ui
    Scenario: One click
      When I click a smart collection
      Then chidori looks for its photos only once

  Rule: Opening takes no longer than it has to

    @services @ui
    Scenario: A slow smart collection
      Given finding its photos takes a while
      When I open it
      Then the photos from before stay for a moment, and then I read that it is opening
      And I can cancel, and am back where I was

    @services @ui
    Scenario: I click something else meanwhile
      Given a smart collection that is still being found
      When I open a folder or another smart collection
      Then the search ends, and only what I chose last opens

  Rule: I read why a smart collection can't be opened

    @ui
    Scenario Outline: What is wrong with it
      Given a smart collection, or one that it uses, with <problem>
      When I open it
      Then what was open stays, with my selection
      And a message names the smart collection and the reason
      And it has a triangle in the sidebar until it can be opened, but not after that
      And all others can be opened

      Examples:
        | problem                                   |
        | rules that name a deleted keyword         |
        | rules that this version of chidori can't read |
        | too many others that it uses              |

    @ui
    Scenario: The catalog can't be read
      When I open a smart collection, and the catalog can't be read
      Then a message says so, and I can try again

    @ui
    Scenario: The folder from before couldn't be read either
      Given I opened a folder that couldn't be read, so I see no photos
      When I open a smart collection, and that fails or I cancel it
      Then that folder is selected in the folder tree again, and chidori tries to open it once more

    @ui
    Scenario: Another order for a smart collection whose keyword was deleted
      Given a smart collection is open, and a keyword that its rules name is deleted
      When I choose another sort order
      Then the photos stay as they are, and a message says why

  Rule: Nothing moves in an open smart collection

    @services @ui
    Scenario: Photos that no longer fit
      Given a smart collection for photos with a red label
      When I give one of them another label, or a check or indexing finds new photos that fit
      Then all photos stay where they are, with my selection
      And I see the new label
      And another click on it changes nothing, but opening it again shows what fits now

    @ui
    Scenario: The library is read again
      Given a smart collection is open
      When the library is refreshed, or folders are being indexed
      Then the smart collection stays open, and no folder opens in its place

  Rule: I can do with its photos what I can do in a folder

    @ui
    Scenario: Labels, keywords and undo
      Given a smart collection is open
      When I label or keyword its photos, also those that I never scrolled to
      Then all of them have that, and undoing takes it back

    @ui
    Scenario: A photo that isn't the one that I selected
      Given I selected all photos of a smart collection without scrolling to them
      When one of its items stands for another photo by now, and I choose a label
      Then none gets it, and a message says why
      And that is also so if I scrolled to that item meanwhile

    @ui
    Scenario: The folder of a photo
      Given a photo of a smart collection is active
      Then the toolbar has its folder, from the root folder on
      And Go to Folder opens that folder with this photo selected

  Rule: What needs a folder is off meanwhile

    @ui
    Scenario: The switch for subfolders
      Given Show Photos in Subfolders is on or off
      When a smart collection is open
      Then the switch is gray, also in the View menu
      And no shuffle settings turn it on
      And folders still have it as it was

    @ui
    Scenario: The filter
      Given the filter bar is shown
      When I open a smart collection
      Then the bar is gone, and I can't choose a filter, also not in the Keyword List or the menu of a keyword
      And the bar is there again in the next folder, without a filter

    @ui
    Scenario: What is about a folder
      Given a smart collection is open
      Then Index Folder, Reveal in Finder and the color label in the Library menu are gray
      And no message is about the state of a folder, and no folder is checked for changes

  Rule: I find the way back

    @ui
    Scenario: Deleting the open smart collection
      Given I opened a smart collection from a folder
      When I delete the smart collection
      Then that folder opens again

    @ui
    Scenario: Opening chidori again
      Given I went from a folder to a smart collection
      When I quit and open chidori again
      Then the folder is open, with my selection and scrolled as I left it
