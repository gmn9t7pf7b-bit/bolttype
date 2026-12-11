import SwiftUI

struct MeetingsTab: View {
    @ObservedObject var settings: AppSettings
    var body: some View {
        Form {
            Section("Meetings") {
                Toggle("Zusammenfassung mit Entscheidungen und To-dos", isOn: $settings.meetingSummary)
            }
        }
        .formStyle(.grouped)
    }
}
