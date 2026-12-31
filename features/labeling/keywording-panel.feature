Feature: The Keywording panel
  A panel on the right shows the keywords of what I selected, and I add and remove
  them there, as in Lightroom Classic. It is about the whole selection, in the grid and in
  Loupe view.

  Rule: The panel shows the keywords of the selection

    @ui
    Scenario: Showing and hiding the panel
      When I press F8, choose it in the View menu or click its button in the window's toolbar
      Then the panel appears beside the photos, or goes away
      And the photos I was looking at stay in view
      And pressing F8 twice quickly shows and hides it
      And while it is hidden, the keywords of the selection aren't read
      And it is as I left it when I open chidori again

    @ui
    Scenario: The panel has room of its own
      Given the window is as small as it can get
      When I show the panel
      Then I still see a full row of photos, and nothing ends outside the window

    @ui
    Scenario: The keyboard stays with the photos
      Given the panel has the keyboard
      When I hide it
      Then the keys act on the photos

    @ui
    Scenario: The keywords of one photo
      Given a photo with the keywords Rome in Italy, and Family
      When I select it
      Then I read "Family" and "Italy > Rome"
      And Italy isn't shown as a keyword of its own

    @ui
    Scenario: The keywords of several photos
      Given three selected photos, all with Family and one with Rome
      Then one line says that these are the keywords of 3 photos and videos
      And beside Rome I read "1 of 3", but beside Family nothing, because all have it
      And VoiceOver says for each on how many it is
      But with a single photo there is neither the line nor a number

    @ui
    Scenario: I can tell the three kinds of keywords apart without reading
      Given two photos with some keywords, and some that I used last
      When I type a part of a name
      Then what I am offered lies on an area of its own below the field, in another tone
      And only the keywords that the photos have are bold
      And headings, texts and names begin at the same left edge
      And no line of a long place begins with the ">" between two names
      And nothing is blue, except the row that Return acts on

    @ui
    Scenario: The answers to a question look like something to click
      Given I am asked which keyword I mean
      Then each answer has a shape of its own, which the question doesn't have
      And the shape changes while the pointer is on it

    @ui
    Scenario: Loupe view is about all selected photos too
      Given several selected photos
      When I open Loupe view
      Then the panel says of how many photos the keywords are, and shows those of all of them
      When I go to the next selected photo
      Then it stays as it is
      When I click one photo in the filmstrip
      Then it shows the keywords of that one

    @ui
    Scenario: Moving on quickly
      When I go through photos faster than their keywords are read
      Then the panel never shows the keywords of another photo than the selected one

    @ui
    Scenario: The photos were read again
      Given the keywords of the selected photo are being read
      When the folder is read again and the photo has another keyword by then
      Then the panel shows that one, whichever read ends last

    @ui
    Scenario: Nothing is selected
      When no photo is selected
      Then the panel says so

    @ui
    Scenario: The keywords can't be read
      Given the catalog can't be read at the moment
      When I select a photo
      Then the panel says so instead of showing no keywords
      And I can try again

    @ui
    Scenario: Opening and closing a section
      When I press the triangle of a section
      Then it opens or closes, and the photos stay where they are
      And that is also so if a message about a keyword is above them

  Rule: I add keywords by typing

    @ui
    Scenario: Adding a keyword without the mouse
      Given I selected photos, and the panel is hidden
      When I press Command-K
      Then the panel appears, and I can type in the field for adding keywords
      When I type "rome" and press Return
      Then all of the selected photos have Rome, and the panel shows it
      And the field is empty and ready for the next keyword
      When I press Escape
      Then the keyboard is back with the photos

    @ui
    Scenario: Suggestions
      Given the keywords Rome in Italy, and Romance
      When I type "rom"
      Then I am offered both, each with the keywords it is in
      And VoiceOver reads the one I go to with the arrow keys
      When I choose one with the arrow keys and press Return
      Then the photos get that one

    @ui
    Scenario: What all of the photos have isn't offered
      Given two selected photos, both with Family and one with Rome in Italy
      When I type "fam"
      Then Family isn't offered
      When I type "Family"
      Then I read that all of them already have it, and VoiceOver says so
      When I type "rom"
      Then Rome is offered, because one of them lacks it
      But when I choose the keyword for Shift-K, Family is offered too

    @ui
    Scenario: The suggestion I went to isn't offered for other photos
      Given I typed "fam" and went to Family with the arrow keys
      When I select photos that all have Family
      Then I read that all of them already have it
      And Return adds nothing, "fam" stays in the field, and VoiceOver says why
      When I type on or use the arrow keys, Return is about the text or the new suggestion
      But if Family is deleted or renamed meanwhile, Return adds nothing either, and I learn why

    @ui
    Scenario: The panel doesn't claim what it hasn't read again
      Given all of my photos have Family, and I take it away
      When I type "Family" before the panel has read the keywords again
      Then I don't read that all of them already have it
      And the boxes in the Keyword List stay as they are meanwhile

    @ui
    Scenario: Rows that can't be used are pale
      Given chidori is still changing photos, and the next change has to wait
      Then the recent keywords, the keyword for Shift-K and the plus and minus buttons are pale

    @ui
    Scenario: Several keywords at once
      When I type "Italy > Pisa, Family" and press Return
      Then the photos have Pisa inside Italy, and Family

    @ui
    Scenario: I see which keywords are new
      Given the keyword Rome in Italy
      When I type "Spain > Madrid, rom"
      Then I read that Madrid in Spain, and rom would be new
      When I type "Rome"
      Then nothing would be new, and a new Rome at the top is one of the suggestions

    @ui
    Scenario: A name that exists in several places
      Given the keywords Food in Italy and Food in France
      When I type "Food > Pizza, Food" and press Return
      Then I am asked about both names together
      And I pick a keyword for each, with the arrow keys and Return or with the mouse
      And nothing changes until I picked the last one
      But if I press Escape, the text is still in the field
      And if I select other photos, the question is gone, but not if I open Loupe view
      And I read which text wasn't added

    @ui
    Scenario: A refresh ends a question
      Given I am asked which Food I mean, for two photos
      When one of them leaves the folder, and chidori deselects it
      Then the question is gone, and I read that Food wasn't added
      And the message doesn't say that I did something

    @ui
    Scenario: Going on before a question is answered
      Given a keyword needs a question, about its name or because I take it away from many photos
      When I add another one meanwhile
      Then the question that I see stays as it is
      And I read what wasn't added

    @ui
    Scenario: Typing on before a keyword is saved
      When I type "Rome", press Return, type "Family" and press Return as fast as I can
      Then the photos have Rome and Family, and there is no new keyword "RomeFamily"
      But if Rome is refused, it is in the field again if that is still empty
      And I read that Rome wasn't added, also if I type over it there
      And if Family is refused too, the message names both
      But if Family is added, the message doesn't say that nothing was

    @ui
    Scenario: Pressing Return more than once
      Given I typed "ro" and chose Rome in Italy
      When I press Return twice, or again after chidori refused it
      Then the photos have Rome in Italy
      And there is no new keyword "ro"

    @ui
    Scenario: Text that can't be a keyword
      When I type "Italy >" and press Return
      Then I read below the field what is missing
      And the text is still there and nothing changed

    @ui
    Scenario: Keys belong to the text while I type
      When I type a word with G, E, Z, a slash or a digit in the field
      Then they are in the word, and the window stays as it is

    @ui
    Scenario: Command-K belongs to the window with the photos
      When I press Command-K while another text field of the window has the keyboard
      Then I can type in the field for adding keywords
      But in a sheet or another window, Command-K does nothing

    @ui
    Scenario: Many photos
      Given I selected 100 photos or more, or some that I never scrolled to
      When I add a keyword
      Then all of them get it, and I am asked nothing
      And a message says first how many photos got it, and then how many of them weren't in view
      And I read that also if the panel shows the keywords, but not for a few photos that I all see
      And the message stays when I open another folder or refresh the library, until I change something, press Undo or dismiss it
      But with more than 100,000, I read that these are too many, and nothing changes
      And all of this is the same in Loupe view, also while the details of the photo shown are still loading

    @ui
    Scenario: Undo in the message
      Given I added a keyword, and a message says to how many photos
      When I press Undo in the message, also with VoiceOver
      Then the photos lose what they just got, as with Command-Z, and the message is gone
      But the button is gone as soon as I change something else, and never takes back another change
      And if another change was waiting when I pressed it, nothing is undone, and I read why
      But if Command-Z undid the same change right before, I only read what that did

    @ui
    Scenario: The number of keywords in the message
      Given one of the selected photos has Boats already
      When I add Boats and Sea
      Then the message says that the photos got up to 2 keywords

    @ui
    Scenario: Going on after I added a keyword to many photos
      Given I selected 100 photos or more and pressed Return
      When other photos are selected before the keyword is saved
      Then the ones that were selected before get it, and the others don't

    @ui
    Scenario: Adding keywords while a filter is on
      Given I filter by photos with Rome, and one of them is selected
      When I add another keyword and at once a second one
      Then the photo gets both, without waiting for the filter
      But while the photos of a refused change are read again, the next keyword waits in the field, and I read that
      And what I type next replaces it
      And if I answer a question meanwhile, I read the same, and can answer it again

    @ui
    Scenario: Undoing a keyword
      Given I added a keyword to several photos, also to some that I never scrolled to
      When I press Command-Z
      Then those that got it lose it, those that had it before keep it, and the panel shows that
      But if I press Command-Z right after a keyword that is refused or that I am asked about
      Then the change before it stays

  Rule: A path whose name exists elsewhere already

    @ui
    Scenario: Moving a keyword instead of creating a second one
      Given Rome in Italy with Forum inside it, which other photos have
      When I type "Travel > Rome" and press Return
      Then I read that Rome already exists in Italy
      And I can move it into the new keyword Travel, or create a second one
      And I read how many keywords inside it and how many photos would go with it
      And nothing changes until I pick one, not even if I press Return again
      When I pick moving it
      Then the selected photos have Rome, and it is inside Travel with Forum and its other photos
      And the Edit menu has Undo Move Keyword, which takes all of that back

    @ui
    Scenario: Creating a second keyword
      Given I am asked whether to move Rome into Travel
      When I pick creating a second one
      Then the selected photos have that one, and the other photos keep Rome in Italy
      And from then on, "Travel > Rome" asks nothing

    @ui
    Scenario: The name exists in several other places
      Given the keywords Rome, and Rome in Italy
      When I type "Italy > Lazio > Rome" and press Return
      Then I can move either of them, each shown with its place, or create another one

    @ui
    Scenario: A keyword can't go into itself
      Given Rome in Italy
      When I type "Rome > Italy" and press Return
      Then I read why Italy can't be moved there, and can only create a second one

    @ui
    Scenario: Several parts of a text
      When I type "Travel > Rome, Travel > Family, Boats, Rome" and press Return
      Then I am asked about Rome and Family together
      And about the last part once it isn't clear anymore which Rome it means
      And nothing changes before I answered all of that
      And all of it is one step to undo

    @ui
    Scenario Outline: One answer changes what the next question is about
      Given Rome in Italy
      When I type "<text>", press Return and pick moving the first one
      Then the next question names <place>
      And it only says how many photos go with a keyword if the first answer didn't change that

      Examples:
        | text                          | place                         |
        | Travel > Rome, Travel > Italy | Italy, without a number       |
        | Life > Italy, Boats > Rome    | Rome in its new place in Life |

    @ui
    Scenario: The name exists in very many places
      Given thirteen keywords called Day, one of them at the top
      When I type "Travel > Day" and press Return
      Then I am offered eight of them, also the one at the top
      And I read that there are 5 more, and that I can type the full path of one
      And only for those eight are photos counted

    @ui
    Scenario: Answering without the mouse
      Given I am asked whether to move Rome into Travel
      Then the arrow keys go through the answers, VoiceOver reads each, and Return picks it
      But if I press Escape, the question and any message about it are gone, and the text is still in the field
      And if I select other photos, the question is gone and nothing has changed

    @ui
    Scenario Outline: The keywords change before I answer
      Given I am asked whether to move Rome into Travel
      When <change>
      And I pick an answer
      Then nothing changes, and I am asked again
      But if I already type something else, I only read that the keywords changed

      Examples:
        | change                                     |
        | another photo gets Rome                    |
        | Rome is in another place by now            |
        | the keyword that it is in has another name |
        | Travel exists by now                       |
        | there is a third Rome                      |

    @ui
    Scenario: There is nothing left to ask
      Given I am asked whether to move Rome into Travel
      When Rome is deleted, and I pick moving it
      Then nothing changes, I read why, and the text is in the field again
      And that is also so if a text means another keyword by the time of the change

    @ui
    Scenario: Many photos
      Given I selected many photos, and picked moving Rome into Travel
      Then the message about them also says that Rome was moved, after the number
      And if a keyword with a name that I typed comes back right before the change, I am asked about that first

    @ui
    Scenario: Everything that uses the keyword follows
      Given I filter by Rome, it is the keyword for Shift-K, and it is open in the Keyword List
      When I move it into Travel, or undo that
      Then the filter shows the same photos and names Rome with its new place
      And so do the panel, the recent keywords and the keyword for Shift-K
      And in the Keyword List it is in its new place, still open, and its box has the same state

    @ui
    Scenario: A moved keyword can't go back
      Given I moved Rome out of Italy, and there is another Rome in Italy by now
      When I undo that
      Then the photos lose what they got, Rome stays in Travel, and I read why

    @ui
    Scenario: Choosing the keyword for Shift-K moves nothing
      When I choose "Travel > Rome" for Shift-K
      Then I am asked whether I mean the one in Italy or a new one
      And no keyword is moved or created by that

    @ui
    Scenario: Thousands of keywords
      Given 8,000 keywords
      Then neither typing a path nor going through the answers reads them from the catalog again

  Rule: I remove keywords from the selection

    @ui
    Scenario: Removing a keyword from the selection
      Given three selected photos, two of them with Family
      When I press the minus button of Family
      Then none of them has Family, and VoiceOver says from how many it was removed
      And the keyword itself still exists

    @ui
    Scenario: Giving a keyword to those that lack it
      Given three selected photos, one of them with Rome
      When I press the plus button of Rome
      Then all three have Rome
      And the button is gone, because no photo lacks it

    @ui
    Scenario Outline: Other photos are selected while I press a button
      Given a selected photo
      When I press the mouse button on <button>
      And another photo is selected before I let go
      Then no photo changes, and I read that the selection changed
      And that is also so if the button is gone, off or somewhere else by then, or if I leave it and come back
      But if I let go beside the button and the same photo is selected, nothing happens
      And the next press is about the photos that are selected then

      Examples:
        | button                                |
        | a suggestion                          |
        | the plus or minus button of a keyword |
        | a recent keyword                      |
        | the keyword for Shift-K               |

    @ui
    Scenario: Other photos are selected while the Keywords menu is open
      When I choose a recent keyword, the one for Shift-K or Add Keywords of Active Photo
      Then no photo changes, and I read why
      But a key of the menu is always about the photos that are selected when I press it

    @ui
    Scenario: Removing a keyword without the mouse
      Given the empty field for adding keywords has the keyboard
      When I go to a keyword of the selection with the arrow keys and press Delete
      Then the photos no longer have it
      And pressing Delete again removes nothing until I choose another one
      And if other photos are selected meanwhile, Delete removes nothing either
      But if I press Return instead, all of the photos have it

    @ui
    Scenario: Removing from many photos
      Given I selected 100 photos or more, or some that I never scrolled to
      When I remove a keyword
      Then I am asked first, with the number of photos
      And if other photos are selected before I confirm, nothing changes, and I read why

    @ui
    Scenario: Removing from a photo that isn't the one I selected
      Given one of the selected photos was replaced by another photo since
      When I remove a keyword
      Then every photo keeps its keywords, and I read which one wasn't removed and why

    @ui
    Scenario: Removing the keyword that I filter by
      Given I filter by photos with Rome, and one of them is selected
      When I remove Rome from it
      Then the photo stays selected in its place until I choose Update Photos
      And then the next one is selected

  Rule: Files that chidori can't show get no keywords

    @ui
    Scenario: Adding a keyword to photos and other files
      Given I selected two photos and an unsupported file
      Then one line says that these are the keywords of 2 photos and videos, and that the other file can't get any
      When I add a keyword
      Then the photos have it, and a message says that 1 file was left out and why
      And the keyword has no number beside it and no plus button, because all of the photos have it
      And if I selected many, the message has both numbers

    @ui
    Scenario: Only files that chidori can't show are selected
      Given I selected only an unsupported file
      Then the field, the recent keywords, the keyword for Shift-K and the plus buttons are off
      And each of them says in the same words why
      When I press Command-K, Option-1 or Shift-K
      Then I read or hear the same, and nothing changes
      But I can still choose another keyword for Shift-K
      When I select a photo
      Then all of it is on again

    @ui
    Scenario: The field goes off while I type
      Given I typed a part of a name, and the field has the keyboard
      When chidori finds out that it can't show the selected file
      Then the field is off, and the keys act on the photos

    @ui
    Scenario: A photo that can't be shown anymore
      Given I see a photo, but chidori couldn't decode it since
      When I add a keyword
      Then it doesn't get it, and I read why
      And the text is in the field again

    @ui
    Scenario: A file that can be shown by now
      Given I see that a file can't get keywords, but chidori could decode it since
      When I press Option-1 or Shift-K, with the panel shown or hidden
      Then the file has the keyword, because the catalog decides and not what I see
      And I am asked nothing, however many files I selected
      When I press Command-K instead
      Then the field is on once chidori has looked at the file again

    @ui
    Scenario: Removing a keyword from such a file
      Given an unsupported file with a keyword from when it was a photo
      When I select it alone or together with photos that don't have the keyword
      Then I see the keyword, and can remove it with its minus button
      And beside photos that don't have it, I read and hear that only other files have it
      And the message about it and undo call it a file, and not a photo or video

  Rule: The nine keywords that I used last have keys

    @ui
    Scenario: Adding one of them with a key
      Given I added Rome and then Family to a photo
      When I select another photo
      Then the panel and the Keywords menu list Family as 1 and Rome as 2, up to nine
      When I press Option-2
      Then the selected photo has Rome
      And the numbers stay the same, also when I select other photos
      And they are still there when I open chidori again

    @ui
    Scenario: The same keys for one photo after another
      Given five keywords have a number
      When I press Option-2 and Option-5 on each of ten photos in a row, or Shift-K
      Then no number ever changes in the panel, in the menu or for VoiceOver

    @ui
    Scenario: A keyword that I type or tick
      Given some keywords have a number
      When I type a keyword or tick it in the Keyword List
      Then the numbers stay in place until I select other photos
      And then it is number 1, also if it had another number before

    @ui
    Scenario: They have a section of their own
      Given I added some keywords
      Then the recent ones are between Keywording and the Keyword List, and VoiceOver finds them by their heading
      When I close their section
      Then only the heading is left, and Keywording has their room
      And the section is as I left it when I open chidori again
      But if there are none yet, the section says when there will be some

    @ui
    Scenario Outline: The keys work whatever I see of the panel
      Given <what> is closed or hidden
      When I press Option-1 or Shift-K
      Then the selected photos get the keyword

      Examples:
        | what                        |
        | the section Recent Keywords |
        | the section Keywording      |
        | every section               |
        | the right panel             |

    @ui
    Scenario: I see which of them the photos already have
      Given Boats and Family have a number, and I selected two photos
      When both have Boats, and one has Family
      Then Boats has a check mark, and Family has none
      And VoiceOver says that Boats is on all of them
      And I can still read Boats, and it keeps its number and its place
      But while chidori doesn't know what the photos have, there is no check mark

    @ui
    Scenario: A keyword that is gone
      Given nine keywords have a number
      When I add a new one and undo that
      Then the nine from before have a number again, and the new one has none

    @ui
    Scenario: Changing keywords while the panel is hidden
      Given the right panel is hidden, or its Keywording section is closed
      When I press Option-1
      Then a message says which keyword was added and to how many photos
      And it goes away with the next change, or when I dismiss it or show the panel
      But if it is about many photos, or about some that weren't in view, it stays when I show the panel
      But selecting a photo leaves it there
      And if no photo is selected, a message says so

    @ui
    Scenario: Option and a number belong to the text while I type
      Given the field for adding keywords has the keyboard
      When I press Option-1
      Then its character is in the text, and no photo gets a keyword

  Rule: One chosen keyword has a key of its own

    @ui
    Scenario: Giving one keyword to many photos in turn
      Given I pressed Option-Shift-Command-K, typed "rome" and pressed Return
      Then the panel shows Rome as the keyword for Shift-K, and no photo has changed
      And the keyboard is back with the photos
      When I press Shift-K
      Then all of the selected photos have Rome
      When I press Shift-K again
      Then none of them has it
      And it is still chosen when I open chidori again

    @ui
    Scenario: Choosing a keyword that doesn't exist yet
      When I choose "Boats" for Shift-K
      Then I read that it would be new
      When I press Shift-K
      Then it exists, and the selected photos have it
      When I undo that
      Then it is gone, but still chosen, and Shift-K creates it again

    @ui
    Scenario: The name of the new keyword exists somewhere else by now
      Given I chose the new "Travel > Boats" for Shift-K, and there is a Boats at the top since then
      When I press Shift-K
      Then no photo and no keyword changes, and I read why
      And I am asked whether I mean the one at the top or a new one
      And Shift-K uses my answer from then on, without asking again
      And that is also so if it comes right before the change

    @ui
    Scenario: No keyword is chosen
      Then the panel has nothing about Shift-K, but the Keywords menu has "Choose Keyword for Shift-K…"
      When I press Shift-K
      Then I read how to choose one
      When I choose that item, whichever sections are closed, and also if the panel is hidden
      Then I can type in the field in the panel
      And once I have chosen one, the panel shows it, with a button to choose another
      But if the chosen keyword is gone, the panel has nothing about Shift-K again

    @ui
    Scenario: Shift-K while I filter by its keyword
      Given I filter by photos with Rome, and Rome is chosen for Shift-K
      When I press Shift-K
      Then the selected photo loses Rome and stays, until I choose Update Photos
      And if I press it again, the photo has Rome again

    @ui
    Scenario: Shift-K fails
      Given I added a keyword, and the catalog can't be read at the moment
      When I press Shift-K and then Command-Z
      Then I read that it failed, and the keyword from before stays

    @ui
    Scenario: Shift-K belongs to the text while I type
      When I press Shift-K in the field for adding keywords
      Then the letter is in the text, and no photo changes

  Rule: A keyword only goes to the photos that I selected, as they were then

    @ui
    Scenario: I go on quickly
      When I press Return and select other photos at once
      Then the photos that were selected before get the keyword, and the others don't

    @ui
    Scenario: In Loupe view all selected photos get the keyword
      Given several selected photos
      When I add a keyword in Loupe view
      Then all of them have it, and no other photo

    @ui
    Scenario Outline: One of the photos isn't the one I selected
      Given I selected <photos>, and one of them was replaced by another photo since
      When I add a keyword
      Then no photo gets it, and no new keyword is left over
      And I read that some have moved or changed, and the window shows them as they are
      And the replaced one is no longer selected
      And the text is still in the field, so that I can press Return again

      Examples:
        | photos                                                   |
        | photos that I see                                        |
        | all photos of a folder, most of which I never scrolled to |

    @ui
    Scenario: An item that I never saw is about another photo now
      Given I selected a photo that I never scrolled to
      When another photo takes its place and is then moved
      And I add a keyword
      Then no photo gets it, and that item is no longer selected
      And that is also so if I scrolled to it meanwhile, or if something else happened to the others

    @ui
    Scenario: A photo that had just left the folder when I selected it
      Given I selected a photo that chidori couldn't find in the folder anymore
      When it is back, and I add a keyword
      Then no photo gets it, and that photo is no longer selected

    @ui
    Scenario: A photo with a keyword is recognized when it moves
      When I give a photo a keyword
      Then chidori reads its fingerprint in the background
