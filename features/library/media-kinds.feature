Feature: Media kinds
  Every indexed regular non-junk file is one of the supported kinds and
  unsupported non-junk files are still visible.

  @domain
  Scenario: Every media item is a photo, video or unsupported file
    Given the closed media kind set
    When I list the media kinds
    Then they are photo, video and unsupported
