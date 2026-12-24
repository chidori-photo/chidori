import SwiftUI
import ChidoriDomain

/// What is typed to find a keyword. Not built yet.
struct KeywordSearch: Equatable {
    var typed = ""
    private(set) var index = 0

    func suggestions(in keywords: KeywordTree?, without chosen: Set<Int64>) -> [Int64] { [] }
    mutating func move(by step: Int, in suggestions: [Int64]) {}
}

/// The list for choosing keywords. Not built yet.
struct FilterKeywordList: View {
    let model: AppModel

    var body: some View { EmptyView() }
}
