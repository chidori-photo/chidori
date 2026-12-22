Feature: Development builds
  Only the installed release opens my real catalog. Every other build has its
  own, so unfinished work can't change my labels.

  @ui
  Scenario: A development build has its own catalog
    Given my installed chidori shows my library
    When I open a development build for the first time
    Then it asks me to add a root folder
    And what I do there doesn't change the library, thumbnails or settings in my installed chidori

  @ui
  Scenario: A build that doesn't say what it is counts as a development build
    Given a build that wasn't made as a release
    When I open it
    Then it opens the development catalog

  @ui
  Scenario: A release that isn't installed can't open my library
    Given a copy of chidori that was made as a release
    When I open it from anywhere but my Applications folder
    Then it opens the development catalog

  @ui
  Scenario: I can tell the two apart
    When I open a development build
    Then the window title says "Development build"
    And the window title of my installed chidori doesn't

  @ui
  Scenario: The catalog has changes this version doesn't know
    Given a newer version of chidori changed my catalog
    When I open it with an older version
    Then the window explains that this version doesn't know the changes and that I need the newer one
    And my catalog stays exactly as it was
