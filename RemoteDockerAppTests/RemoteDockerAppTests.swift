import DockerCore
import Foundation
@testable import RemoteDockerApp
import SwiftUI
import Testing

@MainActor
struct ContainerRowTests {
    private func summary(state: String, status: String = "Up 1 hour (unhealthy)", ports: String = "[]") throws -> ContainerSummary {
        let json = """
        {"Id":"0123456789abcdef","Names":["/api"],"Image":"acme/api:2.1","ImageID":"sha256:1","Command":"run","Created":1700000000,
         "Ports":\(ports),"Labels":{"com.docker.compose.project":"shop","com.docker.compose.service":"api"},
         "State":"\(state)","Status":"\(status)"}
        """
        return try JSONDecoder().decode(ContainerSummary.self, from: Data(json.utf8))
    }

    @Test func usageDrivesLabelsAndFractions() throws {
        let usage = ContainerResourceUsage(
            cpuPercent: 50,
            onlineCPUs: 4,
            memoryUsage: 449 << 20,
            memoryLimit: 2 << 30
        )
        let row = ContainerRow(summary: try summary(state: "running"), details: nil, usage: usage, isBusy: false)

        #expect(row.cpuLabel == "50.0%")
        #expect(abs((row.cpuFraction ?? 0) - 0.125) < 0.0001)  // 50% of one core on a 4-core host
        #expect(row.memoryLabel == "449Mi / 2.00Gi")
        #expect(row.health == .unhealthy)
    }

    @Test func rowsWithoutSamplesSortBelowZeroCPU() throws {
        let row = ContainerRow(summary: try summary(state: "exited", status: "Exited (0) 2 days ago"), details: nil, usage: nil, isBusy: false)
        #expect(row.cpuPercent < 0)
        #expect(row.cpuLabel == "—")
        #expect(row.memoryFraction == nil)
    }

    @Test func stoppedContainersHideStaleHealth() throws {
        let row = ContainerRow(summary: try summary(state: "exited"), details: nil, usage: nil, isBusy: false)
        #expect(row.health == .none)
    }

    @Test func filterMatchesNameImageComposeAndPorts() throws {
        let ports = #"[{"IP":"0.0.0.0","PrivatePort":80,"PublicPort":8080,"Type":"tcp"}]"#
        let row = ContainerRow(summary: try summary(state: "running", ports: ports), details: nil, usage: nil, isBusy: false)
        #expect(row.matches("API"))
        #expect(row.matches("acme 2.1"))
        #expect(row.matches("shop"))
        #expect(row.matches("8080"))
        #expect(!row.matches("postgres"))
    }

    @Test func statusFilter() {
        #expect(ContainerStatusFilter.running.includes(.paused))
        #expect(!ContainerStatusFilter.running.includes(.exited))
        #expect(ContainerStatusFilter.exited.includes(.created))
        #expect(ContainerStatusFilter.all.includes(.dead))
    }

    @Test func secretLookingEnvironmentNamesAreMasked() {
        #expect(ContainerDetailsTab.looksSecret("POSTGRES_PASSWORD"))
        #expect(ContainerDetailsTab.looksSecret("github_token"))
        #expect(!ContainerDetailsTab.looksSecret("PATH"))
    }
}

@MainActor
struct ANSIRenderingTests {
    @Test func rendersColorsAndHighlightsMatches() {
        let rendered = ANSIAttributedString.make(from: "\u{1B}[32mok\u{1B}[0m done")
        #expect(String(rendered.characters) == "ok done")

        let highlighted = ANSIAttributedString.highlight(rendered, matching: "DONE")
        let match = highlighted.range(of: "done")
        #expect(match.map { highlighted[$0].backgroundColor != nil } == true)
    }
}
