Feature: Thumbnail cells
  The grid and the filmstrip show photos as plain rectangles. Everything that
  chidori says about a photo is below it, and stands back behind the photos.

  @ui
  Scenario: Photos are plain rectangles
    Given a folder with a square photo
    When I look at it in the grid or in the filmstrip
    Then I see it up to its corners

  @ui
  Scenario: A color label never covers the photo
    Given landscape, portrait and square photos with a color label
    When I look at them at the smallest and the largest size, and in the filmstrip
    Then nothing of the label is on the photo
    And the label's colored dot is below the photo, next to the label's name

  @ui
  Scenario: The label's name can be read at the smallest size
    Given a labeled photo that is missing, and a labeled file that is unsupported
    When I make the thumbnails as small as possible
    Then I can read the whole name of each label
    And the state follows the name, and is cut off first if it is too long

  @ui
  Scenario: Labels and states are easy to read
    Given photos with a color label, and one that is missing
    When I look at them in light or dark mode, with or without increased contrast
    Then the text below their names has a contrast of at least 4.5 to 1

  @ui
  Scenario: Cells never change their size
    Given photos with short and long names, in several scripts, with and without a label
    When they load, or turn out to be missing, unsupported or unavailable
    Then every cell keeps its size, and its name and label stay in the same place

  @ui
  Scenario: Symbols are quieter than photos
    Given items that are loading, missing, unsupported or unavailable
    When I look at them in light or dark mode, with or without increased contrast
    Then each shows a small symbol in the middle of a neutral square
    And I can still make out the symbol

  @ui
  Scenario: I can tell a thumbnail that failed from one that is loading
    Given a photo and a video whose thumbnails are loading
    When I look at them in the grid or in the filmstrip
    Then each has the symbol of its kind
    When their thumbnails turn out to be unavailable
    Then both have the same symbol, which is neither of those
    And a photo whose details can't be read has it too
    And a missing photo has another one, which nothing else has

  @ui
  Scenario: Cells follow a change between light and dark
    Given the grid shows photos and symbols
    When macOS changes between light and dark
    Then the squares behind them change too

  @ui
  Scenario: The selected photo doesn't look like one with the blue label
    Given a photo with the blue label and a photo without a label
    When I select the photo without a label
    Then only the selected photo has a blue outline
    And only the photo with the blue label has a blue dot

  @ui
  Scenario: VoiceOver reads a photo once
    Given photos with and without a color label, in the grid and in the filmstrip
    When I go through them with VoiceOver
    Then I hear each once, with its name, kind, state and color label
    And I don't hear the thumbnail or the texts below it again
    And the same goes for a photo whose details are still loading or can't be read
