import Foundation
import Observation
import SwiftUI
import UIKit

@Observable class AppState {
    // A URL can arrive before the Home tabs exist.
    var mealDraftRoute: MealDraftRoute?
    var showingMealDraft: Bool {
        get { mealDraftRoute != nil }
        set { if !newValue { mealDraftRoute = nil } }
    }

    func trioBackgroundColor(for colorScheme: ColorScheme) -> LinearGradient {
        colorScheme == .dark
            ? LinearGradient(
                gradient: Gradient(colors: [Color.bgDarkBlue, Color.bgDarkerDarkBlue]),
                startPoint: .top,
                endPoint: .bottom
            )
            : LinearGradient(
                gradient: Gradient(colors: [Color.gray.opacity(0.1)]),
                startPoint: .top,
                endPoint: .bottom
            )
    }
}
