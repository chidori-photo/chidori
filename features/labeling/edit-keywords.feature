Feature: Renaming, moving and deleting keywords
  I can correct a keyword's name, put it into another one, and delete keywords that I
  don't need anymore, without going through my photos. All of it can be undone until I
  quit chidori.

  @services
  Scenario: Renaming a keyword
    Given photos with the keyword Rome, which is inside Italy and has Forum inside it
    When I rename Rome to Roma
    Then the same photos have Roma, inside Italy, with Forum inside it

  @services
  Scenario: Changing only the case of a name
    When I rename rome to Rome
    Then it is called Rome

  @services
  Scenario Outline: A name that a keyword can't get
    Given the keywords Rome and Pisa in Italy
    When I rename Pisa to <name>
    Then nothing changes, and I learn why

    Examples:
      | name           |
      | ROME           |
      | Rome, Pisa     |
      | Rome > Pisa    |
      | only spaces    |

  @services
  Scenario: The same name in another place
    Given the keywords Food in Italy and Meals in France
    When I rename Meals to Food
    Then both places have Food

  @services
  Scenario: Moving a keyword
    Given photos with the keywords Japan, and Kyoto in Japan, one of which is missing
    When I move Japan into Travel, which doesn't exist yet, and give it to another photo
    Then the photos from before have the same keywords, which are inside Travel now
    And the other photo has Japan
    And one undo takes all of that back, also Travel
    And redo does it again

  @services
  Scenario: Moving several keywords at once
    When I move several keywords, also one into another that I just moved
    Then all of that is one step to undo

  @services
  Scenario Outline: A place that a keyword can't get
    Given the keywords Kyoto in Japan, and another Japan in Travel
    When I move the first Japan <where>
    Then nothing changes, and no new keyword is left over

    Examples:
      | where                                             |
      | into itself, also if a Japan is already in there  |
      | into Kyoto, or into a new keyword inside Kyoto    |
      | into Travel, where another one has its name       |
      | into Asia, with a new Japan where it was          |
      | into Asia, but one of my photos has moved since   |
      | into Travel and into Asia in one step             |
      | into Asia, by adding it to no photo               |

  @services
  Scenario: Moving a keyword by itself
    Given photos with the keywords Japan, and Kyoto in Japan, one of which is missing
    When I move Japan into Travel without giving it to a photo, and then to the top level
    Then every photo has the same keywords as before
    And each undo takes back one move, and redo does it again

  @services
  Scenario: A smart collection after a keyword was moved
    Given a smart collection of photos with Travel or a keyword inside it, and one of those with Japan
    When I move Japan into Travel
    Then the first one finds the photos with Japan too, and the second one the same as before

  @services
  Scenario Outline: A moved keyword that can't go back
    Given I moved Japan and gave it to a photo
    When <what happened>
    And I undo that
    Then the photo doesn't have Japan anymore
    But Japan stays where it is, and I learn that
    And I can still undo what I did before that

    Examples:
      | what happened                              |
      | another keyword is called Japan there now  |
      | the keyword it was in is inside Japan now  |
      | the keyword it was in is gone              |

  @services
  Scenario: A photo was replaced since I moved a keyword
    Given I moved Japan and gave it to two photos
    When the file of one of them changes and I undo that
    Then Japan is where it was, and the other photo doesn't have it anymore
    And I learn that one photo was left out

  @services
  Scenario: Whatever I move, no photo gains or loses a keyword by it
    When I add, move, rename, delete, undo and redo keywords in any order
    Then every photo has exactly the keywords that I gave it

  @services
  Scenario: I am told what deleting a keyword deletes
    Given Italy with Rome and Pisa inside it, on three photos, one of which is missing and has both
    When I want to delete Italy
    Then I learn that this affects 3 keywords and 3 photos

  @services
  Scenario: Deleting a keyword with those inside it
    Given photos with keywords in Italy and with others
    When I delete Italy
    Then Italy and everything inside it is gone from the list and from all photos
    And the photos keep their other keywords and their labels

  @services
  Scenario: Undoing the deletion of a keyword
    Given I deleted Italy with everything inside it
    When I undo that
    Then every photo has the keywords that it had, missing ones included
    And I can still undo what I did before that

  @services
  Scenario: A photo was replaced since I deleted its keyword
    Given two photos had a keyword that I deleted
    When the file of one of them changes and I undo the deletion
    Then only the other one has the keyword
    And I learn that one photo was left out

  @services
  Scenario: The name of a deleted keyword was given to a new one
    Given I deleted Italy with Rome and Pisa inside it
    And there is another Italy by now, with another Rome inside it
    When I undo the deletion
    Then the photos have their old Rome and Pisa again, inside "Italy 2"
    And I learn that Italy is called "Italy 2" now
    And the other Italy and its photos are as they were
    And I can still undo what I did before that

  @services
  Scenario: The first free number
    Given I deleted Rome
    And there are another Rome and a "Rome 2" in the same place by now
    When I undo the deletion
    Then the keyword is called "Rome 3"

  @services
  Scenario: Undoing and redoing a new name
    Given I renamed Rome to Roma
    When I undo that, and redo it
    Then the keyword is called Rome, and then Roma

  @services
  Scenario: The old name was given to another keyword
    Given I renamed Rome to Roma
    And there is another Rome in the same place by now
    When I undo the new name
    Then the keyword is still called Roma
    And I learn that the name Rome is taken

  @services
  Scenario: Deleting that fails changes nothing
    When deleting a keyword fails halfway
    Then all keywords and photos are as they were
    And there is nothing to undo

  @ui
  Scenario: Renaming a keyword in the Keyword List
    Given Rome in Italy, which a photo has
    When I choose Rename “Rome”… in the context menu of Rome
    Then I can type in a field with its name in the list
    When I type "Roma" and press Return
    Then the list, the photo and the recent keywords show Roma
    And the keyboard is back where it was

  @ui
  Scenario: Renaming a keyword without the mouse
    When I press Shift-Command-K
    Then the panel appears, and I can type in the field above the Keyword List
    When I go to Rome with the arrow keys, and choose Rename “Rome”… in the Keywords menu
    Then I can type in a field with its name
    When I press Escape
    Then nothing has changed, and Rome is highlighted again

  @ui
  Scenario: Renaming, moving and deleting in the Keywords menu
    Then the Keywords menu has three groups: for my photos, for the Keyword List, and Recent Keywords
    And in the second one, Rename Keyword…, Move Keyword… and Delete Keyword… are gray
    When I go to Rome in the Keyword List with the arrow keys
    Then they are called Rename “Rome”…, Move “Rome”… and Delete “Rome”…, and I can choose them
    And only Delete shows a key, and only while a keyword is highlighted
    And each is about the keyword that is highlighted when I choose it, also with Return in the open menu
    When I go back to the photos
    Then all three are gray again

  @ui
  Scenario: Renaming a keyword far down the list
    Given 300 keywords, and I went to one far down with the arrow keys
    When I choose Rename in the Keywords menu, and then press Return or Escape
    Then the keyword is highlighted, in view, and named by VoiceOver
    And the arrow keys go on from there
    But once I click on a photo, no keyword is highlighted

  @ui
  Scenario: Scrolling away while I rename a keyword
    Given I went to a keyword far down the list and typed another name
    When I scroll away from it and press Return
    Then the list shows the keyword at its new place, highlighted
    And the arrow keys go on from there

  @ui
  Scenario: The keyword around the one I rename moves
    Given I typed another name for a keyword in Italy
    When an earlier change gives Italy a name that puts it elsewhere in the list
    Then I can go on typing, and the list stays as it is
    When I press Return
    Then the list shows both keywords at their new place, mine highlighted
    But if I go to the photos instead, it shows Italy at its new place then

  @ui
  Scenario: Return in an unchanged name
    When I press Return without changing the name
    Then I no longer edit it, and nothing is announced

  @ui
  Scenario: Going on before a keyword is renamed
    Given an earlier change is still running
    When I press Return in the name of a keyword, and then type in another field
    Then the keyboard stays in that field once the keyword is renamed

  @ui
  Scenario Outline: A refused name stays in the field
    Given the keywords Rome and Pisa in Italy
    When I rename Pisa to <name>
    Then nothing changes, and I read <reason> below the field
    And the text is still there, also after I clicked on a photo
    And the reason is gone once I type on

    Examples:
      | name        | reason                                                   |
      | ROME        | that another keyword in Italy has this name              |
      | Rome, Pisa  | that a keyword can't contain a comma                     |
      | only spaces | that a keyword needs a name                              |

  @ui
  Scenario: A new name reaches everything that uses the keyword
    Given I filter by Rome, and it is the keyword for Shift-K
    When I rename it to Roma
    Then the filter, the panel and the menu say Roma, and the same photos are in view

  @ui
  Scenario: Undoing a new name in the window
    Given I renamed Rome to Roma
    Then the Edit menu has Undo Rename Keyword
    When I undo that
    Then the list shows Rome
    But if another keyword in Italy is called Rome by now, it stays Roma, and I read why

  @ui
  Scenario: Deleting a keyword in the Keyword List
    Given Rome in Italy, which a photo has
    When I choose Delete “Italy”… in the context menu of Italy
    Then I am asked first, and read that this affects 2 keywords and 1 photo
    When I confirm that
    Then the list, the photo and the recent keywords don't have them anymore
    But if I cancel, nothing changes

  @ui
  Scenario: The question names the place of the keyword
    Given the keywords Food in Italy and Food in France
    When I want to delete Food in Italy
    Then the question is about "Italy > Food"

  @ui
  Scenario: Deleting a keyword without the mouse
    Given I went to a keyword in the Keyword List with the arrow keys
    When I press Command-Delete and confirm the question
    Then the keyword is gone, and the next one is highlighted
    But while no keyword is highlighted, Command-Delete deletes the text that I typed
    And that is so in the field above the list, in the one for adding keywords and in the filter

  @ui
  Scenario: More would be deleted than I was asked about
    Given I am asked whether to delete Italy with 1 keyword inside it
    When another keyword or photo joins Italy before I confirm
    Then nothing is deleted, and I am asked again with the new numbers

  @ui
  Scenario: Only one question at a time
    Given I am asked whether to delete Italy, or that question waits for an earlier change
    When I press Return or want to delete Family too
    Then no photo gets a keyword, the question is still about Italy, and I learn why

  @ui
  Scenario: Deleting a keyword that something uses
    Given I filter by Rome, and it is the keyword for Shift-K
    When I delete Rome or Italy, which it is in
    Then the filter no longer has it, and I see all photos again
    And no keyword is chosen for Shift-K, also if Shift-K had created it
    When I undo that
    Then Rome is the keyword for Shift-K again, but I don't filter by it

  @ui
  Scenario: Undoing a deletion in the window
    Given I deleted Italy with Rome inside it
    Then the Edit menu has Undo Delete Keyword
    When I undo that
    Then the list and the photos have both again
    But if there is another Italy by now, I read that mine is called "Italy 2"

  @ui
  Scenario: Deleting fails
    Given I am asked whether to delete a keyword
    When the catalog can't be changed, or the keyword is gone already
    Then I read that, and the keywords stay as they are
