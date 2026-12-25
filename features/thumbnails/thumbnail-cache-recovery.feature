Feature: Recovering the thumbnail cache
  Every thumbnail can be made again. So nothing about their cache keeps me from my
  library, asks me to repair something, or fills the disk.

  @persistence @ui
  Scenario Outline: chidori opens with a thumbnail index it can't use
    Given the index of the thumbnail cache <problem>
    When I open chidori
    Then my library opens, and my labels and keywords are as before
    And thumbnails appear and are cached in a new index

    Examples:
      | problem                              |
      | is damaged                           |
      | isn't a database                     |
      | is empty or can't be read            |
      | was made by a newer chidori          |
      | has lost some of its tables          |

  @persistence @ui
  Scenario: The index is damaged while chidori runs
    Given chidori is open and the index of the thumbnail cache gets damaged
    When I look at photos I haven't seen before
    Then their thumbnails appear and are cached in a new index
    But if the new index gets damaged too, chidori doesn't replace it again until I reopen it
    And thumbnails still appear
    And the settings say that the cache can't be used

  @filesystem @persistence @ui
  Scenario: The cache folder is deleted while chidori runs
    Given chidori is open and something deletes the whole cache folder
    When I look at photos
    Then their thumbnails appear and are cached in a new index
    But if the folder that held the cache folder is gone too, chidori doesn't make it again for the index

  @filesystem @persistence @ui
  Scenario: Thumbnails from an older index don't fill the disk
    Given the cache holds thumbnails, but its index is gone
    When I open chidori
    Then chidori deletes in the background the old thumbnails that I don't look at
    And the cache stays within its limit
    And if I quit before that is done, it goes on when I open chidori again

  @filesystem
  Scenario: Only chidori's own thumbnails are deleted
    Given the cache folder also holds symbolic links and files that aren't chidori's
    When chidori deletes old thumbnails
    Then the links, the files they lead to and the other files stay

  @filesystem @ui
  Scenario: Something else is in a thumbnail's place
    Given a symbolic link or a folder is where the index expects a thumbnail or its folder
    When chidori removes that thumbnail, because I empty the cache or it is over its limit
    Then the folder, and whatever the link leads to, stay
    And the thumbnail counts as removed, and the others are removed too

  @persistence @ui
  Scenario Outline: The cache can't be used
    Given <problem>
    When I open chidori
    Then my library opens and thumbnails appear, without a cache
    And nothing in the cache folder is deleted
    And the settings say so where the space for thumbnails is, and what I can check
    And they offer neither the space used nor Empty Cache…

    Examples:
      | problem                                       |
      | another program locks the index               |
      | chidori can't write to the cache folder       |
      | the cache folder can't be made                |
      | a link or a folder is in the index's place    |
