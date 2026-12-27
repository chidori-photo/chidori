Feature: What VoiceOver says by itself
  VoiceOver breaks off what it is saying as soon as something new comes. So chidori
  says one thing at a time.

  Rule: VoiceOver says at once what belongs together

    @ui
    Scenario: A filter selects another photo
      Given a photo is selected
      When I filter the folder and the photo doesn't fit
      Then VoiceOver says how many photos the filter shows and which one is selected, in one go

    @ui
    Scenario: A label hides the photo
      Given I filter the folder by a color label, in the grid or in Loupe view
      When I give the selected photo another label
      Then VoiceOver says the label and which photo is selected now, in one go

    @ui
    Scenario: Going through the photos quickly
      When I hold down an arrow key
      Then VoiceOver doesn't list all the photos that I passed

    @ui
    Scenario: Something urgent comes with other news
      When chidori has to tell me about a danger and about other things
      Then VoiceOver says the danger first, in one go with the rest

    @ui
    Scenario Outline: A problem and something that worked
      Given <problem>
      When something else works right after it, such as the label of a folder
      Then VoiceOver says both, in one go

      Examples:
        | problem                                                       |
        | a rating or a keyword was refused or failed                   |
        | a rating or a keyword left out files that chidori can't show  |
        | a smart collection couldn't be opened or saved                |

  Rule: VoiceOver says why something failed each time I try it

    @ui
    Scenario Outline: The same error again
      Given I <try> and it fails
      When I try it again and it fails in the same way
      Then VoiceOver says why both times
      And it doesn't say it again when the window is brought up to date

      Examples:
        | try                                         |
        | choose another sort order                   |
        | index a folder while another one is indexed |

    @ui
    Scenario: The same error without my doing anything
      Given chidori couldn't index a new folder by itself, and I read why
      When it tries again and that fails in the same way
      Then VoiceOver doesn't say why again
      But when I index the folder and that fails too, VoiceOver says why
