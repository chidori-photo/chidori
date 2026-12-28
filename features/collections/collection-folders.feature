Feature: Folders for smart collections
  My smart collections go into folders, as my photos do on the NAS. Such a collection folder is
  only in chidori, and holds no photos.

  Rule: I can make a collection folder

    @ui
    Scenario Outline: A new collection folder
      Given "Trips" is a collection folder
      When I choose New Collection Folder… <there>, and type a name
      Then I read that it will be <place>
      And after saving, it is there, and VoiceOver says so and where
      And the photos and my selection stay

      Examples:
        | there                                | place            |
        | in the Library menu                  | at the top level |
        | in the menu of the + in the sidebar  | at the top level |
        | in the context menu of "Trips"       | in "Trips"       |

    @ui
    Scenario: Something new goes where I am
      Given a collection folder is highlighted, or a smart collection in it
      When I make another smart collection or collection folder, or save the filter as one
      Then it goes into that folder, unless I right-clicked something elsewhere
      And the sheet says so, and afterwards it is in view, also if I had closed the folder

    @ui
    Scenario Outline: Nothing is highlighted that I didn't choose
      Given a folder or a smart collection is open
      When I <make something new>
      Then its row comes into view, also if its folder was closed or the list was hidden
      And what is open stays open, and only that is highlighted
      And the keyboard is where it was before
      And something else that is new goes to the same place as the first

      Examples:
        | make something new                  |
        | make a smart collection             |
        | save the filter as smart collection |
        | duplicate a smart collection        |
        | make a collection folder            |

    @ui
    Scenario: What I chose keeps its highlight
      Given I highlighted a collection folder or a smart collection
      When I make something new
      Then that one stays highlighted

    @ui
    Scenario: Choosing the folder of a new smart collection
      Given I am making a smart collection
      Then I can choose the top level or any collection folder, each with the ones it is in
      And whether its name is taken depends on that folder

    @ui
    Scenario: The folder is gone
      Given I chose a collection folder for a new smart collection
      When it is deleted before I save
      Then the sheet stays with everything in it and says so, and the top level is chosen

  Rule: A name that can't be used is refused with the reason, and my text stays

    @ui
    Scenario: A name that is taken
      Given "Trips" has the smart collection "Italy"
      When I type "ITALY" as the name of a new collection folder in "Trips"
      Then I read that there is already a smart collection with this name, and can't save

    @ui
    Scenario: The name was taken meanwhile, or the place is gone
      When I save a name that chidori didn't know to be taken, or the folder around it is gone by then
      Then the sheet stays with my text, and I read why it wasn't saved
      And I can save another name, at the top level if the place is gone

    @ui
    Scenario: Changing my mind
      Given earlier changes are still being saved, and I chose Save
      When I cancel
      Then no collection folder is made

    @ui
    Scenario: Quitting right after saving
      When I save a name and quit at once
      Then chidori quits once it is saved
      But if the name is refused, it stays open

    @ui
    Scenario: Quitting while a name is asked for
      Given the sheet for a name is open, for a collection folder or for the filter
      When I press ⌘Q, log out or shut down
      Then chidori quits, and a text that I haven't saved goes, because a name alone is no work
      But a name that is being saved is saved first

  Rule: I can delete a collection folder

    @ui
    Scenario: Deleting one
      When I choose Delete… in its context menu, or Delete Collection Folder… in the Library menu
      Then I read how many collection folders and smart collections are in it, and that no photo is deleted
      And only once I agree, all of them are gone, and VoiceOver says so

    @ui
    Scenario: Something outside uses what is in it
      Given "Best" leaves out what is in "Printed", which is in "Trips"
      When I delete "Trips"
      Then everything stays, and a message says that "Best" uses something in it
      But those that are in "Trips" themselves can use each other

    @ui
    Scenario Outline: Something else is in it than I read
      Given I was asked whether "Trips" can go, with one smart collection
      When <this happens> before it is deleted
      Then nothing is deleted, and I am asked again, with what is in it now

      Examples:
        | this happens                                             |
        | another one is saved into it                             |
        | another one is saved into it, and the first is moved out |

    @ui
    Scenario: Quitting doesn't answer the question
      Given I am asked whether a smart collection or a collection folder can go
      When I press ⌘Q
      Then nothing is deleted, and chidori stays open until I have answered

    @ui
    Scenario: The open smart collection is in it
      When I delete the collection folder that the open smart collection is in
      Then the folder from before it opens
      But if it is somewhere else, it stays open, with its photos and my selection

    @ui
    Scenario: With a key
      Given something in the list of collections is highlighted
      When I press ⌘⌫ while the list has the keyboard
      Then I am asked whether it can go, and the Library menu shows that key
      But anywhere else, the key does what it does there

  Rule: What I closed stays closed

    @ui
    Scenario: The list was hidden for a while
      Given I closed a collection folder
      When I hide the list and show it again, or close the window and open it again
      Then the folder is still closed
      But something that was saved into it meanwhile is in view

  @ui
  Scenario: The photos stay
    Given a smart collection is open
    When I make, save or delete something else in the list
    Then its photos aren't compared with its rules again
