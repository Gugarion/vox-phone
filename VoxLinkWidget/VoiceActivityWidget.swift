import SwiftUI
import WidgetKit

@main
struct VoxLinkWidgets: WidgetBundle {
    var body: some Widget { VoiceActivityWidget() }
}

struct VoiceActivityWidget: Widget {
    var body: some WidgetConfiguration { EmptyWidgetConfiguration() }
}
