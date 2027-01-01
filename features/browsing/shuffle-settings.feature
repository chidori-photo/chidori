Feature: Shuffle settings
  I choose how photos are shuffled, and chidori remembers it. The settings show what
  each strategy does and only the options it has. grid-toolbar.feature describes the
  menu, which has the strategies and what they balance.

  Rule: I only see what applies to the chosen strategy

    @ui
    Scenario Outline: Each strategy shows its own options
      Given I opened the shuffle settings
      When I choose the strategy <strategy>
      Then I read what I will see with it
      And the options I can set are <options>

      Examples:
        | strategy     | options                              |
        | Uniform      | none                                 |
        | Stratified   | grouping and limit on runs           |
        | Weighted     | grouping, strength and limit on runs |
        | Distributed  | grouping and limit on runs           |
        | Hierarchical | limit on runs                        |

    @ui
    Scenario: What a strategy doesn't change
      Given photos are balanced by folder
      When I read what Distributed does
      Then it says that large folders show up most, as Uniform does

    @ui
    Scenario: What the ends of the strength mean
      Given photos are balanced by folder
      When I look at the strength of Weighted
      Then its ends say "Large folders more often" and "All equally often"
      And I read that 0% is like Uniform, and 100% nearly like Stratified

    @ui
    Scenario Outline: What a top-level folder is
      Given <what> is open
      When I choose to balance by top-level folder in the shuffle settings
      Then I read that each folder directly in <where> is a group

      Examples:
        | what               | where           |
        | a folder           | the open one    |
        | a smart collection | the root folder |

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
    Scenario: The first strategy with groups
      Given I never chose what is balanced
      When I choose the strategy Stratified, Weighted or Distributed
      Then it is balanced by folder

    @ui
    Scenario Outline: What I chose last is still there after another strategy
      Given photos are shuffled weighted by kind, with a strength of 30% and at most 3 in a row
      When I choose <another strategy>, and later Weighted again
      Then it has the same grouping, strength and limit as before
      And also if I quit chidori in between

      Examples:
        | another strategy |
        | Uniform          |
        | Hierarchical     |

    @ui
    Scenario: The menu and the settings remember the same
      Given I chose Uniform after balancing by kind
      When I open the shuffle settings and choose Stratified there
      Then it is balanced by kind, as when I choose it in the menu

    @ui
    Scenario: A limit on runs promises no more than it can hold
      Given a strategy that can limit how many photos of one group come in a row
      When I turn the limit on
      Then I read that small groups can come up less often at first if one is much larger than the others
      And that the limit can also have no effect then

  Rule: Balancing folders needs the photos of subfolders

    @ui
    Scenario: Balancing folders while only one folder is shown
      Given Show Photos in Subfolders is off
      When I choose to balance by folder, or the strategy Hierarchical
      Then I read that applying this also turns on Show Photos in Subfolders
      But nothing changes before I apply it

    @ui
    Scenario: The settings start from what I chose last
      Given I just chose Weighted in the shuffle menu, and its photos aren't there yet
      When I open the shuffle settings
      Then they say Weighted, balanced as the menu will do it

    @ui
    Scenario Outline: Nothing to say about subfolders
      Given Show Photos in Subfolders is <state>
      When I choose <settings>
      Then I read nothing about turning on Show Photos in Subfolders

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
    Scenario: How long a seed counts
      When I open the shuffle settings
      Then I read that the seed counts until I quit chidori
      And that I can copy it and enter it again later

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
      And the seed stays until I quit chidori, unless I changed that too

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

  Rule: Settings that can't be read do no harm

    @ui
    Scenario: The saved settings are damaged or from a newer version
      Given saved shuffle settings that this version of chidori can't read
      When I open chidori
      Then photos are shuffled without balancing
      And what was saved stays until I apply other settings

    @ui
    Scenario Outline: Settings of versions up to 0.1.27
      Given shuffle settings that version <version> saved, also some that came from a preset
      When I open this version
      Then photos are shuffled in the same way as before
      And another strategy balances what these settings balanced
      But the presets are gone

      Examples:
        | version |
        | 0.1.3   |
        | 0.1.27  |

    @ui
    Scenario: What I chose last can't be read
      Given chidori can read the shuffle settings, but not what I chose before for other strategies
      When I open chidori
      Then photos are shuffled in the same way as before
      And another strategy balances what these settings balance, or folders if that is nothing
