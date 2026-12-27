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
    And malformed JSON fails with an unreadable error
    And wrong field types, booleans, overflowing dimensions, negative durations, invalid codecs, and impossible, whitespace-padded or missing-timezone creation dates fail with an invalid metadata error

  @imaging
  Scenario Outline: A video that my phone stored lying on its side
    Given a video of 64 × 48 with a note to turn it by <turn>
    When I read its technical metadata
    Then its size is <size>

    Examples:
      | turn                            | size    |
      | 90 degrees, in either direction | 48 × 64 |
      | 270 degrees                     | 48 × 64 |
      | 180 degrees                     | 64 × 48 |
      | 45 degrees                      | 64 × 48 |
      | something that isn't a number   | 64 × 48 |

  @ui
  Scenario: Such a video that was indexed before chidori knew about the note
    Given a video with a color label, a rating and keywords is stored with the size of its lying picture
    When I choose Reindex Folder for its folder
    Then it has its size upright
    And it keeps its label, its rating and its keywords

  @imaging
  Scenario: Photos and videos of the same moment sort together
    Given a photo and a video taken at the same moment, in summer or in winter
    And the video recorded its time only in UTC
    When I sort their folder by capture date
    Then both have the time my clock showed at that moment
    And that also holds around the hour that daylight saving time skips or repeats

  @imaging
  Scenario: A video from a trip keeps the local time of the trip
    Given a video that recorded the local time where it was taken
    And my Mac is in another time zone
    When I sort its folder by capture date
    Then the video has the time the clock showed where it was taken
    And that also holds if the video's UTC time is unreadable
    And if that local time is unreadable, the video's UTC time in my Mac's time zone is used

  @imaging
  Scenario: Missing probe tools, nonzero exits and slow probes fail without blocking
    Given a configured ffprobe path that does not exist
    When I read video metadata
    Then the read fails as tool unavailable
    Given a probe process that exits nonzero
    When I read video metadata
    Then the read fails as unreadable
    When a child process exceeds the timeout
    Then it is terminated and reported as timed out
    And a child that ignores normal termination is force-killed

  @imaging
  Scenario: Process cancellation and unbounded output are safe
    When a probe task is cancelled before or during launch
    Then it reports cancellation without crashing the process
    And output beyond the bounded cap fails with a typed error instead of growing without limit

  @imaging
  Scenario: Nothing goes on reading a video that nobody waits for anymore
    Given chidori is reading a video, and that takes long
    When I pause indexing, stop the check for changes or quit chidori
    Then reading the video ends at once
    And the video isn't taken for a damaged one

  @imaging
  Scenario: A healthy video is never taken for a damaged one because the Mac is busy
    Given the Mac is busy with other work
    When I read the metadata of a healthy video
    Then I get all of it
    And if the probe's output doesn't end within the time limit, the read fails as timed out, not as unreadable
