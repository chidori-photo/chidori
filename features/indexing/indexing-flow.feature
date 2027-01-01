Feature: Start and control indexing
  After adding the root folder, the user chooses an explicit scope and can
  watch coverage while indexing runs in the background.

  @ui
  Scenario: Index everything starts a background job
    Given a catalog with a root folder and no index job
    When the user chooses Index Everything
    Then a queued job covers the whole root
    And indexing runs off the main thread while the window stays responsive
    And the toolbar says how many folders are done
    And the details show how many of the chosen folders are indexed, and how many are left or not indexed

  @ui
  Scenario: I can see how far indexing is
    Given I chose a group of folders to index
    When indexing runs
    Then the toolbar shows how many of this job's folders are done
    And in the details the number of photos and videos keeps growing, also inside a large folder
    And folders outside the group aren't counted
    But after I resume a job, it says that it counts only the rest

  @ui
  Scenario: I can tell when indexing is done
    Given indexing runs
    When it finishes
    Then a message says so
    And VoiceOver says the same
    And it stays until I dismiss it or index something else

  @domain @services @ui
  Scenario: The message says what is indexed and what is left
    Given I indexed the folder "Travel" of a large library, and paused in between
    When indexing is done
    Then I read that “Travel” and its subfolders are indexed
    And how many folders, photos and videos are in them, not how many since I resumed
    And that is the number of photos and videos beside “Travel” in the sidebar
    And that other folders aren't indexed yet, with a button to choose folders

  @domain @ui
  Scenario Outline: What the message names
    Given I indexed <folders>
    When indexing is done
    Then the message says that <text>

    Examples:
      | folders                                               | text                                                               |
      | one folder without subfolders                         | “Travel” is indexed                                                |
      | two folders with subfolders                           | “Family”, “Travel” and their subfolders are indexed                |
      | three folders with subfolders                         | 3 folders and their subfolders are indexed                         |
      | the last folders that weren't indexed                 | my whole library is indexed                                        |
      | a folder with a subfolder that couldn't be read       | “Travel” and its subfolders are indexed as far as they could be read |
      | a folder that couldn't be read                        | indexing is done, but “Travel” couldn't be read                    |

  @domain @services @persistence @ui
  Scenario Outline: What is left to index
    The root folder can't be chosen, so it never counts as a folder that is left. Until it is
    indexed itself, nobody knows whether photos are directly in it.

    Given I indexed the last folder that I wanted, and <rest>
    When indexing is done
    Then the message <says>
    And its button is <button>
    And the toolbar suggests <suggested>
    And the details don't say anything else

    Examples:
      | rest                                                        | says                                                                  | button           | suggested       |
      | nothing is left, and the root folder is indexed too         | says that my whole library is indexed                                 | only Dismiss     | nothing         |
      | only the root folder itself was never completely indexed    | says that photos directly in “Library”, if any, aren't indexed yet    | Index Remaining… | nothing         |
      | another folder was never completely indexed, or I abandoned it | says that other folders aren't indexed yet                         | Choose Folders…  | Choose Folders… |
      | nobody has looked yet which folders are in the root folder  | says that other folders aren't indexed yet                            | Choose Folders…  | Choose Folders… |
      | the others couldn't be read or may have changed             | says nothing about them                                               | only Dismiss     | nothing         |

  @ui
  Scenario: Index Remaining completes the library
    Given only the root folder itself was never completely indexed
    When I choose Index Remaining
    Then I read that my whole library is indexed, whether photos were directly in it or not

  @ui
  Scenario: Pausing isn't shown as done
    Given indexing runs
    When I pause it
    Then the toolbar says that it is paused, not that it is done

  @ui
  Scenario: The photos keep the window
    Given indexing is idle, running or paused
    When I look at the window
    Then the index status takes no space of its own, only a line in the toolbar
    And the toolbar offers what I can do next, if there is something to do

  @ui
  Scenario: A crash while indexing isn't shown as running
    Given chidori quit unexpectedly while indexing
    When I open it again
    Then the toolbar says that the last run didn't finish
    And it offers to resume

  @ui
  Scenario: Choose folders to index first
    Given a catalog with a root folder on an SMB volume
    When the user chooses one or more subfolders inside the root to index first
    Then those folders and their descendants are queued without indexing the rest
    And the catalog reports partial coverage

  @ui
  Scenario: Indexing what I selected in the folder tree is suggested
    Given I selected folders in the folder tree
    When something in them isn't indexed yet or may have changed
    Then the toolbar suggests to index them
    And choosing folders in a file dialog is in the details
    When everything in them is indexed, but other folders aren't
    Then the toolbar suggests to choose folders
    And checking for changes is in the details
    When the whole library is indexed, except what is directly in the root folder or couldn't be read
    Then the toolbar has no button for the index
    And checking for changes is in the details

  @ui
  Scenario Outline: Only starting or resuming indexing stands out
    Given <moment>
    When I look at the toolbar
    Then <button> is <look>

    Examples:
      | moment                                     | button             | look  |
      | something I selected is left to index      | Index Folder       | blue  |
      | nothing is indexed yet                     | Choose Folders…    | blue  |
      | indexing is paused                         | Resume Indexing    | blue  |
      | what I chose is indexed, but not the rest  | Choose Folders…    | blue  |
      | the whole library is indexed               | nothing            | blue  |
      | indexing runs                              | Pause Indexing     | plain |
      | the volume isn't mounted                   | Connect            | plain |

  @ui
  Scenario: The whole library is never suggested
    Given I just added the root folder, so it is open and selected
    Then the toolbar suggests to choose folders
    And indexing everything is in the details

  @ui
  Scenario: A choice that came too late
    Given I opened a menu or a question about indexing
    And chidori started to check for changes in the meantime
    When I confirm my choice
    Then I'm told that chidori is busy and that I can try again when it's done

  @ui
  Scenario: Choosing folders starts in my library
    Given my root folder is on a mounted volume
    When I choose folders to index
    Then the folder picker opens in my root folder
    And folders outside it can't be chosen

  @ui
  Scenario: The chosen folder that is indexed first opens
    Given nothing is indexed yet
    When I choose two folders to index
    Then the one that is indexed first opens, which is the upper one in the folder tree
    And its photos appear while indexing runs
    But a folder I opened in the meantime stays open

  @ui
  Scenario: Reading the whole library asks first
    Given a catalog with a root folder
    When I choose to index the whole library
    Then I'm told that it can take a day or more, and that I can pause it
    And nothing is indexed until I confirm

  @ui
  Scenario Outline: The details offer what the toolbar has no button for
    When <moment>
    Then the details have <actions> right below the status, each once

    Examples:
      | moment                                    | actions                                                                     |
      | nothing is indexed yet                    | Index Everything…                                                           |
      | indexing runs                             | nothing, or Stop Checking if a check waits                                  |
      | indexing that I started is paused         | Resume Indexing and Abandon Indexing…                                       |
      | chidori checks for changes                | the ways to start indexing, Check for Changes in gray, and Stop Checking    |
      | chidori reads photos                      | the ways to start indexing, Check for Changes, and Stop Reading Photos      |
      | the whole library is indexed              | Choose Folders…, Check for Changes and Reindex Everything…                  |
      | the volume isn't there                    | nothing, or Abandon Indexing… if indexing is paused                         |

  @ui
  Scenario: A paused job can be resumed wherever I read that it is paused
    Given indexing is paused, and the volume is there
    When a message or the details say so, or name Resume Indexing
    Then Resume Indexing is right there
    But while the volume is away, only the text is there

  @ui
  Scenario: A question takes the place of the details
    Given the details are open
    When I choose Abandon Indexing… or Reindex Everything… there
    Then the details close, and the question stays until I answer it

  @ui
  Scenario: Remaining folders can be indexed without redoing indexed folders
    Given some folders are already indexed and others are not indexed or stale
    When the user chooses Index Remaining
    Then only not-indexed and stale folders start indexing
    And already indexed folders are left alone
    And the catalog no longer reports partial coverage when they finish

  @ui
  Scenario: Pausing indexing leaves resumable partial coverage
    Given an index job is running
    When the user pauses indexing
    Then indexing stops, and folders it never reached are shown as not indexed
    And the toolbar offers Resume Indexing, and the details Resume Indexing and Abandon Indexing

  @ui
  Scenario Outline: A folder that couldn't be read says why
    Given indexing finished, but one folder couldn't be read because <reason>
    When I open that folder
    Then I see the reason and what to do about it, not that I should index it
    And the folder list and VoiceOver say that it couldn't be read
    And photos that were indexed earlier are still shown

    Examples:
      | reason                            |
      | I have no permission to open it   |
      | it is damaged                     |
      | the NAS took too long to answer   |

  @ui
  Scenario Outline: One line says what I can do about a folder now
    Given a folder that couldn't be read is open
    When <moment>
    Then I read the reason and <advice> in one message
    And there is no gray Try Again beside it

    Examples:
      | moment                 | advice                                    |
      | indexing runs          | that I can try again once it is done      |
      | indexing is paused     | that I have to finish or abandon it first |
      | the volume isn't there | nothing about trying again                |

  @ui
  Scenario: I can try one folder again
    Given two folders couldn't be read, and I solved the problem of one
    When I open that one and choose Try Again
    Then only that folder and what is inside it are read
    And the other one still says that it couldn't be read

  @ui
  Scenario: I can open a folder from the list of problems
    Given the details list a folder that couldn't be read
    When I double-click it, press Return on it or choose Show Folder
    Then the details close and that folder opens

  @ui
  Scenario: Failed folders are shown and can be retried
    Given indexing finished, but one folder couldn't be read
    Then the details show that folder and the reason
    When I choose Try Failed Folders Again in the Library menu, or Try Again in the details
    Then only that folder is read again
    And once it is indexed, it is no longer among the problems

  @ui
  Scenario: Many bad folders in a row pause indexing
    Given five folders in a row couldn't be read
    Then I see that indexing paused because of them
    And I can resume to continue with the other folders

  @persistence
  Scenario: Browsing doesn't wait for indexing
    Given chidori is saving photos it has just indexed
    When I open a folder
    Then I see its contents at once, as they were last saved

  @ui
  Scenario: Abandoning a paused job
    Given indexing is paused
    When I choose Abandon Indexing and confirm it
    Then what is already indexed stays
    And I can index another folder

  @ui
  Scenario: Paused indexing can't be abandoned while folders are checked
    Given indexing is paused
    When chidori checks folders for changes
    Then Resume Indexing and Abandon Indexing are disabled until it is done

  @ui
  Scenario: An unavailable volume is reported instead of hanging
    Given the root volume is not mounted
    When the user starts indexing
    Then the job is not started
    And a message explains how to connect the volume and try again

  @ui
  Scenario Outline: Every indexing action works from the menu bar
    Given <moment>
    When I open the Library menu
    Then <enabled> can be chosen
    And everything else is disabled, exactly as in the window

    Examples:
      | moment                                      | enabled                                                                     |
      | a folder that isn't indexed is selected     | Index Folder, Choose Folders…, Index Everything…                            |
      | some folders are indexed                    | the same with Index Remaining…, Reindex Everything… and Check for Changes  |
      | indexing runs                               | Pause Indexing                                                              |
      | indexing that I started is paused           | Resume Indexing, Abandon Indexing…                                          |
      | indexing is paused and the volume is gone   | Abandon Indexing… and Connect                                               |
      | a folder couldn't be read                   | also Try Failed Folders Again                                               |
      | chidori checks for changes                  | nothing                                                                     |

  @ui
  Scenario: Shortcuts don't get in each other's way
    Given the menus Library, Photo, Keywords, Edit and View
    Then no two of their items share a keyboard shortcut
