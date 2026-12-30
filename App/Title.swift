import SwiftUI

/// The first line of a window, a sheet or a notice, whatever stands below it: the sign and the title, both as big as text.
struct Title: View {
    let symbol: String
    let color: Color
    let text: String

    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol).foregroundStyle(color)
        }
        .font(.headline)
    }
}
