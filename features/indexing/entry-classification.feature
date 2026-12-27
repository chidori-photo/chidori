Feature: Entry classification and directory listing
  Indexing only considers regular non-junk files. Filename classification is
  case-insensitive, and junk or symlinks never become catalog items.

  @domain
  Scenario: Supported photo and video extensions match case-insensitively
    Given filenames with lower, upper and mixed case photo and video extensions
    When I classify each filename
    Then photo formats are classified as photo
    And video formats are classified as video

  @domain
  Scenario: Unsupported regular files remain visible
    Given filenames for RAW, text and unknown extensions
    When I classify each filename
    Then each is classified as unsupported
    And that includes RAW files that are built like a TIFF, such as DNG, NEF and CR2

  @domain
  Scenario: OS and NAS junk names are never indexed
    Given names such as ".DS_Store", "._photo.jpg", "@eaDir", "#recycle", "Thumbs.db" and "lost+found"
    When I check whether each is junk
    Then each is recognized as junk
    And ordinary photo names and folders are not junk

  @domain @services
  Scenario: Hidden files and folders don't show up in my library
    Given a folder with a hidden photo ".hidden.jpg" and a hidden folder ".dtrash" with deleted photos
    When I index or open the folder
    Then I see neither the hidden photo nor the hidden folder
    And nothing inside the hidden folder is read

  @filesystem
  Scenario: Directory listing reports entry kinds without following symlinks
    Given a directory with a subdirectory, a regular file and a symlink
    When I list the directory
    Then the subdirectory is reported as a directory
    And the regular file reports its size and modification time
    And the symlink is reported as a symlink
    And listing a missing path or a regular file as a directory returns typed errors
