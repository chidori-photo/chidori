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
