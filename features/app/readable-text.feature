Feature: Readable text
  Small gray text is hard to read on a light background. Size and weight set
  explanations back behind titles, not their color.

  @ui
  Scenario Outline: I can read every text in light and in dark mode
    When I look at <place>
    Then every text there has a contrast of at least 4.5 to 1

    Examples:
      | place                                                                      |
      | the settings                                                               |
      | the details, with folders that couldn't be read and names in two spellings |
      | the shuffle settings                                                       |
      | the window before I add a root folder                                      |
      | a folder without photos, or one that couldn't be loaded                    |
      | the filter's list of keywords, when there are none                         |
      | the right panel, with its headings, hints, questions and new keywords      |
      | Loupe view without a photo                                                 |
      | the message that chidori can't open its catalog                            |
