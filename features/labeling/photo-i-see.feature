Feature: What I give to a photo goes to the photo that I see
  A file on the NAS can be replaced without chidori noticing it at once. The thumbnail or the
  large photo is then already that of the new file, while the name, the label and everything else
  are still those of the earlier photo. What I give then would go to the wrong one of the two.

  @ui
  Scenario Outline: I see a new photo that chidori doesn't know yet
    Given another photo was saved in a photo's place, and <I see it>
    When I give it a label, a rating or a keyword
    Then neither of the two photos gets anything, and I read at once that the photo has moved or changed
    And the photo that I see stays selected
    When chidori has checked the folder, which it does soon and by itself
    And I give it the same again, without selecting it anew
    Then the new photo has it, and the earlier one doesn't

    Examples:
      | I see it                                               |
      | its thumbnail is the first one that I see in its place |
      | I saw the earlier thumbnail, and now the large photo   |

  @ui
  Scenario Outline: The new photo stays in Loupe view
    Given I look at a new photo in Loupe view that chidori doesn't know yet, and the earlier one has <label>
    When I label it, and chidori checks the folder
    Then Loupe view shows it all the time
    And I can label it as soon as the folder was checked

    Examples:
      | label    |
      | no label |
      | a label  |

  @ui
  Scenario Outline: Only the photo that I see stays selected
    Given I selected a new photo that chidori doesn't know yet
    But <something else happens> before chidori has checked the folder
    Then nothing is selected in this place afterwards, and what I give goes to none of these photos

    Examples:
      | something else happens                                                           |
      | yet another photo is saved in this place                                         |
      | the new photo is deleted                                                         |
      | I scroll on until it is out of view                                              |
      | I look at the earlier photo in Loupe view, and only its thumbnail is the new one |

  @ui
  Scenario: Another selected photo while I look at one in Loupe view
    Given Loupe view is open and I selected several photos
    And the thumbnail of one that isn't shown large is that of a new photo that chidori doesn't know yet
    When I give them a label, a rating or a keyword
    Then none of them gets it, and I read that some have moved or changed
    When chidori has checked the folder, and I give it once more
    Then all of them have it, and also the new photo that I see in the filmstrip

  @ui
  Scenario: I still see the earlier photo
    Given a photo whose thumbnail I see
    When another photo is saved in its place, and I label the one that I see
    Then it has the label at once
    And when chidori notices what happened, that photo is missing and has the label, and the new one has none

  @ui
  Scenario: One of several photos is another one by now
    Given several selected photos, and I see that a new one is in the place of one of them
    When I label them
    Then none of them gets the label, and I read that some have moved or changed

  @ui
  Scenario: The new photo is out of sight by the time I label it
    Given I selected a new photo that chidori doesn't know yet
    When I scroll on until chidori has let go of its thumbnail, and then label it
    Then neither of the two photos gets the label

  @ui
  Scenario: The earlier photo comes back
    Given I see a new photo that chidori doesn't know yet
    When the earlier file is put back, and chidori checks the folder
    Then I see the earlier photo again, and can label it once I have selected it

  @ui
  Scenario: I look at a photo that was deleted
    When I show a photo in Loupe view whose file is gone
    Then it is shown as missing soon after, without another step

  @services @ui
  Scenario: The NAS doesn't say whether it is the same photo
    Given I see the thumbnail of a video, but looking up its file failed right after it was made
    When I label it
    Then it gets no label, and I read that it has moved or changed
    And chidori checks its folder only then
    When the NAS answers, and I select it and label it again
    Then it has the label

  @ui
  Scenario: Yet another photo is saved while chidori checks the folder
    Given chidori has listed the folder and is still reading its photos
    When another photo is saved, and I see it before the check is over
    Then a label for it is refused, and doesn't go to the photo that the check found
    And the next check finds the one that I saw

  @ui
  Scenario: The window is refreshed while it reads the new photo
    Given I see a new photo that chidori doesn't know yet, and it is selected
    When a refresh brings it while the window still reads what was there before
    Then it stays selected, and I can label it

  @ui
  Scenario: The new photo is in another folder than the open one
    Given I see a new photo in a smart collection or in a subfolder
    When chidori checks its folder
    Then the window names that folder, and doesn't say that it checks the open one

  @ui
  Scenario: Many new photos in one folder
    Given I see new photos in a folder that chidori checked for this reason less than a minute ago
    Then chidori doesn't check it again for each of them
    But what I give them still never goes to the photos before them

  @ui
  Scenario: Looking at one photo after the other with very many selected
    Given I selected more than 100,000 photos, and looked at one of them in Loupe view
    When I look at so many others that chidori has let go of its details
    And I go back to it, select only this one, and label it before its details are there
    Then it gets the label, also if it was moved meanwhile
    But if another photo is in its place by then, neither gets it, and I read that it has moved or changed

  @ui
  Scenario Outline: The details of such a photo are read again before I go back to it
    Given I selected more than 100,000 photos, and looked at one of them in Loupe view
    And I went on until chidori let go of its details, and another photo was saved in its place
    When <chidori reads them again>, and I go back, select only the photo shown, and press the key of a label at once
    Then the photo in that place doesn't get the label, because it isn't selected anymore

    Examples:
      | chidori reads them again                   |
      | it is next to the photo in Loupe view      |
      | chidori refreshes the folder after a check |
      | I choose a filter                          |

  @ui
  Scenario: Files are replaced and put back in any order
    Given a folder in which photos are replaced, deleted and put back at any time
    When I look at them in the grid and in Loupe view, scroll, select one, several or too many, give them labels, ratings and keywords, and chidori checks the folder, in any order
    Then each of these is on the photo that I saw last in that place when I gave it
    And all selected photos have it, or none got it and I read why
