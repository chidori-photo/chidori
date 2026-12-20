Feature: Ratings and color labels
  Folders and media items share one rating scale and one set of named color labels.

  @domain
  Scenario: Ratings stay on the 0 to 5 scale
    Given the range from 0 to 5 stars
    When I construct a rating for each integer in the range
    Then every rating is accepted with that star count
    And 0 means unrated

  @domain
  Scenario: Ratings outside the scale are rejected
    Given the values -1 and 6
    When I try to construct a rating from each value
    Then construction fails

  @domain
  Scenario: Color labels use the five named colors
    Given the default color label set
    When I list the labels
    Then they are red, yellow, green, blue and purple
