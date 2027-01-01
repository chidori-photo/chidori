Feature: The event log
  chidori remembers for half a year what it did and what I changed, so that I can look
  it up later. The log only watches: whatever is wrong with it, my labels are saved and
  my work goes on as without it.

  @services
  Scenario: A change to my photos is in the log
    Given I selected 240 photos of the folder Harbor
    When I give them a red label
    Then the log has one entry: a red label for 240 photos, in Harbor
    And the entry doesn't say which photos they were
    But a label that all of them already had is no entry, and neither is one that couldn't be saved

  @services
  Scenario: Undoing a change is an entry of its own
    Given I gave photos a red label
    When I undo that, and then redo it
    Then the log has an entry for the undo and one for the redo
    And both say which change they are about, how many photos it changed and how many were left out

  @services
  Scenario: I go through a folder and rate photo by photo
    When I rate 30 photos of a folder one after the other, with short pauses
    Then the log has one entry for all of them, with the time from the first to the last
    And a photo that I rated twice counts once
    But after a pause of more than five minutes, a new entry begins
    And so it does in another folder, after an undo, and for labels
    And also after a rating for more than 1,000 photos at once, which is an entry of its own

  @services
  Scenario: I go through photos of many folders
    Given a folder shows the photos of its subfolders in random order
    When I rate photo by photo
    Then the log has one entry for all of them, with the folder that all of them are in or below

  @services
  Scenario: chidori is opened and quit
    When I open chidori and quit it
    Then the log says when, with the version and the catalog number

  @services
  Scenario: The first start of a new version
    Given I opened the log's last start with an older version
    When I open chidori
    Then the entry also says from which version it was updated

  @services
  Scenario: chidori ended without being quit
    Given chidori crashed, or the Mac lost its power
    When I open chidori again
    Then a warning says that it wasn't quit properly, and when the log last heard of it

  @services @ui
  Scenario: An index job is in the log
    Given chidori indexes my library
    When I look into the log
    Then an entry says that it still runs
    And once it is done, the same entry says how many folders and photos it indexed and how long it took

  @services @ui
  Scenario Outline: An index job that doesn't come to its end
    Given chidori indexes my library
    When <trouble>
    Then the job's entry says <entry>, and how far it had come

    Examples:
      | trouble                               | entry                                      |
      | I pause it                            | that it was stopped                        |
      | I choose other folders for a new one  | that it was stopped                        |
      | the NAS disconnects                   | that it failed, and that the NAS went away |
      | several folders in a row can't be read | that it failed, and how many couldn't      |

  @services
  Scenario: A paused job goes on
    Given I paused an index job
    When I resume it days later
    Then a new entry says how the rest went, and that it went on with an earlier job
    And the earlier entry stays as it was

  @services
  Scenario: Some folders of an index job can't be read
    When chidori indexes folders, and one of them can't be read
    Then the entry is a warning that says how many couldn't be read

  @services @persistence
  Scenario: chidori ends while it indexes
    Given chidori crashed, or the Mac lost its power, while chidori indexed
    When I open chidori again
    Then the job's entry says that chidori ended before it was done

  @services @ui
  Scenario Outline: The log doesn't work
    Given the log <trouble>
    When I label photos, undo that and quit chidori
    Then the labels are saved and undone at once and in the same order as without a log
    And chidori quits after a moment at most

    Examples:
      | trouble           |
      | can't be opened   |
      | can't be written  |
      | hangs             |

  @services
  Scenario Outline: An index job while the log doesn't work
    Given the log <trouble>
    When chidori indexes folders
    Then the job does and saves the same as without a log

    Examples:
      | trouble           |
      | can't be opened   |
      | can't be written  |
      | is damaged        |
      | hangs             |

  @services
  Scenario: A backup is in the log
    Given backups go to the NAS and to iCloud Drive
    When chidori backs up the catalog
    Then each place has an entry with the size, how long it took and how long its parts took
    And while it runs, the entry says so and what it does

  @services
  Scenario Outline: A backup that doesn't work
    Given <problem>
    When chidori backs up the catalog
    Then the entry of that place says that it failed and why, as <level>

    Examples:
      | problem                          | level   |
      | the NAS isn't connected          | warning |
      | iCloud Drive is off              | warning |
      | the NAS is full                  | error   |

  @services
  Scenario: The same backup failure again and again
    Given the last backup to a place failed
    When the next one fails the same way within a day
    Then the entry that is there counts one more, with the time of the last one
    But another failure, a backup that worked or more than a day in between begin a new entry

  @services
  Scenario: A backup that is canceled
    When a backup is canceled while it is sent
    Then its entry says that it was stopped

  @services
  Scenario: A backup while the log doesn't work
    Given the log can't be opened or written, is damaged or hangs
    When chidori backs up the catalog
    Then the backups and what the window says about them are the same as without a log

  @services
  Scenario: More happens than the log can save
    Given the log hangs for a while
    When more happens than it can remember until then
    Then warnings and errors are kept before everything else
    And once it goes on, an entry says how many are missing

  @services @persistence
  Scenario: The log is damaged
    Given the file of the log is damaged, at the start or while chidori runs
    When chidori notices that
    Then it begins a new log, and an entry says that the earlier ones are gone
    And nothing else beside it changes, above all not the catalog

  @services @persistence
  Scenario: Old entries go
    When chidori starts, and once a day while it is open
    Then entries whose last time is more than 180 days ago are removed
    And if there are still more than 50,000, the oldest go: first the routine ones, then warnings, errors last

  @services @persistence
  Scenario: An entry of a newer version
    Given a newer version of chidori wrote an entry with a kind, a detail, a state or a level that this one doesn't know
    When this version reads the log
    Then the entry is there, with what it says, and so are all others

  @ui
  Scenario: Each build has a log of its own
    When I use a development build
    Then nothing of that is in the log of my installed chidori
