Feature: Folder sort orders
  Folder contents can be ordered by filename, capture date, date modified or
  date added, or shown in random order, which random-order.feature describes.
  The choice is kept.

  @domain
  Scenario: Each sort order has deterministic tie-breakers
    Given media items with different filenames, capture dates, modification dates and dates added
    When they are sorted by filename, capture date, date modified and date added
    Then each order is deterministic
    And capture date and date added are newest first with missing dates last
    And date modified is newest first too, with no missing dates
    And ties fall back to canonical filename, then the folder's path, then item ID

  @persistence
  Scenario: Sort queries use covering indexes
    When folder IDs are queried in each sort order
    Then the query plan uses the matching folder index without a temporary sort

  @services
  Scenario: Fake and GRDB adapters return the same order for every sort
    Given a folder with items and a child folder with its own items
    When folder IDs and paged contents are requested in each sort order
    Then both adapters return the same deterministic order
    And files with missing capture dates sort last by capture date

  @ui
  Scenario: The app changes sort order, persists it and reshuffles
    Given an open folder with items sorted by filename and a selected item
    When the user chooses random order or reshuffles the folder
    Then the folder snapshot and paged items use the chosen order
    And the selected item stays selected
    And the next app model loads the persisted sort order

  @ui
  Scenario: What I see in another order
    Given I scrolled into a folder
    When I choose another order
    Then my active photo comes into view
    But without one, the grid and the filmstrip stay scrolled as far as they were

  @ui
  Scenario: VoiceOver says the new order
    Given an open folder
    When I choose another sort order, or shuffle the photos again
    Then VoiceOver says how they are sorted now
    But not when I open a folder in the order that I chose before

  Rule: Photos without a capture date can be sorted by when their file last changed

    @domain @persistence @services @ui
    Scenario: Date modified sorts every file by its modification date
      Given photos, videos and other files with different modification dates, some without a capture date
      When I sort the folder by date modified
      Then I see the newest modified files first, whether or not they have a capture date
      And a file's capture date never changes its place in this order
      And ties fall back to canonical filename, then the folder's path, then item ID

    @domain @persistence @services
    Scenario: Sorting by capture date doesn't use file modification dates
      Given photos with and without capture dates and different modification dates
      When I sort them by capture date
      Then they are ordered by capture date only
      And photos without a capture date come last, as before

  Rule: The photos of all subfolders can be sorted together

    @domain @services
    Scenario: Photos of all subfolders are mixed in one order
      Given a folder with photos of its own and in subfolders at several levels
      When I sort it together with its subfolders by filename, capture date, date modified or date added
      Then I see all of them in one order, and not folder by folder
      And photos with the same name, and the same date if I sort by date, are ordered by the path of their folder
      And missing photos are in their places among the others

    @services
    Scenario: A folder on its own is sorted as before
      Given a folder with photos of its own and in subfolders
      When I sort it without its subfolders
      Then I see only its own photos, in the same order as always

    @services
    Scenario: A photo changes while the view is open
      Given a folder sorted by capture date or date modified together with its subfolders
      When chidori checks for changes and finds another capture date or modification date for a photo
      Then the photo moves to where it belongs now
      But if nothing changed, nothing moves

    @services
    Scenario: An older photo is moved into a subfolder
      Given a folder sorted together with its subfolders
      When a photo that chidori has known for long is moved into one of them
      And chidori checks for changes, or indexing ends
      Then I see the photo in its place

    @services
    Scenario: Photos appear while they are indexed
      Given a large folder sorted together with its subfolders
      When chidori indexes photos in one of them
      Then they appear in their places from time to time, less often the longer sorting takes
      And once indexing ends, I see all of them

    @services @persistence
    Scenario: Changing my mind while a large folder is sorted
      Given a large folder that is being sorted together with its subfolders
      When I cancel that, or choose another order
      Then sorting stops at once
      And I see the order from before, or only the one I chose last
