Feature: Technical metadata readers
  Indexing reads only whitelisted technical metadata: EXIF capture date,
  dimensions and orientation for stills, and container duration, dimensions,
  codec and capture date for videos. User metadata is never read.

  @imaging
  Scenario: Reading still metadata keeps only capture date, dimensions and orientation
    Given a JPEG with EXIF capture date and orientation
    When I read its technical metadata
    Then I get the pixel dimensions, capture date and orientation
    And a still without EXIF metadata has no capture date or orientation

  @imaging
  Scenario: Corrupt stills fail with a typed error
    Given a file that ImageIO cannot decode
    When I read its technical metadata
    Then the read fails with an unreadable error

  @imaging
  Scenario: Reading video metadata parses ffprobe JSON
    Given ffprobe JSON with width, height, codec, duration and creation time
    When I parse the metadata
    Then I get dimensions, codec, duration in milliseconds and capture date
    And malformed or invalid metadata fails with a typed error

  @imaging
  Scenario: Missing probe tools and slow probes fail without blocking
    Given a configured ffprobe path that does not exist
    When I read video metadata
    Then the read fails as tool unavailable
    When a child process exceeds the timeout
    Then it is terminated and reported as timed out
