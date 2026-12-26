import SwiftUI

/// The ratings in the filter bar, which doesn't show them yet.
struct FilterRatingMenu: View {
    let model: AppModel
    let isShort: Bool

    var width: CGFloat { 0 }
    var menu: some View { EmptyView() }
    var body: some View { menu }
}
