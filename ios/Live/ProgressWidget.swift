import ActivityKit
import SwiftUI
import WidgetKit

struct UploadStatus: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        let count:Int
        let percent:Int
    }
}

#if LIVE_WIDGET
@main struct ProgressWidget: Widget {
    var body:some WidgetConfiguration {
        ActivityConfiguration(for:UploadStatus.self) { context in
            VStack(alignment:.leading) {
                Label("轻盘 · 正在上传 \(context.state.count) 项",systemImage:"icloud.and.arrow.up")
                ProgressView(value:Double(context.state.percent),total:100)
            }.padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Text("轻盘上传") }
                DynamicIslandExpandedRegion(.trailing) { Text("\(context.state.count) 项") }
                DynamicIslandExpandedRegion(.bottom) { ProgressView(value:Double(context.state.percent),total:100) }
            } compactLeading: { Image(systemName:"arrow.up.circle") }
              compactTrailing: { Text("\(context.state.percent)%") }
              minimal: { Image(systemName:"arrow.up.circle") }
        }
    }
}
#else
extension Transfers {
    func updateLive() {
        let activeJobs = jobs.filter { !$0.paused && $0.error == nil && $0.account == account }
        let bytes = activeJobs.reduce(0){$0+$1.size}
        let sent = activeJobs.reduce(0){$0+$1.offset}
        let state = UploadStatus.ContentState(count:activeJobs.count,percent:Int(100*Double(sent)/Double(max(1,bytes))))
        let content = ActivityContent(state:state,staleDate:Date().addingTimeInterval(900))
        let current = Activity<UploadStatus>.activities
        if !defaults.bool(forKey:"showLive") || activeJobs.isEmpty {
            for item in current { Task { await item.end(nil,dismissalPolicy:.immediate) } }
        } else if let item = current.first {
            Task { await item.update(content) }
        } else if ActivityAuthorizationInfo().areActivitiesEnabled {
            _ = try? Activity.request(attributes:UploadStatus(),content:content,pushType:nil)
        }
    }
}
#endif
