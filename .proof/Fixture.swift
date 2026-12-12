import Foundation

/// Compiled only by the disposable walkthrough branch on a fresh simulator.
actor WalkthroughMeals: MealDraftRemote {
    static let shared = WalkthroughMeals()
    private let offline = ProcessInfo.processInfo.arguments.contains("-SyntheticDraftOffline")
    private let denied = ProcessInfo.processInfo.arguments.contains("-SyntheticDraftDenied")
    private var resolved = Set<UUID>()
    func pending() async throws -> [DashboardMealDraft] {
        if denied { throw MealDraftError.denied }
        if offline { throw URLError(.notConnectedToInternet) }
        try await Task.sleep(for: .milliseconds(3500))
        let noon = Calendar.current.nextDate(after: Date(), matching: DateComponents(hour: 12, minute: 0, second: 0),
                                             matchingPolicy: .nextTime, direction: .backward)!
        let time = ISO8601DateFormatter().string(from: noon)
        return [
            DashboardMealDraft(id: UUID(uuidString: "a8cc404d-830d-474c-92ec-febfc37569d5")!, mealTime: time, name: "Original Cheerios",
                               items: [.init(food: "Cheerios", portion: "1½ cups")],
                               carbsGrams: 29, proteinGrams: nil, fatGrams: 2.5,
                               assumptions: ["Cereal measured without milk."], sources: [.init(title: "Original Cheerios nutrition label", url: "https://www.cheerios.com/products/original-cheerios")]),
            DashboardMealDraft(id: UUID(uuidString: "0b94d846-9340-448a-918c-a9656e138c39")!, mealTime: nil, name: "Fruit cup",
                               items: [.init(food: "Melon", portion: "1 cup")], carbsGrams: 14, proteinGrams: 1, fatGrams: 0,
                               assumptions: [], sources: [])
        ].filter { !resolved.contains($0.id) }
    }
    func resolve(_ id: UUID, as _: MealDraftOutcome) throws {
        if offline { throw URLError(.notConnectedToInternet) }
        resolved.insert(id)
    }
}
