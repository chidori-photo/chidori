Feature: Thumbnail cells
  The grid and the filmstrip show photos as plain rectangles. Everything that
  chidori says about a photo is above or below it in the same cell, and stands back
  behind the photos.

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
    And the label's colored dot is at the right below the photo, next to the label's name

  @ui
  Scenario: The label's name can be read at the smallest size
    Given photos with a color label
    When I make the thumbnails as small as possible
    Then I can read the whole name of each label

  @ui
  Scenario: Rating, label and state are larger in the grid than in the filmstrip
    Given photos with a rating, a color label or a state
    When I look at the line below them
    Then its text has 11 points in the grid at every size, and 10 in the filmstrip

  @ui
  Scenario: Stars give way to the name of the label
    Given photos with one to five stars and each color label
    When I make the thumbnails as small as possible
    Then I can read the whole name of each label
    And where the stars have no room beside it, a star with their number is there, as in the filmstrip
    When I make the thumbnails larger
    Then each photo has as many stars as before

  @ui
  Scenario: What gives way to a state
    Given photos with every rating and color label, some of them missing, unavailable or unsupported
    When I make the thumbnails smaller
    Then this gives way below a photo, in this order, until its line fits:
      | several stars become a star with their number, and "Rejected" its symbol alone |
      | the spaces get narrower                                                        |
      | the name of the label gets shorter, but its first letter stays                 |
      | the state is cut off                                                           |
    And nothing gives way as long as there is room for it

  @ui
  Scenario: I can always read that a photo is missing
    Given a missing photo with any rating, and any label with or without a name of my own
    When I look at it in the grid at any size
    Then I read "Missing" in full below it

  @ui
  Scenario: The whole name of a label that got shorter
    Given a missing photo with five stars and the purple label, in the grid with the smallest thumbnails
    When I hold the mouse still over the label below it
    Then the tooltip says "Purple label"
    And VoiceOver says that too

  @ui
  Scenario: Labels and states are easy to read
    Given photos with a color label, and one that is missing
    When I look at them in light or dark mode, with or without increased contrast
    Then the text below them has a contrast of at least 4.5 to 1

  @ui
  Scenario: Cells never change their size
    Given photos with short and long names, in several scripts, with and without a label
    When they load, or turn out to be missing, unsupported or unavailable
    Then every cell keeps its size, and its name and label stay in the same place

  @ui
  Scenario: Symbols are quieter than photos
    Given items that are missing, unsupported or unavailable, or that I have waited for longer than a second
    When I look at them in light or dark mode, with or without increased contrast
    Then each shows a small symbol in the middle of its cell
    And I can still make out the symbol

  @ui
  Scenario: I can tell a thumbnail that failed from one that is loading
    Given a photo and a video that I have waited for longer than a second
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
    Then the cells behind them change too

  @ui
  Scenario: The selected photo doesn't look like one with the blue label
    Given a photo with the blue label and a photo without a label
    When I select the photo without a label
    Then only the selected photo has an outline
    And only the photo with the blue label has a blue dot

  @ui
  Scenario: VoiceOver reads a photo once
    Given photos with and without a color label, in the grid and in the filmstrip
    When I go through them with VoiceOver
    Then I hear each once, with its name, kind, state and color label
    And I don't hear the thumbnail or the texts below it again
    And the same goes for a photo whose details are still loading or can't be read
