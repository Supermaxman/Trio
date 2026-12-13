import SwiftUI

@main struct Driver: App {
    var body: some Scene {
        WindowGroup {
            NavigationStack {
                List {
                    Section("Pending") {
                        open("Original Cheerios", "a8cc404d-830d-474c-92ec-febfc37569d5")
                        open("Fruit cup", "0b94d846-9340-448a-918c-a9656e138c39")
                    }
                    Section("Invalid link") {
                        open("Extra link parameter", "a8cc404d-830d-474c-92ec-febfc37569d5?save=true")
                    }
                }
                .navigationTitle("Test links")
            }
        }
    }

    func open(_ title: String, _ path: String) -> some View {
        Button {
            UIApplication.shared.open(URL(string: "trio://meal-draft/" + path)!)
        } label: {
            Label(title, systemImage: "arrow.up.forward.app")
        }
    }
}
