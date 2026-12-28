Feature: Reading a photo leaves no trace on the NAS
  The NAS keeps a status time for each file, which says when anything about it last changed.
  Backup programs compare it, and read a file again completely if it is new. macOS makes the
  NAS set it when a program maps a file into memory, which ImageIO does with a file that it
  opens by its path. So chidori reads the bytes itself and gives them to ImageIO.

  Only a real NAS shows the status time change: `just check-status-time` looks there.

  @imaging
  Scenario: My backup program has nothing to read again because I used chidori
    Given photos and videos on my NAS that my backup program has copied
    When chidori indexes them, checks them for changes and shows them in the grid and in Loupe view
    Then their status time on the NAS is the same as before

  @imaging
  Scenario Outline: A photo has the same details and the same thumbnail as when ImageIO opens it
    Given a photo as <format>, turned and dated, larger than the first part that chidori reads
    When chidori reads its details and makes its thumbnail
    Then both are the same as when ImageIO opens the file itself

    Examples:
      | format                                          |
      | JPEG, with and without a small preview inside   |
      | JPEG whose details are longer than that part    |
      | PNG, also with its details at the end           |
      | HEIC and AVIF                                   |
      | TIFF, also with several pages                   |
      | PSD                                             |
      | GIF, also with several pictures                 |
      | WebP with its details at the end                |

  @imaging
  Scenario: Indexing reads only a small part of each photo
    Given a photo of several megabytes
    When chidori reads its details
    Then it reads the first 128 KB, and more only if the details are elsewhere
    And a thumbnail comes from that part too if the photo has a small preview there

  @imaging
  Scenario: A photo that is damaged, or changes while chidori reads it
    Given a photo that is cut off, becomes shorter or is written to while chidori reads it
    When chidori reads its details or makes its thumbnail
    Then that fails as for any photo that can't be read, and chidori goes on

  @imaging
  Scenario: Nothing goes on reading a photo whose thumbnail nobody waits for anymore
    Given chidori is reading a large photo for its thumbnail
    When I scroll on
    Then it stops before the next part of the file
