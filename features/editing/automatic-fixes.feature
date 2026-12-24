Feature: Automatic fixes
  Four switches make a photo look better with one click each: Auto White Balance,
  Auto Levels, Auto Contrast and Auto Colors. They are gentle, because iPhone
  photos are already processed. The photo file never changes.

  So far this is only the calculation: the app has no switches for it yet.

  @domain @imaging
  Scenario: A photo with a color cast becomes neutral
    Given a photo in which everything gray looks slightly orange
    When I turn on Auto White Balance
    Then medium grays look gray, and light ones have less of the cast
    And black stays black and white stays white

  @domain
  Scenario: A pale sky doesn't tint a gray road
    Given a photo of a gray road under a large pale blue sky
    When I turn on Auto White Balance
    Then the road looks gray

  @domain @imaging
  Scenario: Auto White Balance leaves a sunset warm
    Given a photo with hardly any midtones of little color, such as a sunset
    When I turn on Auto White Balance
    Then the photo doesn't change

  @domain
  Scenario Outline: Auto White Balance keeps pale colors that fill the photo
    Given a photo of <photo>
    When I turn on Auto White Balance
    Then I hardly see a difference

    Examples:
      | photo                          |
      | a forest with olive leaves     |
      | the sea under a pale sky       |
      | a hazy sunset                  |
      | an old print that turned brown |

  @domain
  Scenario: A gray road in strong orange light gets a little less brown
    Given a photo in which a gray road looks as brown as an old print
    When I turn on Auto White Balance
    Then the road gets a little less brown, but stays brownish

  @domain
  Scenario: A strong cast is only reduced
    Given a photo with a stronger cast than Auto White Balance may remove
    When I turn on Auto White Balance
    Then the cast becomes weaker, but never turns into the opposite one

  @domain
  Scenario: Auto Contrast keeps the balance of the colors
    Given a photo without real black and white
    When I turn on Auto Contrast
    Then its dark parts get darker and its light parts lighter
    And red, green and blue change in the same way

  @domain
  Scenario: Auto Levels also reduces a color cast
    Given a photo without real black and white, and with less blue than red
    When I turn on Auto Levels
    Then red, green and blue each use more of the range from black to white
    And there is less difference between them

  @domain
  Scenario Outline: Auto Levels keeps the mood of a photo
    Given a photo of <photo>
    When I turn on Auto Levels
    Then <result>

    Examples:
      | photo                                  | result                                          |
      | a hazy sunset                          | it stays about as warm as it was                |
      | a gray window with a small blue button | what is gray stays almost gray                  |
      | a street at night with one lamp        | its colors stay close to those of Auto Contrast |

  @domain
  Scenario Outline: Snow that looks blue doesn't turn brown
    Given a photo of snow that looks slightly blue
    When I turn on <fixes>
    Then the shadows on the snow are less blue
    And they aren't brown

    Examples:
      | fixes                                |
      | Auto White Balance                   |
      | Auto White Balance and Auto Contrast |
      | Auto Levels                          |

  @domain
  Scenario: Auto Levels excludes Auto White Balance and Auto Contrast
    Given Auto White Balance and Auto Contrast are on
    When I turn on Auto Levels
    Then Auto White Balance and Auto Contrast are off

  @domain
  Scenario Outline: Turning on what Auto Levels excludes turns it off
    Given Auto Levels is on
    When I turn on <fix>
    Then Auto Levels is off

    Examples:
      | fix                |
      | Auto White Balance |
      | Auto Contrast      |

  @domain
  Scenario: Auto Colors goes with every other fix
    Given Auto Colors is on
    When I turn any other fix on or off
    Then Auto Colors stays on

  @domain
  Scenario: Fog stays fog
    Given a photo of a foggy morning
    When I turn on Auto Contrast or Auto Levels
    Then it gets a little more contrast, but neither black nor white

  @domain
  Scenario: A bright dot doesn't decide
    Given a photo with one bright dot and one black dot
    When I turn on Auto Levels or Auto Contrast
    Then the photo changes as if the dots weren't there

  @domain
  Scenario: Auto Colors helps pale photos most
    Given a pale photo and a colorful one
    When I turn on Auto Colors for both
    Then the pale one gets a little more color, and the colorful one hardly any
    And what is gray stays gray

  @domain
  Scenario: The order of my clicks doesn't matter
    When I turn on the same fixes in another order
    Then the photo looks the same
    And each fix takes into account what the ones before it did: first white
      balance, then levels or contrast, then colors

  @domain @imaging
  Scenario Outline: Some photos stay as they are
    Given a photo that is <photo>
    When I turn on all fixes
    Then it doesn't change

    Examples:
      | photo                  |
      | of one color           |
      | almost black           |
      | almost white           |
      | a single pixel         |
      | completely transparent |

  @domain
  Scenario: A good photo hardly changes
    Given a photo with neutral grays, black, white and strong colors
    When I turn on all fixes
    Then I hardly see a difference

  @domain
  Scenario: A fixed photo keeps its look
    Given a photo with fixes whose values were saved
    When a later version of chidori would work out other values
    Then the photo still looks as it did
    And damaged values are refused instead of being shown

  @imaging
  Scenario: Light and dark keep their order
    Given a photo with every gray from black to white
    When I turn on any of the fixes
    Then nothing that was lighter becomes darker than its neighbor

  @imaging
  Scenario: Transparent parts stay transparent
    Given a picture with transparent and half-transparent parts
    When I turn on fixes
    Then every part is as transparent as before
    And colors that nobody can see don't count

  @imaging
  Scenario: A fix doesn't depend on the size of the window
    Given a photo that is shown smaller than it is
    When its fixes are to be worked out
    Then that is refused, because only the whole photo always gives the same values
