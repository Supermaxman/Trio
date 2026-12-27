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

    /// The model shipped in 1.1.0 (7) already holds confirmed meal drafts, but no sensor changes.
    @Test func confirmedMealSurvivesAddingSensorChanges() throws {
        let bundle = Bundle(for: CoreDataStack.self)
        let name = "TrioCoreDataPersistentContainer"
        let modelDirectory = try #require(bundle.url(forResource: name, withExtension: "momd"))
        let shipped = try #require(
            NSManagedObjectModel(contentsOf: modelDirectory.appending(path: "BeforeSensorChangeStored.mom"))
        )
        try #require(shipped.entitiesByName["ConfirmedMealDraft"] != nil)
        #expect(shipped.entitiesByName["SensorChangeStored"] == nil)
        try #require(CoreDataStack.managedObjectModel.entitiesByName["ConfirmedMealDraft"] != nil)
        try #require(CoreDataStack.managedObjectModel.entitiesByName["SensorChangeStored"] != nil)
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: file) }
        let sqlite = file.appending(path: "fixture.sqlite")
        let previous = NSPersistentStoreCoordinator(managedObjectModel: shipped)
        // The app's store keeps persistent history, so the fixture does too
        let store = try previous.addPersistentStore(type: .sqlite, at: sqlite, options: [NSPersistentHistoryTrackingKey: true])
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = previous
        let carbID = UUID()
        let draftID = UUID()
        let eatenAt = Date(timeIntervalSince1970: 1_798_300_000)
        try context.performAndWait {
            let carbs = NSEntityDescription.insertNewObject(forEntityName: "CarbEntryStored", into: context)
            carbs.setValue(carbID, forKey: "id")
            carbs.setValue(42, forKey: "carbs")
            carbs.setValue(eatenAt, forKey: "date")
            carbs.setValue("Oatmeal", forKey: "note")
            let draft = NSEntityDescription.insertNewObject(forEntityName: "ConfirmedMealDraft", into: context)
            draft.setValue(draftID, forKey: "id")
            try context.save()
            context.reset()
        }
        try previous.remove(store)

        let current = NSPersistentStoreCoordinator(managedObjectModel: CoreDataStack.managedObjectModel)
        let metadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(type: .sqlite, at: sqlite)
        #expect(!CoreDataStack.managedObjectModel.isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata))
        _ = try current.addPersistentStore(type: .sqlite, at: sqlite, options: [
            NSMigratePersistentStoresAutomaticallyOption: true, NSInferMappingModelAutomaticallyOption: true,
            NSPersistentHistoryTrackingKey: true
        ])
        let migrated = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        migrated.persistentStoreCoordinator = current
        try migrated.performAndWait {
            let carbs = try migrated.fetch(NSFetchRequest<NSManagedObject>(entityName: "CarbEntryStored"))
            #expect(carbs.count == 1)
            #expect(carbs.first?.value(forKey: "id") as? UUID == carbID)
            #expect(carbs.first?.value(forKey: "carbs") as? Double == 42)
            #expect(carbs.first?.value(forKey: "date") as? Date == eatenAt)
            #expect(carbs.first?.value(forKey: "note") as? String == "Oatmeal")
            let drafts = try migrated.fetch(NSFetchRequest<NSManagedObject>(entityName: "ConfirmedMealDraft"))
            #expect(drafts.count == 1)
            #expect(drafts.first?.value(forKey: "id") as? UUID == draftID)
            #expect(try migrated.count(for: SensorChangeStored.fetchRequest()) == 0)

            let inserted = NSEntityDescription.insertNewObject(forEntityName: "SensorChangeStored", into: migrated)
            let sensor = try #require(inserted as? SensorChangeStored)
            sensor.date = eatenAt
            sensor.notes = "first"
            try migrated.save()
            migrated.reset()
            let sensors = try migrated.fetch(SensorChangeStored.fetchRequest())
            #expect(sensors.count == 1)
            #expect(sensors.first?.date == eatenAt)
            #expect(sensors.first?.notes == "first")
            #expect(sensors.first?.isUploadedToNS == false)
        }
    }
}
