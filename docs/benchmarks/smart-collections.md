# Smart collections

**Not measured yet.** `just bench-smart-collections` makes a catalog with 3,500,000 photos in 3,900 folders, 2,000 keywords and about 5,800,000 links in a temporary folder, and removes it afterwards. If a run is interrupted, the next one removes what it left. It times how long finding the photos of a smart collection takes ([decision 0023](../decisions/0023-smart-collections.md#6-finding-the-items)): by label, keyword, capture date and folder, for a group of keywords, with the slow rule first and last, and with other collections that are used, left out or shared.

It needs all three build slots and a Mac that does nothing else, so indexing must not run.

The goal is 2 seconds for each. For anything slower, write down here which index would help, and what it costs in space and when writing.

The rows with 3, 5 and 10 shared collections in a row confirm or change the limit of 10 layers (`CatalogDatabase.maxLayers`).
