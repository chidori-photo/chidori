Feature: Names that differ only by case or Unicode form
  The NAS can hold two names that differ only by case, such as "Trip" and
  "trip", or in how an accented letter is stored. The Mac treats them as one
  name and opens the same folder or file for both. chidori uses one of them,
  carries on, and shows me the pair so that I can fix it on the NAS.

  @services
  Scenario Outline: Two names for one folder or file don't stop indexing
    Given a folder on the NAS shows both <first> and <second>
    When I index everything, or the folder is checked for changes
    Then I see one of them, with its photos listed once
    And every other folder is indexed too
    And I see that the other name exists as well

    Examples:
      | first            | second                                |
      | "Trip"           | "trip", each with its own subfolders  |
      | "IMG.jpg"        | "img.jpg"                             |
      | "Straße.jpg"     | "Strasse.jpg"                         |
      | "ﬁle.jpg"        | "file.jpg"                            |
      | "Café.jpg"       | the same name stored in another form  |

  @domain
  Scenario: The name I know stays the same
    Given the NAS shows "TRIP", "Trip" and "trip" in one folder
    When none of them is in my library yet
    Then the first in byte order is used, however the NAS sorts them
    But when my library already has one of them, that one stays

  @services
  Scenario: A pair that I fixed on the NAS is no longer shown
    Given I see that "Trip" also exists as "trip"
    When I rename or remove one of them on the NAS
    And the folder above them is indexed or checked for changes again
    Then the pair is no longer shown

  @persistence
  Scenario: Changing only the case of a folder's name keeps everything in it
    Given a folder with 1,000 photos in subfolders at several levels
    And color labels on folders and photos, and photos that are missing
    When I change only the case of the folder's name on the NAS
    And the folder above it is indexed or checked for changes
    Then I see the new name everywhere
    And every label, date added and random position stays
    And a folder whose name only starts the same isn't changed

  @services
  Scenario Outline: Changing only the case of a file's name keeps the photo
    Given a photo with a color label
    When I change only the case or Unicode form of its name on the NAS <and>
    And its folder is indexed or checked for changes
    Then I see the new name, and the label, date added and random position stay
    And I see <details>

    Examples:
      | and                    | details                |
      | and nothing else       | the details I saw before |
      | and also edit the file | the file's new details |

  @services
  Scenario: Indexing and checking for changes give the same result
    Given two copies of a library with the same new names on the NAS
    When one is indexed again and the other is checked for changes
    Then both show the same names and pairs

  @ui
  Scenario: Pairs are shown next to the folders that couldn't be read
    Given a folder and a photo that each exist in two spellings
    When I look at the index coverage
    Then I see how many names exist twice
    And each pair names both spellings, and says so when they look the same
    And I read that some files may not be reachable from this Mac
    And VoiceOver and the keyboard can reach every pair

  @ui
  Scenario: A folder I have open gets its new name
    Given I have a folder open
    When the case of its name is changed on the NAS and noticed
    Then I see the new name, and its photos stay where they are
