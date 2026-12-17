import Foundation
import Testing
@testable import FileManagerApp

/// 052 T002: the memory probe's debug actions do nothing unless the app runs a `FM_DEBUG_ACTIONS` script: no signal
/// is caught, no file is written.
@MainActor
@Suite struct DebugProbeTests {
    @Test func inertWithoutDebugActions() throws {
        let folder = try TempFolder()
        let marks = folder("marks.tsv"), objects = folder("objects.jsonl"), heap = folder("heap.tsv")
        // Files named, but no script: nothing installed.
        let environment = ["FM_DEBUG_MARKS": marks.path, "FM_DEBUG_OBJECTS": objects.path, "FM_DEBUG_HEAP": heap.path]
        #expect(DebugProbe.install(environment: environment) == false)
        #expect(DebugProbe.isInstalled == false)
        // Without the files' variables, the steps write nothing.
        DebugProbe.mark("x", environment: [:])
        DebugProbe.objects("x", environment: [:])
        #expect(!FileManager.default.fileExists(atPath: marks.path))
        #expect(!FileManager.default.fileExists(atPath: objects.path))
        #expect(!FileManager.default.fileExists(atPath: heap.path))
    }

    @Test func sampleLineReadsTheHeap() {
        let fields = DebugProbe.sampleLine().split(separator: "\t")
        #expect(fields.count == 5)
        #expect((UInt64(fields[2]) ?? 0) > 0)
    }
}
