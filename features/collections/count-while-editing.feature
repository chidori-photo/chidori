Feature: How many photos fit while I edit rules
  I see what my rules find before I save them, and never a number that is about other rules.

  Rule: The sheet says how many photos fit

    @domain @services @ui
    Scenario: A number for the rules in the sheet
      When I open the editor, or change a rule in it
      Then I read how many photos and videos fit, as many as the smart collection will have
      And missing ones count too, and with files of other kinds among them it says "files"
      And nothing is saved for it

    @ui
    Scenario: Not everything is indexed
      Given some folders aren't completely indexed
      Then "Not everything is indexed" stands beside the number

    @services @ui
    Scenario: None
      When no photo fits the rules
      Then I read "No photos or videos fit"

  Rule: It never gets in my way

    @ui
    Scenario: While I type
      When I change the rules again within half a second
      Then only the last ones are counted
      And the name and the place change nothing

    @persistence @ui
    Scenario: A change while photos are being counted
      Given a library in which counting takes seconds
      When I change a rule meanwhile
      Then the search for the rules from before ends at once, and only then the next one begins

    @ui
    Scenario: Closing the sheet
      When I save or cancel while photos are being counted
      Then the search ends, and nothing is counted any more

    @domain
    Scenario: Rules that differ only in letter case are the same rules
      Given a smart collection with the path rule "Winter"
      And the same rules with "winter"
      When the editor asks whether the rules changed
      Then it says they are the same rules

  Rule: I never read a wrong number

    @ui
    Scenario: While photos are being counted
      Then the number from before stays, with "Counting…" beside it
      And before the first one there is only "Counting…"

    @ui
    Scenario: A value is missing
      When I haven't chosen a keyword for a rule yet
      Then no number is there, and I read what is missing

    @services @ui
    Scenario Outline: Nobody knows the number
      Given <problem>
      Then I read "Couldn't count the photos", with the reason if chidori knows it, and no number
      And the next change counts again

      Examples:
        | problem                                                      |
        | the catalog can't be read                                    |
        | a smart collection that the rules use names a deleted keyword |
        | the rules use too many smart collections                     |

    @ui
    Scenario: Photos change behind the sheet
      Given chidori is indexing, or labels or keywords from before are still being saved
      Then photos are counted again, with long pauses, and "Counting…" is there until then

  Rule: VoiceOver says it

    @ui
    Scenario: After my change
      When I changed a rule and the number is there
      Then VoiceOver says it once
      But not when I open the sheet or when photos change behind it
