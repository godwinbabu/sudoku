import SwiftUI
import UIKit

/// Window-size layout rules (CODESPEC 0). Pure functions, so they are easy to test.
enum ScreenLayout {
    /// The widest the app's single column gets. Wider windows centre it on the background.
    static let maxContentWidth: CGFloat = 840

    /// "iPhone" or "iPad", for text such as "stays on this iPhone". Any other device reads as iPhone.
    static func deviceName(model: String) -> String {
        model.hasPrefix("iPad") ? "iPad" : "iPhone"
    }

    /// "the phone" on an iPhone, "the iPad" on an iPad.
    static func deviceNoun(model: String) -> String {
        deviceName(model: model) == "iPad" ? "the iPad" : "the phone"
    }

    @MainActor
    static var deviceNoun: String { deviceNoun(model: UIDevice.current.model) }

    @MainActor
    static var deviceName: String { deviceName(model: UIDevice.current.model) }
}

extension View {
    /// Keeps the view in a centred column no wider than `ScreenLayout.maxContentWidth`.
    func psColumn() -> some View {
        frame(maxWidth: ScreenLayout.maxContentWidth).frame(maxWidth: .infinity)
    }
}
