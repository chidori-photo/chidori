Feature: Shuffle settings and presets
  I choose how photos are shuffled in one place, and chidori remembers it. The
  settings show what each strategy does and only the options it has. Ones I use
  often can be saved as a preset with a name.

  Rule: I only see what applies to the chosen strategy

    @ui
    Scenario Outline: Each strategy shows its own options
      Given I opened the shuffle settings
      When I choose the strategy <strategy>
      Then I read in one line what it does
      And the options I can set are <options>

      Examples:
        | strategy     | options                              |
        | Uniform      | none                                 |
        | Stratified   | grouping and limit on runs           |
        | Weighted     | grouping, strength and limit on runs |
        | Distributed  | grouping and limit on runs           |
        | Hierarchical | limit on runs                        |

    @ui
    Scenario: Another strategy keeps the options it shares
      Given the settings say weighted by capture year, with at most 3 in a row
      When I choose the strategy Distributed
      Then it is still balanced by capture year, with at most 3 in a row

    @ui
    Scenario: Trying a strategy with fewer options loses nothing
      Given the settings say weighted by capture year, with at most 3 in a row
      When I choose the strategy Uniform and then Weighted again
      Then the grouping, strength and limit are as before

    @ui
    Scenario: A limit on runs promises no more than it can hold
      Given a strategy that can limit how many photos of one group come in a row
      When I turn the limit on
      Then I read that it can have no effect if one group is much larger than the others

  Rule: Balancing folders needs the photos of subfolders

    @ui
    Scenario: Balancing folders while only one folder is shown
      Given Show Photos in Subfolders is off
      When I choose to balance by folder, or the strategy Hierarchical
      Then I read that applying this also turns on Show Photos in Subfolders
      But nothing changes before I apply it

    @ui
    Scenario Outline: Nothing to say about subfolders
      Given Show Photos in Subfolders is <state>
      When I choose <settings>
      Then I read nothing about subfolders

      Examples:
        | state | settings                    |
        | on    | to balance by folder        |
        | off   | to balance by capture year  |
        | off   | the strategy Uniform        |

  Rule: I can see and choose the seed

    @ui
    Scenario Outline: Typing a seed
      Given I opened the shuffle settings
      When I enter "<text>" as the seed
      Then the seed is <result>

      Examples:
        | text                 | result               |
        | 0                    | 0                    |
        | 18446744073709551615 | 18446744073709551615 |
        | 18446744073709551616 | refused              |
        | -1                   | refused              |
        | 1.5                  | refused              |
        | twelve               | refused              |
        |                      | refused              |

    @ui
    Scenario: A seed that can't be used
      Given I am entering a seed
      When I type something else than a whole number
      Then I read which numbers are possible, and VoiceOver says so
      And I can't use it, but the seed from before is still there if I cancel

    @ui
    Scenario: Asking for a new seed
      Given I opened the shuffle settings
      When I ask for a new seed
      Then I see another number, which I can copy
      And photos are shuffled with it only once I apply the settings

    @ui
    Scenario: The seed counts for every folder
      Given I applied a seed in the shuffle settings of one folder
      When I open another folder in random order
      Then its photos are shuffled with that seed
      And the shuffle settings show the same number there

    @ui
    Scenario: Opening the settings during a reshuffle
      Given a large folder that chidori is still reshuffling
      When I open the shuffle settings
      Then I see the new seed, and applying the settings as they are goes on with it
      But if I cancel the reshuffle first, they show the seed from before

    @ui
    Scenario: A reshuffle begins or fails while the settings are open
      Given I opened the shuffle settings
      When a reshuffle begins, or one that was running fails
      And I apply the settings
      Then photos are shuffled with the seed that the settings show

    @ui
    Scenario: Applying the settings as they are after a reshuffle began
      Given a folder in random order, and I opened the shuffle settings
      When a reshuffle begins, and I apply the settings without a change
      Then the reshuffle is given up, and the photos stay in place
      And VoiceOver doesn't say that there is a new order

  Rule: Nothing changes until I apply it

    @ui
    Scenario: Applying the settings
      Given I changed the shuffle settings
      When I apply them
      Then photos are shuffled that way, also after a restart
      And the seed stays unless I changed that too

    @ui
    Scenario: Applying without a change
      Given a folder in random order
      And I opened the shuffle settings and changed nothing
      When I apply them
      Then the settings close, and the photos stay in place

    @ui
    Scenario: Going back to the settings in use
      Given I changed the shuffle settings and the seed
      When I reset them
      Then I see the settings and the seed that are in use

    @ui
    Scenario: Changing my mind
      Given I changed the shuffle settings
      When I cancel
      Then photos are shuffled as before

  Rule: Presets save settings under a name

    @ui
    Scenario: Presets that come with chidori
      Given I have saved no presets
      When I open the list of presets
      Then I see Uniform, Balanced Folders, Balanced Capture Years and Hierarchical Folders
      And I can't rename or delete them

    @ui
    Scenario: Using a preset
      Given I opened the shuffle settings
      When I choose a preset
      Then I see its strategy and options, and can change them
      And the seed stays

    @ui
    Scenario: Saving a preset
      Given shuffle settings I want to use again
      When I save them as "Trips"
      Then "Trips" is the chosen preset, and in the list also after a restart
      And changing the settings later doesn't change the preset

    @ui
    Scenario Outline: Names that can't be used
      Given I have a preset named "Trips"
      When I save another one as "<name>"
      Then it isn't saved, and I read why

      Examples:
        | name    |
        |         |
        | trips   |
        | uniform |
        | custom  |

    @ui
    Scenario: A preset that already has the name Custom
      Given I saved a preset named "Custom" with an earlier version
      When I open the list of presets
      Then it is still there, with the same settings

    @ui
    Scenario: Renaming a preset
      Given I have a preset named "trips"
      When I rename it to "Trips"
      Then it has the new name and the same settings

    @ui
    Scenario: Deleting a preset
      Given I have a preset named "Trips"
      When I delete it
      Then chidori asks first
      And afterwards the other presets are still there, and the settings stay as they are

  Rule: Settings that can't be read do no harm

    @ui
    Scenario: The saved settings are damaged or from a newer version
      Given saved shuffle settings that this version of chidori can't read
      When I open chidori
      Then photos are shuffled without balancing
      And what was saved stays until I apply other settings

    @ui
    Scenario: Settings and presets of versions up to 0.1.3
      Given shuffle settings and presets that version 0.1.3 saved with a choice of subfolders
      When I open this version
      Then I have the same settings and presets, without that choice

    @ui
    Scenario: There is no saved seed, or it can't be read
      Given I open a version of chidori that finds no seed it can read
      When I open a folder in random order
      Then its photos are shuffled with a new random seed
      And that seed is still the same after a restart
      And my shuffle settings and presets are as before

    @ui
    Scenario: One preset can't be read
      Given several presets, of which this version of chidori can't read one
      When I open the list of presets
      Then I see all others
