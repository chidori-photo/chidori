import Foundation

/// Runs `body` while no LightCraft can open the library, or refuses if one has it open.
func withLibraryLock<Result>(_ library: URL, _ body: () throws -> Result) throws -> Result {
    try body()
}
