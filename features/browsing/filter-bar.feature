Feature: Filter the photos in the window
  I narrow the open folder down with a bar above the photos, as in Lightroom Classic. I
  always see that a filter hides photos, and never change a photo that I don't see. Which
  photos fit a filter is in filter.feature.

  Rule: The bar appears and disappears with one key

    @ui
    Scenario Outline: The key of Lightroom Classic
      Given <view> is shown
      When I press \
      Then the filter bar is above the photos
      And the View menu offers to hide it, with the same key
      When I press \ again
      Then the bar is gone

      Examples:
        | view          |
        | the grid      |
        | a large photo |

    @ui
    Scenario: A backslash in a text
      Given I'm typing in a field, in the settings or in the list of keywords
      When I press \
      Then the text gets a backslash
      And the filter bar stays as it is

    @ui
    Scenario: ⌘F in another window
      Given a sheet or the settings have the keyboard
      When I press ⌘F
      Then nothing happens behind them

    @ui
    Scenario: The bar had the keyboard
      Given a button of the bar has the keyboard
      When I hide the bar
      Then the keys act on the photos

    @ui
    Scenario: Room for the photos
      Given the window is as small as it gets, with or without the right panel
      When I show the bar
      Then all of it is in one row, and nothing in it is cut off or covered
      And I still see a full row of photos, also with many messages

  Rule: I choose keywords and color labels

    @ui
    Scenario: Keywords by typing
      Given two keywords named Rome, one in Italy and one in USA
      When I press ⌘F and type "rom"
      Then I can choose between "Italy > Rome" and "USA > Rome" with the arrow keys and Return
      And I can type the next one at once

    @ui
    Scenario: Removing a keyword
      Given I filter by Rome and Family
      When I remove Rome in the bar
      Then I still filter by Family

    @ui
    Scenario: Color labels without seeing their color
      When I look at the color labels in the bar
      Then each has a letter or its name, and always the same place
      And "no label" is one of them
      And those I chose have a frame, and VoiceOver calls them selected

    @ui
    Scenario Outline: Color labels in the View menu
      Given <view> is shown, and the filter bar too
      When I open Filter by Color Label in the View menu
      Then it has the same labels as the bar, in the same order, and "no label"
      When I choose red and "no label" there, and purple in the bar
      Then all three have a check mark in the menu, and a frame in the bar
      When I press purple in the bar again, and choose red in the menu again
      Then I filter only by "no label"
      When I press Clear Filter
      Then no label has a check mark

      Examples:
        | view          |
        | the grid      |
        | a large photo |

    @ui
    Scenario: A color label from the menu while the bar is hidden
      Given the filter bar is hidden, and I filter by Family
      When I choose red in Filter by Color Label
      Then I read that I filter by Family and red, and the bar stays hidden

    @ui
    Scenario: Color labels without an open folder
      Given no folder is open
      Then neither the menu nor the bar lets me choose a color label

    @ui
    Scenario Outline: Ratings in the bar and in the View menu
      Given <view> is shown, and the filter bar too
      Then Rating in the bar and Filter by Rating in the menu have the same choices: any rating,
        one to five stars or more, no rating, rejected and not rejected
      When I choose one
      Then I see only the photos that fit it, and it has the check mark in place of the one before
      And the bar shows it with a frame, in words or with a symbol, and VoiceOver says it
      And nothing else in the bar moves
      When I press Clear Filter
      Then any rating is chosen again

      Examples:
        | view          |
        | the grid      |
        | a large photo |

    @ui
    Scenario: A rating from the menu while the bar is hidden
      Given the filter bar is hidden
      When I choose "3 stars or more" in Filter by Rating
      Then I read that I filter by 3 stars or more, and the bar stays hidden

  Rule: An active filter is always visible

    @ui
    Scenario Outline: How many photos are left
      Given a folder with 200 photos, 67 of them red
      And <view> is shown, and the filter bar is <bar>
      When I filter by red
      Then I see "67 of 200 photos" and what I filter by
      When I press Clear Filter
      Then I read what I filtered by until all photos are there

      Examples:
        | view          | bar    |
        | the grid      | shown  |
        | the grid      | hidden |
        | a large photo | shown  |
        | a large photo | hidden |

    @ui
    Scenario: Some folders aren't indexed
      Given a folder of the view isn't completely indexed
      When I filter
      Then chidori says once that photos may be lacking

    @ui
    Scenario: No photo fits
      When I filter by a label that no photo has
      Then chidori says that none fits, and offers to clear the filter
      When I clear it
      Then the photos are back, and the keys act on them

    @ui
    Scenario: The photos couldn't be found
      Given the catalog can't be read
      When I filter by red
      Then the photos and the filter stay as they were
      And chidori says so and offers to try again

    @ui
    Scenario: The photos couldn't be found again after a label
      Given I filter by "no label", and the catalog can't be read
      When I label a photo
      Then it stays in view
      And chidori says that some photos may not fit the filter, and offers to try again
      When the photos are found again
      Then the message is gone

  Rule: Everything follows the photos I see

    @ui
    Scenario: Keys and Select All
      Given I filter by red
      Then the arrow keys, Home and End go only to red photos
      And ⌘A selects only those, and a label goes only to them

    @ui
    Scenario: A random order, and another one
      Given a folder in random order
      When I filter it, and then clear the filter
      Then the order is the same as before
      When I sort the filtered folder in another way
      Then the photos I see are in that order, and so are all of them once I clear the filter

    @ui
    Scenario: I stay where I was
      When I filter, or clear the filter
      Then the active photo is still in view if it fits
      And without a selection I see the same part of the folder
      But what I select or where I scroll meanwhile stays

  Rule: Photos that the filter hides aren't selected

    Nobody would see what a change does to them.

    @ui
    Scenario: Some of the selected photos fit
      Given several photos are selected
      When a filter hides some of them
      Then only the others are selected
      And if the active one is hidden, the next selected one becomes active

    @domain @ui
    Scenario: None of the selected photos fits
      Given a photo is selected
      When a filter hides it
      Then the next photo that fits is selected, or else the last one before it
      But if nothing was selected, nothing is

    @ui
    Scenario: The photo has left the folder
      Given I filter by red, and a red photo is selected
      When that photo turns out to be in another folder now
      Then nothing is selected

  Rule: The view follows my changes

    @ui
    Scenario Outline: Labeling one photo after another
      Given I filter by "no label", and <view> is shown
      When I give the active photo a label
      Then it disappears, and the next one is active
      And after the last one, the one before it is

      Examples:
        | view          |
        | the grid      |
        | a large photo |

    @ui
    Scenario Outline: Rating one photo after another
      Given I filter by "no rating", and <view> is shown
      When I press X, with or without Shift
      Then the photo disappears, and the next one is active, and none is skipped
      When I undo that
      Then the photo is back in its place

      Examples:
        | view          |
        | the grid      |
        | a large photo |

    @ui
    Scenario: Rejected photos until I filter
      Given I rejected a photo
      Then it stays where it is
      When I filter by "not rejected"
      Then it is gone, and it comes back once I clear the filter

    @ui
    Scenario: Rating very quickly
      Given I filter by "no rating", and the photo I just rejected is still in view
      When I press 3
      Then no photo gets it, and I read that the change before wasn't finished

    @ui
    Scenario: The grid doesn't jump
      Given I filter by "no label", and scrolled down
      When the photo I label disappears
      Then the photos before it stay where they are

    @ui
    Scenario: Labeling very quickly
      Given the photo I just labeled is still in view
      When I choose another label
      Then it doesn't go to that photo
      And the same is true after a changed keyword or a refused label

    @ui
    Scenario: Undo and redo
      Given I filter by "no label", and a photo disappeared because I labeled it
      When I undo that
      Then it is back in its place
      When I redo it
      Then it disappears again

    @ui
    Scenario: A change that the filter ignores
      Given I filter by Rome in a very large view
      When I label a photo
      Then I can label the next one at once, without a search

    @ui
    Scenario: Several photos in a large view
      Given several photos are selected, and one of them is shown large
      When I label it and it disappears
      Then the next selected one is shown

    @ui
    Scenario: Keywords
      Given I filter by Rome
      When a photo in view loses Rome and a hidden one gets it
      Then the first disappears and the other one is back in its place

  Rule: I never see the photos of another filter or folder

    @ui
    Scenario: Another folder
      Given I filter by red
      When I open another folder
      Then I see all its photos, as in Lightroom Classic
      And also all photos of the first one when I go back
      But if the other folder can't be opened, the filter stays

    @ui
    Scenario: Something else is chosen meanwhile
      Given chidori is still looking for red photos
      When I choose another filter, folder or sort order
      Then the red photos never appear

    @ui
    Scenario: Photos are being indexed
      Given chidori is looking for photos in a large view
      When new photos arrive again and again
      Then the search goes on, and is repeated once with the new photos
      And the same is true after I chose another sort order

    @ui
    Scenario: A check recognizes a photo
      Given I filter by red, and a red photo is selected
      When a check finds out that another item stands for it now
      Then that one is selected
