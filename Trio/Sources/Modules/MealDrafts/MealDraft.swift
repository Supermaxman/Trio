import Foundation

/// The dashboard supplies estimates for the entire meal, never per-item nutrient values.
struct DashboardMealDraft: Decodable {
    struct Item: Codable, Equatable {
        var food: String?
        var portion: String?
    }

    struct Source: Codable, Equatable {
        let title: String
        let url: String

        var webURL: URL? {
            guard let components = URLComponents(string: url), components.scheme?.lowercased() == "https",
                  components.host?.isEmpty == false, components.user == nil, components.password == nil
            else { return nil }
            return components.url
        }
    }

    let id: UUID
    let mealTime: String?
    let name: String?
    let items: [Item]?
    let carbsGrams: Decimal?
    let proteinGrams: Decimal?
    let fatGrams: Decimal?
    let assumptions: [String]?
    let sources: [Source]?
}

struct MealDraft: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var date: Date?
    var items: [DashboardMealDraft.Item]
    var carbs: String
    var protein: String
    var fat: String
    var note = ""
    let assumptions: [String]
    let sources: [DashboardMealDraft.Source]

    init(_ estimate: DashboardMealDraft) {
        id = estimate.id
        name = estimate.name ?? ""
        date = estimate.mealTime.flatMap(Self.timestamp)
        items = estimate.items ?? []
        if items.isEmpty { items = [.init(food: nil, portion: nil)] }
        carbs = estimate.carbsGrams?.description ?? ""
        protein = estimate.proteinGrams?.description ?? ""
        fat = estimate.fatGrams?.description ?? ""
        assumptions = estimate.assumptions ?? []
        sources = estimate.sources ?? []
    }

    /// Never let a missing offset, an impossible calendar day or a truncated timestamp acquire a local default.
    private static func timestamp(_ raw: String) -> Date? {
        let pattern = #"^[0-9]{4}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])T([01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9](\.[0-9]+)?(Z|[+-]([01][0-9]|2[0-3]):[0-5][0-9])\z"#
        guard raw.range(of: pattern, options: .regularExpression) != nil else { return nil }
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.calendar = Calendar(identifier: .gregorian)
        day.timeZone = TimeZone(secondsFromGMT: 0)
        day.dateFormat = "yyyy-MM-dd"
        day.isLenient = false
        guard day.date(from: String(raw.prefix(10))) != nil else { return nil }
        let formatter = ISO8601DateFormatter()
        if raw.contains(".") { formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds] }
        return formatter.date(from: raw)
    }

    /// Retain incomplete edits as text. Decimal(string:) alone accepts numeric prefixes.
    static func grams(_ text: String) -> Decimal? {
        let normalized = text.replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: ".")
        guard normalized.count <= 12, normalized.range(of: #"^[0-9]+(?:\.[0-9]+)?\z"#, options: .regularExpression) != nil
        else { return nil }
        return Decimal(string: normalized, locale: Locale(identifier: "en_US_POSIX"))
    }

    func validationMessage(settings: TrioSettings, now: Date = Date()) -> String? {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return String(localized: "Enter a meal name.") }
        guard let date, date <= now else { return String(localized: "Choose the date and time you ate.") }
        guard !items.isEmpty, items.allSatisfy({ item in
            [item.food, item.portion].allSatisfy { $0?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false }
        }) else { return String(localized: "Enter each food and portion.") }
        guard let c = Self.grams(carbs), let p = Self.grams(protein), let f = Self.grams(fat) else {
            return String(localized: "Enter all three totals. Use 0 only for a known zero.")
        }
        guard c > 0 || p > 0 || f > 0 else { return String(localized: "Enter a meal with at least one nonzero total.") }
        if c > settings.maxCarbs { return String(localized: "Max Carbs of \(settings.maxCarbs.description) g Exceeded") }
        if p > settings.maxProtein { return String(localized: "Max Protein of \(settings.maxProtein.description) g Exceeded") }
        if f > settings.maxFat { return String(localized: "Max Fat of \(settings.maxFat.description) g Exceeded") }
        return nil
    }

    func reviewedEntry(settings: TrioSettings, now: Date) throws -> CarbsEntry {
        if let message = validationMessage(settings: settings, now: now) { throw MealDraftError.review(message) }
        guard let date, let carbs = Self.grams(carbs), let protein = Self.grams(protein), let fat = Self.grams(fat) else {
            throw MealDraftError.incomplete
        }
        let foods = items.map { [$0.food, $0.portion].compactMap { $0 }.joined(separator: " · ") }
        let title = items.count == 1 && items[0].food == name ? [] : [name]
        return CarbsEntry(
            id: id.uuidString, createdAt: now, actualDate: date, carbs: carbs, fat: fat, protein: protein,
            note: (title + foods + [note]).filter { !$0.isEmpty }.joined(separator: "\n"),
            enteredBy: CarbsEntry.local, isFPU: false,
            fpuID: settings.useFPUconversion && (fat > 0 || protein > 0) ? UUID().uuidString : nil
        )
    }
}

enum MealDraftError: Error {
    case incomplete, denied, conflict, response, idCollision
    case review(String)
}

enum MealDraftOutcome: String, Codable {
    case saved, dismissed
}
