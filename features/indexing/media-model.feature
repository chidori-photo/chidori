Feature: Media item technical data
  Every indexed regular non-junk file is a photo, a video or an unsupported
  file that stays visible. Media items keep only whitelisted technical metadata
  and valid identity, and content fingerprints use lowercase SHA-256 digests.

  @domain
  Scenario: Technical metadata accepts only valid whitelisted fields
    Given photo metadata with capture date, dimensions and EXIF orientation
    And video metadata with dimensions, duration and codec
    When I build technical metadata with valid values
    Then the metadata is accepted
    And negative dimensions or durations, an empty, whitespace, control or overlong codec, and an orientation outside 1 through 8 are rejected

  @domain
  Scenario: Media items pair their kind with matching technical metadata
    Given a media item with positive IDs and non-negative size
    When I construct photo, video and unsupported items with matching metadata
    Then the items are accepted
    And a mismatched kind and metadata pairing is rejected

  @domain
  Scenario: Content fingerprints validate size and lowercase SHA-256 hex
    Given a file size and a SHA-256 digest
    When I build a content fingerprint
    Then a non-negative size and 64 lowercase hexadecimal characters are accepted
    And a negative size, wrong length, uppercase letters or non-hex characters are rejected
    And a media item fingerprint whose size differs from the item size is rejected

  @domain
  Scenario: Every media item is a photo, video or unsupported file
    Given the closed media kind set
    When I list the media kinds
    Then they are photo, video and unsupported
