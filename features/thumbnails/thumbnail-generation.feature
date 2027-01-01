Feature: Thumbnail generation
  Thumbnail generation produces baseline JPEG bytes at the versioned spec:
  ImageIO downsamples stills with orientation applied and never upscales;
  ffmpeg extracts a rotated video poster frame at the same bounding size.

  @imaging
  Scenario: Still thumbnails follow the spec, orientation and never upscale
    Given large, small and EXIF-rotated still images
    When I generate JPEG thumbnails at the current spec
    Then the output is decodable JPEG
    And the longest side is at most the spec maximum
    And small images keep their original dimensions
    And EXIF orientation rotates the thumbnail dimensions

  @imaging
  Scenario: Video poster frames follow the thumbnail spec
    Given a generated video file
    When I generate a video thumbnail at the current spec
    Then the output is decodable JPEG
    And its longest side is at most the spec maximum
    And a small video is never upscaled
    And a rotated video poster frame swaps width and height
    And a missing ffmpeg fails as tool unavailable

  @imaging
  Scenario: Unsupported, corrupt and missing inputs fail with typed errors
    Given an unsupported media kind, a corrupt still and a missing path
    When I generate a thumbnail
    Then unsupported kinds fail as unsupported
    And a missing file fails as unreadable
    And a corrupt one fails for the reason that Loupe view gives
    And a cancelled task fails as cancelled
