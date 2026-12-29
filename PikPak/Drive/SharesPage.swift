import SwiftUI

struct SharesPage: View {
    @ObservedObject var model: Workspace
    var body: some View { ShareCenter(model: model) }
}
