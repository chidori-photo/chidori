/// SQL that lets the next change of a label, rating or keyword find the Mac's disk full, without
/// filling one. SQLite reports the same error for a catalog that may not grow. Run it on the
/// connection that writes, because the limit is only its own.
public enum FullMac {
    /// A small change can fit into the space that the file has. So each one also adds a megabyte.
    public static let begin = """
        CREATE TABLE test_filler (bytes BLOB);
        CREATE TRIGGER test_fill_photo AFTER UPDATE ON media_items
            BEGIN INSERT INTO test_filler VALUES (zeroblob(1000000)); END;
        CREATE TRIGGER test_fill_folder AFTER UPDATE ON folders
            BEGIN INSERT INTO test_filler VALUES (zeroblob(1000000)); END;
        CREATE TRIGGER test_fill_name AFTER UPDATE ON keywords
            BEGIN INSERT INTO test_filler VALUES (zeroblob(1000000)); END;
        CREATE TRIGGER test_fill_link AFTER INSERT ON media_item_keywords
            BEGIN INSERT INTO test_filler VALUES (zeroblob(1000000)); END;
        CREATE TRIGGER test_fill_unlink AFTER DELETE ON media_item_keywords
            BEGIN INSERT INTO test_filler VALUES (zeroblob(1000000)); END;
        PRAGMA max_page_count = 1
        """
    /// As after the user freed some space.
    public static let end = "PRAGMA max_page_count = 1000000"
}
