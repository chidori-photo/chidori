Feature: Large photos
  Loupe view shows one photo large. The photo I look at comes first, then its
  neighbors, so that going to the next one takes no time. A slow or missing NAS
  never blocks more than the photo it concerns.

  @services
  Scenario: The photo I ask for comes first
    Given a folder with several photos
    When I show a photo large
    Then that photo is loaded before any other
    And then the next photo is loaded ahead, and then the previous one

  @services
  Scenario Outline: Another photo takes the place of one that is still being loaded
    Given a photo is being loaded <how>
    When a photo with the same size and modification time takes its place, and chidori notices that
    Then it is loaded once more, and I see the new photo without doing anything
    And neither of the two is kept, so it is loaded again the next time it is needed

    Examples:
      | how              |
      | to be shown      |
      | ahead of my view |

  @services
  Scenario: Another photo takes the place of one that still waits to be loaded
    Given a photo waits for its turn to be loaded
    When a photo with the same size and modification time takes its place, and chidori notices that
    Then it is loaded once, and I see the new photo without doing anything
    And it isn't kept, so it is loaded again the next time it is needed

  @services
  Scenario: A third photo takes the place while a photo is loaded once more
    Given another photo took the place of one that was being loaded
    When a third one takes that place while it is loaded once more
    Then it isn't loaded a third time, and what was loaded isn't kept
    And the next time I show it, I see the third photo

  @services
  Scenario: Going to the next photo takes no time
    Given a photo is shown and the next one was loaded ahead
    When I go to the next photo
    Then I see it without another read from the NAS
    And the photo after it is loaded ahead

  @services
  Scenario Outline: Going on drops what I no longer need
    Given <photo> is still being loaded
    When I show a photo somewhere else
    Then I see that photo without waiting for the other one
    And nothing more of the other one is read

    Examples:
      | photo                              |
      | the photo I asked for              |
      | a photo that is being loaded ahead |

  @services @ui
  Scenario Outline: Other neighbors don't hold up the photo I look at
    Given a photo is still being loaded
    When <change>
    Then the photo I look at goes on loading and isn't read again
    And its neighbors are loaded ahead after it

    Examples:
      | change                                                        |
      | chidori learns more about the photos before and after it      |
      | I select other photos too, so that the arrow keys go to those  |

  @ui
  Scenario Outline: The photos that the arrow keys go to are loaded ahead
    Given a photo is shown and its neighbors were loaded ahead
    When <change>
    Then its new neighbors are loaded ahead

    Examples:
      | change                                        |
      | the photos of the folder are in another order |
      | I select another photo too                    |

  @services
  Scenario: Holding an arrow key doesn't pile up reads
    Given the NAS doesn't answer
    When I go through many photos quickly
    Then only a few reads wait for the NAS
    And once it answers, I see the photo I stopped at, and those I passed aren't read

  @services
  Scenario Outline: A photo that can't be shown says why
    Given a photo that <problem>
    When I show it large
    Then I learn that <reason>
    And the next photo I go to is shown

    Examples:
      | problem                                        | reason                        |
      | is gone, while the NAS answers                 | the file is missing           |
      | is gone, while the NAS doesn't answer          | the NAS is disconnected       |
      | takes longer than the time limit, but no other | the file is too slow          |
      | takes too long, while the NAS doesn't answer   | the NAS is disconnected       |
      | I have no permission to read                   | the file can't be read        |
      | is only partly there                           | the file is damaged           |
      | isn't really a photo                           | the format isn't supported    |

  @services
  Scenario: A renamed folder isn't an outage
    Given I renamed a large folder on the NAS, and chidori hasn't noticed yet
    When I show a photo large whose file is gone
    Then I learn that the file is missing, not that the NAS is disconnected

  @services
  Scenario: A video has no large picture
    When I show a video large
    Then I am told to look at its thumbnail instead, and nothing is read
    And a video next to a photo isn't loaded ahead

  @services
  Scenario: Every pixel only when I zoom
    Given a photo is shown as large as the view
    When I zoom to 50% or more
    Then the photo is loaded with all its pixels
    But photos are never loaded ahead that way
    And a photo smaller than the view isn't loaded again

  @services
  Scenario: Large photos use limited memory
    When I look at many photos
    Then only the last few decoded photos are kept, never more than the limit
    And the photo shown and its neighbors stay the longest

  @services @ui
  Scenario: Large photos make room when memory is short
    Given some photos are in memory
    When the Mac runs short of memory
    Then they are freed, and nothing more is loaded ahead until I go on

  @services
  Scenario: A changed photo isn't shown old
    Given I looked at a photo
    When its file is replaced on the NAS and chidori has noticed that
    Then I see the new photo

  @ui
  Scenario: Indexing doesn't hold up large photos
    Given indexing and the folder tree wait for a NAS that doesn't answer them
    When I show a photo large
    Then I see it

  @imaging
  Scenario Outline: Large photos look right
    Given a <format> photo
    When I show it as large as the view
    Then it is upright, sharp, in its own proportions and never enlarged
    And its colors are right, also those only a wide-color display can show

    Examples:
      | format |
      | JPEG   |
      | HEIC   |
      | PNG    |
      | TIFF   |

  @imaging
  Scenario Outline: TIFF photos are shown like others
    Given a TIFF <that>
    When chidori reads its details, makes its thumbnail and shows it large
    Then its size is right, and its date if it has one
    And I see <the photo> with the right colors, both times

    Examples:
      | that                                     | the photo      |
      | with 8 bits per color                    | it             |
      | with 16 bits per color                   | it             |
      | with the colors of print, CMYK           | it             |
      | compressed with LZW                      | it             |
      | that was turned                          | it upright     |
      | with several pages, whatever their sizes | the first page |

  @imaging
  Scenario Outline: A TIFF that can't be shown
    Given a TIFF that <problem>
    When chidori reads its details, makes its thumbnail or shows it large
    Then <what happens>, without using much memory

    Examples:
      | problem                                           | what happens                                     |
      | was cut off, so that its description is missing   | it is an unsupported file                        |
      | has no picture in it                              | it is an unsupported file                        |
      | claims far more pixels than it has data for       | it is an unsupported file                        |
      | claims more pixels than any photo, in a tiny file | it has no thumbnail and is too large to be shown |

  @imaging
  Scenario: HDR photos look right in standard range
    Given an HDR photo
    When I show it large
    Then bright parts still differ from each other instead of all being white

  @imaging
  Scenario Outline: Damaged and dangerous files
    Given a file that <problem>
    When I show it large
    Then it fails as <reason> without using much memory

    Examples:
      | problem                                   | reason      |
      | was cut off while it was copied           | damaged     |
      | is empty                                  | damaged     |
      | is complete, but can't be decoded         | damaged     |
      | contains something else                   | unsupported |
      | is a folder or a symlink                  | unsupported |
      | is tiny but claims billions of pixels     | damaged     |
      | has far more pixels than any iPhone photo | too large   |
      | is larger than any photo                  | too large   |
      | is good, but there is no memory for it    | no memory   |
