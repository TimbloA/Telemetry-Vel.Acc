//
//  Models.swift
//  Telemetry Vel.Acc
//
//  Created by Adi Timblo on 26/03/2026.
//

import Foundation

// MARK: - Core Data Point

struct StrokeDataPoint: Identifiable, Codable {
    let id: Int               // index within stroke
    let time: Double          // seconds from stroke start
    let acceleration: Double  // m/s² (filtered, forward-axis)
    let velocity: Double      // m/s (complementary-filtered)
}

// MARK: - Per-Stroke Statistics

struct StrokeStats: Codable {
    let peakAcceleration: Double    // m/s²
    let minAcceleration: Double     // m/s²
    let strokeDuration: Double      // seconds
    let driveDuration: Double       // seconds (acceleration > 0)
    let recoveryDuration: Double    // seconds (acceleration <= 0)
    let driveRecoveryRatio: Double  // drive / recovery
    let strokeRate: Double?         // strokes/min, nil if first stroke
    let averageVelocity: Double     // m/s mean over stroke
    let peakVelocity: Double        // m/s max over stroke
}

// MARK: - Single Stroke Record

struct StrokeRecord: Identifiable, Codable {
    let id: UUID
    let index: Int                  // 1-based stroke number in session
    let points: [StrokeDataPoint]
    let stats: StrokeStats
    let timestamp: Date             // wall-clock time of stroke completion
}

// MARK: - App Role

enum AppRole: String, CaseIterable {
    case rower = "Row"
    case coach = "Coach"
}

// MARK: - Peer Message

struct PeerMessage: Codable {
    let livePoints: [StrokeDataPoint]?
    let completedStroke: StrokeRecord?
    let strokeCount: Int
}

// MARK: - Session Record

struct SessionRecord: Identifiable, Codable {
    let id: UUID
    let startDate: Date
    var endDate: Date?
    var name: String?               // user-defined label; nil falls back to formatted date
    var strokes: [StrokeRecord]

    var strokeCount: Int { strokes.count }

    var averageStrokeRate: Double? {
        let rates = strokes.compactMap(\.stats.strokeRate)
        guard !rates.isEmpty else { return nil }
        return rates.reduce(0, +) / Double(rates.count)
    }
}
