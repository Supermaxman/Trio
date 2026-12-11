import CoreData
import Testing
@testable import Trio

struct MealDraftMigrationTests {
    @Test func existingMealSurvivesLightweightMigration() throws {
        let bundle = Bundle(for: CoreDataStack.self)
        let name = "TrioCoreDataPersistentContainer"
        let modelDirectory = try #require(bundle.url(forResource: name, withExtension: "momd"))
        let original = try #require(NSManagedObjectModel(contentsOf: modelDirectory.appending(path: "BeforeMealDrafts.mom")))
        #expect(original.entitiesByName["ConfirmedMealDraft"] == nil)
        try #require(CoreDataStack.managedObjectModel.entitiesByName["ConfirmedMealDraft"] != nil)
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: file) }
        let sqlite = file.appending(path: "fixture.sqlite")
        let previous = NSPersistentStoreCoordinator(managedObjectModel: original)
        let store = try previous.addPersistentStore(type: .sqlite, at: sqlite)
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = previous
        let id = UUID()
        try context.performAndWait {
            let row = NSEntityDescription.insertNewObject(forEntityName: "CarbEntryStored", into: context)
            row.setValue(id, forKey: "id")
            row.setValue(17, forKey: "carbs")
            try context.save()
            context.reset()
        }
        try previous.remove(store)
        let current = NSPersistentStoreCoordinator(managedObjectModel: CoreDataStack.managedObjectModel)
        _ = try current.addPersistentStore(type: .sqlite, at: sqlite, options: [
            NSMigratePersistentStoresAutomaticallyOption: true, NSInferMappingModelAutomaticallyOption: true
        ])
        let migrated = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        migrated.persistentStoreCoordinator = current
        try migrated.performAndWait {
            let rows = try migrated.fetch(NSFetchRequest<NSManagedObject>(entityName: "CarbEntryStored"))
            #expect(rows.count == 1)
            #expect(rows.first?.value(forKey: "id") as? UUID == id)
            #expect(rows.first?.value(forKey: "carbs") as? Double == 17)
            #expect(try migrated.count(for: NSFetchRequest<NSManagedObject>(entityName: "ConfirmedMealDraft")) == 0)
        }
    }
}
