import DockerCore
import Foundation
@testable import RemoteDockerApp
import SwiftUI
import Testing

@MainActor
struct LogExplorerModelTests {
    @Test func invalidQueryKeepsThePreviousOne() {
        let model = LogExplorerModel()
        model.queryText = "level:error"
        model.applyQuery()
        #expect(model.query.text == "level:error")
        #expect(model.queryError == nil)

        model.queryText = "level:(error"
        model.applyQuery()
        #expect(model.queryError?.message == "Missing )")
        #expect(model.query.text == "level:error")
    }

    @Test func addingAFilterTwiceUpdatesIt() {
        let model = LogExplorerModel()
        model.addFilter(field: "service", value: "db", negated: false)
        model.addFilter(field: "service", value: "db", negated: true)
        #expect(model.filters == [LogFilter(field: "service", value: "db", negated: true)])
    }

    @Test func zoomRemembersTheRangeToReturnTo() {
        let model = LogExplorerModel()
        model.selectPreset(.last(3_600))
        model.zoom(to: Date(timeIntervalSince1970: 0), Date(timeIntervalSince1970: 60))
        #expect(model.timeRange == .between(Date(timeIntervalSince1970: 0), Date(timeIntervalSince1970: 60)))
        model.zoom(to: Date(timeIntervalSince1970: 10), Date(timeIntervalSince1970: 20))
        model.resetZoom()
        #expect(model.timeRange == .last(3_600))
    }

    @Test func choosingContainersStopsTheDefaultSelection() {
        let model = LogExplorerModel()
        model.toggle(containerID: "a")
        model.applyDefaultSelection(from: [])
        #expect(model.selectedContainerIDs == ["a"])
    }

    @Test func levelGroupsFoldDebugIntoOther() {
        #expect(LogLevelGroup(.fatal) == .error)
        #expect(LogLevelGroup(.debug) == .other)
        #expect(LogLevelGroup(.unknown) == .other)
    }

    @Test func histogramIntervalsReadNaturally() {
        #expect(LogHistogramSection.describe(interval: 0.5) == "500 ms")
        #expect(LogHistogramSection.describe(interval: 30) == "30 s")
        #expect(LogHistogramSection.describe(interval: 900) == "15 min")
        #expect(LogHistogramSection.describe(interval: 10_800) == "3 h")
    }
}
