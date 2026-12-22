//
//  DragSelectionPolicyTests.swift
//  MarkdownEngineTests
//

@testable import MarkdownEngineCore
import Testing

@Suite("DragSelectionPolicy")
struct DragSelectionPolicyTests {
    @Test(arguments: [(Duration.milliseconds(20), 50), (nil, 0), (nil, -1), (nil, .infinity), (nil, .nan)])
    func ticksOnlyAtAUsableRate(interval: Duration?, ticksPerSecond: Double) {
        #expect(DragSelectionPolicy(ticksPerSecond: ticksPerSecond).tickInterval == interval)
    }
}
