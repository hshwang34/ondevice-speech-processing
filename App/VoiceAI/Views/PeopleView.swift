import SwiftData
import SwiftUI

/// Saved people (named after a session). Deleting one forgets their voice.
struct PeopleView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Person.name) private var people: [Person]

    var body: some View {
        NavigationStack {
            List {
                ForEach(people) { person in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(person.name)
                        Text("Saved \(person.createdAt.formatted(date: .abbreviated, time: .omitted)) · voice updated \(person.updatedAt.formatted(.relative(presentation: .named)))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .onDelete { offsets in
                    for i in offsets { context.delete(people[i]) }
                    try? context.save()
                }
            }
            .overlay {
                if people.isEmpty {
                    ContentUnavailableView("No saved people", systemImage: "person.2",
                                           description: Text("After a session, name an unknown speaker to save their voice."))
                }
            }
            .navigationTitle("People")
            .toolbar { EditButton() }
        }
    }
}
