import SwiftUI

// StopsListView est remplacé par DirectionView + TimetableView dans le nouveau flow.
// Ce fichier est conservé pour maintenir la référence Xcode mais n'est plus utilisé.
struct StopsListView: View {
    let route: BusRoute

    var body: some View {
        EmptyStateView(
            icon: "arrow.triangle.branch",
            title: "Nouveau flow",
            subtitle: "Sélectionnez une direction depuis la liste des lignes."
        )
        .navigationTitle(route.routeLongName ?? route.displayName)
    }
}
