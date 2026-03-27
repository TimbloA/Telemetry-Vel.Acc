//
//  ContentView.swift
//  Telemetry Vel.Acc
//
//  Created by Adi Timblo on 26/03/2026.
//

import SwiftUI
import Charts

// MARK: - View Mode

private enum ViewMode {
    case live       // recording — shows live + last completed
    case history    // stopped — browse current session strokes
    case playback   // reviewing a saved session
}

// MARK: - Content View

struct ContentView: View {
    @State private var motion = MotionManager()
    @State private var peer = PeerManager()
    @State private var appRole: AppRole = .rower
    @State private var viewMode: ViewMode = .live
    @State private var selectedStrokeIndex: Int = 0
    @State private var playbackSession: SessionRecord?
    @State private var showSessionList: Bool = false

    /// The session whose strokes we're browsing (live or playback).
    private var activeSession: SessionRecord? {
        if case .playback = viewMode { return playbackSession }
        return motion.currentSession
    }

    /// The stroke currently displayed in the chart (nil in live mode before first completion).
    private var selectedStroke: StrokeRecord? {
        guard let session = activeSession,
              !session.strokes.isEmpty,
              selectedStrokeIndex >= 0,
              selectedStrokeIndex < session.strokes.count
        else { return nil }
        return session.strokes[selectedStrokeIndex]
    }

    // MARK: - Coach helpers

    private var coachSelectedStroke: StrokeRecord? {
        guard !peer.receivedStrokes.isEmpty,
              selectedStrokeIndex >= 0,
              selectedStrokeIndex < peer.receivedStrokes.count
        else { return nil }
        return peer.receivedStrokes[selectedStrokeIndex]
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                let isLandscape = geo.size.width > geo.size.height

                if appRole == .coach {
                    if isLandscape {
                        HStack(spacing: 0) {
                            coachSidePanel
                                .frame(width: 170)
                            Divider()
                            coachChartArea
                        }
                    } else {
                        VStack(spacing: 0) {
                            coachHeaderBar
                            coachStatsBar
                            Divider()
                            coachChartArea
                        }
                    }
                } else {
                    if isLandscape {
                        HStack(spacing: 0) {
                            sidePanel
                                .frame(width: 170)
                            Divider()
                            mainChartArea
                        }
                    } else {
                        VStack(spacing: 0) {
                            headerBar
                            statsBar
                            Divider()
                            mainChartArea
                        }
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Picker("Role", selection: $appRole) {
                        ForEach(AppRole.allCases, id: \.self) { role in
                            Text(role.rawValue).tag(role)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 130)
                }
                if appRole == .rower {
                    ToolbarItem(placement: .topBarTrailing) {
                        HStack(spacing: 12) {
                            if peer.isConnected {
                                Image(systemName: "antenna.radiowaves.left.and.right")
                                    .foregroundStyle(.green)
                            }
                            Button {
                                showSessionList = true
                            } label: {
                                Image(systemName: "list.bullet")
                            }
                        }
                    }
                }
            }
            .sheet(isPresented: $showSessionList) {
                SessionListView(
                    sessions: motion.savedSessions,
                    onSelect: { session in
                        playbackSession = session
                        viewMode = .playback
                        selectedStrokeIndex = 0
                        showSessionList = false
                    },
                    onDelete: { id in
                        motion.deleteSession(id)
                    },
                    onRename: { id, name in
                        motion.renameSession(id, name: name)
                    }
                )
            }
            .onAppear {
                motion.loadSessions()
            }
            .onChange(of: appRole) { _, newRole in
                // Switch networking mode
                if newRole == .rower {
                    peer.stopAll()
                    motion.peerManager = nil
                } else {
                    motion.stop()
                    peer.startAsCoach()
                    selectedStrokeIndex = 0
                }
            }
            .onChange(of: motion.strokeCount) { _, _ in
                if let session = motion.currentSession {
                    selectedStrokeIndex = max(session.strokes.count - 1, 0)
                }
            }
            .onChange(of: motion.isRunning) { _, running in
                if running {
                    viewMode = .live
                    // Start advertising to coach
                    motion.peerManager = peer
                    peer.startAsRower()
                } else {
                    viewMode = .history
                    peer.stopAll()
                    motion.peerManager = nil
                    if let session = motion.currentSession {
                        selectedStrokeIndex = max(session.strokes.count - 1, 0)
                    }
                }
            }
            .onChange(of: peer.receivedStrokeCount) { _, _ in
                // Auto-advance coach view to latest stroke
                if appRole == .coach && !peer.receivedStrokes.isEmpty {
                    selectedStrokeIndex = peer.receivedStrokes.count - 1
                }
            }
        }
    }

    // MARK: - Rower: Landscape Side Panel

    private var sidePanel: some View {
        VStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Vel / Acc")
                    .font(.headline)
                if motion.strokeCount > 0 || viewMode == .playback {
                    let total = activeSession?.strokes.count ?? 0
                    Text("Stroke \(selectedStrokeIndex + 1)/\(total)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Divider()

            statsContent
                .frame(maxWidth: .infinity, alignment: .leading)

            Spacer()

            recordButton
                .padding(.bottom, 8)
        }
        .padding()
    }

    // MARK: - Rower: Portrait Header

    private var headerBar: some View {
        HStack {
            VStack(alignment: .leading) {
                Text("Vel / Acc")
                    .font(.title2.bold())
                if motion.strokeCount > 0 || viewMode == .playback {
                    let total = activeSession?.strokes.count ?? 0
                    Text("Stroke \(selectedStrokeIndex + 1)/\(total)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            recordButton
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    // MARK: - Record Button

    private var recordButton: some View {
        Group {
            if viewMode == .playback {
                Button("Close") {
                    playbackSession = nil
                    viewMode = motion.currentSession != nil ? .history : .live
                }
                .buttonStyle(.bordered)
            } else {
                Button {
                    if motion.isRunning {
                        motion.stop()
                    } else {
                        motion.start()
                    }
                } label: {
                    Text(motion.isRunning ? "Stop" : "Start")
                        .fontWeight(.semibold)
                }
                .buttonStyle(.borderedProminent)
                .tint(motion.isRunning ? .red : .green)
            }
        }
    }

    // MARK: - Rower: Stats Bar

    private var statsBar: some View {
        Group {
            if let stats = selectedStroke?.stats ?? motion.lastCompletedStroke?.stats {
                statsScrollView(stats)
            }
        }
    }

    private func statsScrollView(_ stats: StrokeStats) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 20) {
                statItem("Peak", String(format: "%.1f", stats.peakAcceleration), "m/s²")
                statItem("Rate", stats.strokeRate.map { String(format: "%.0f", $0) } ?? "--", "spm")
                statItem("D:R", String(format: "%.2f", stats.driveRecoveryRatio), "")
                statItem("Avg Vel", String(format: "%.2f", stats.averageVelocity), "m/s")
            }
            .padding(.horizontal)
            .padding(.vertical, 6)
        }
    }

    private var statsContent: some View {
        Group {
            if let stats = selectedStroke?.stats ?? motion.lastCompletedStroke?.stats {
                statsRows(stats)
            } else {
                Text("No stats yet")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func statsRows(_ stats: StrokeStats) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            statRow("Peak", String(format: "%.1f", stats.peakAcceleration), "m/s²")
            statRow("Rate", stats.strokeRate.map { String(format: "%.0f", $0) } ?? "--", "spm")
            statRow("D:R", String(format: "%.2f", stats.driveRecoveryRatio), "")
            statRow("Avg Vel", String(format: "%.2f", stats.averageVelocity), "m/s")
        }
    }

    // MARK: - Rower: Main Chart Area

    private var mainChartArea: some View {
        VStack(spacing: 0) {
            if viewMode == .live {
                liveChartContent
            } else {
                historyChartContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Live Chart

    private var liveChartContent: some View {
        Group {
            if motion.currentStrokePoints.isEmpty
                && motion.lastCompletedStroke == nil
            {
                ContentUnavailableView {
                    Label("No Stroke Data", systemImage: "waveform.path")
                } description: {
                    if motion.isRunning {
                        Text("Recording\u{2026} Start rowing to detect the first stroke.")
                    } else {
                        Text("Mount the phone in any orientation, tap Start, and begin rowing.")
                    }
                }
            } else {
                liveChart
                    .padding()
            }
        }
    }

    private var liveChart: some View {
        Chart {
            if let prev = motion.lastCompletedStroke {
                ForEach(prev.points) { pt in
                    LineMark(
                        x: .value("Time", pt.time),
                        y: .value("Value", pt.velocity),
                        series: .value("Series", "Prev Vel")
                    )
                    .foregroundStyle(Color.blue.opacity(0.25))
                    .interpolationMethod(.catmullRom)
                }
                ForEach(prev.points) { pt in
                    LineMark(
                        x: .value("Time", pt.time),
                        y: .value("Value", pt.acceleration),
                        series: .value("Series", "Prev Acc")
                    )
                    .foregroundStyle(Color.red.opacity(0.25))
                    .interpolationMethod(.catmullRom)
                }
            }

            ForEach(motion.currentStrokePoints) { pt in
                LineMark(
                    x: .value("Time", pt.time),
                    y: .value("Value", pt.velocity),
                    series: .value("Series", "Velocity (m/s)")
                )
                .foregroundStyle(by: .value("Metric", "Velocity (m/s)"))
                .interpolationMethod(.catmullRom)
            }
            ForEach(motion.currentStrokePoints) { pt in
                LineMark(
                    x: .value("Time", pt.time),
                    y: .value("Value", pt.acceleration),
                    series: .value("Series", "Acceleration (m/s²)")
                )
                .foregroundStyle(by: .value("Metric", "Acceleration (m/s²)"))
                .interpolationMethod(.catmullRom)
            }
        }
        .chartForegroundStyleScale([
            "Velocity (m/s)": Color.blue,
            "Acceleration (m/s²)": Color.red
        ])
        .chartXAxisLabel("Time (s)")
        .chartLegend(position: .top)
    }

    // MARK: - History / Playback Chart

    private var historyChartContent: some View {
        Group {
            let strokes = activeSession?.strokes ?? []
            if strokes.isEmpty {
                ContentUnavailableView(
                    "No Strokes",
                    systemImage: "waveform.path",
                    description: Text("This session has no recorded strokes.")
                )
            } else {
                TabView(selection: $selectedStrokeIndex) {
                    ForEach(Array(strokes.enumerated()), id: \.element.id) { index, stroke in
                        strokeChart(for: stroke)
                            .padding()
                            .tag(index)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .automatic))
            }
        }
    }

    // MARK: - Coach: Header

    private var coachHeaderBar: some View {
        HStack {
            VStack(alignment: .leading) {
                Text("Coach View")
                    .font(.title2.bold())
                HStack(spacing: 6) {
                    Circle()
                        .fill(peer.isConnected ? .green : .orange)
                        .frame(width: 8, height: 8)
                    if let name = peer.connectedPeerName {
                        Text(name)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Searching\u{2026}")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Spacer()
            if peer.receivedStrokeCount > 0 {
                Text("Stroke \(selectedStrokeIndex + 1)/\(peer.receivedStrokes.count)")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    // MARK: - Coach: Side Panel (landscape)

    private var coachSidePanel: some View {
        VStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Coach View")
                    .font(.headline)
                HStack(spacing: 6) {
                    Circle()
                        .fill(peer.isConnected ? .green : .orange)
                        .frame(width: 8, height: 8)
                    Text(peer.connectedPeerName ?? "Searching\u{2026}")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Divider()

            if let stats = coachSelectedStroke?.stats ?? peer.receivedLastStroke?.stats {
                statsRows(stats)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text("No stats yet")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()
        }
        .padding()
    }

    // MARK: - Coach: Stats Bar

    private var coachStatsBar: some View {
        Group {
            if let stats = coachSelectedStroke?.stats ?? peer.receivedLastStroke?.stats {
                statsScrollView(stats)
            }
        }
    }

    // MARK: - Coach: Chart Area

    private var coachChartArea: some View {
        VStack(spacing: 0) {
            if !peer.isConnected {
                ContentUnavailableView {
                    Label("Not Connected", systemImage: "antenna.radiowaves.left.and.right.slash")
                } description: {
                    Text("Looking for a nearby rower. Make sure the rower has started recording.")
                }
            } else if peer.receivedStrokePoints.isEmpty && peer.receivedLastStroke == nil {
                ContentUnavailableView {
                    Label("Waiting for Data", systemImage: "waveform.path")
                } description: {
                    Text("Connected to \(peer.connectedPeerName ?? "rower"). Waiting for stroke data\u{2026}")
                }
            } else if !peer.receivedStrokes.isEmpty {
                // Show history with swipe when completed strokes exist
                TabView(selection: $selectedStrokeIndex) {
                    ForEach(Array(peer.receivedStrokes.enumerated()), id: \.element.id) { index, stroke in
                        coachStrokeChart(
                            stroke: stroke,
                            livePoints: index == peer.receivedStrokes.count - 1
                                ? peer.receivedStrokePoints : []
                        )
                        .padding()
                        .tag(index)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .automatic))
            } else {
                // Only live points, no completed stroke yet
                coachLiveOnlyChart
                    .padding()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var coachLiveOnlyChart: some View {
        Chart {
            ForEach(peer.receivedStrokePoints) { pt in
                LineMark(
                    x: .value("Time", pt.time),
                    y: .value("Value", pt.velocity),
                    series: .value("Series", "Velocity (m/s)")
                )
                .foregroundStyle(by: .value("Metric", "Velocity (m/s)"))
                .interpolationMethod(.catmullRom)
            }
            ForEach(peer.receivedStrokePoints) { pt in
                LineMark(
                    x: .value("Time", pt.time),
                    y: .value("Value", pt.acceleration),
                    series: .value("Series", "Acceleration (m/s²)")
                )
                .foregroundStyle(by: .value("Metric", "Acceleration (m/s²)"))
                .interpolationMethod(.catmullRom)
            }
        }
        .chartForegroundStyleScale([
            "Velocity (m/s)": Color.blue,
            "Acceleration (m/s²)": Color.red
        ])
        .chartXAxisLabel("Time (s)")
        .chartLegend(position: .top)
    }

    private func coachStrokeChart(
        stroke: StrokeRecord,
        livePoints: [StrokeDataPoint]
    ) -> some View {
        Chart {
            // Completed stroke — faded if live points are building
            let opacity: Double = livePoints.isEmpty ? 1.0 : 0.25
            ForEach(stroke.points) { pt in
                LineMark(
                    x: .value("Time", pt.time),
                    y: .value("Value", pt.velocity),
                    series: .value("Series", "Prev Vel")
                )
                .foregroundStyle(Color.blue.opacity(opacity))
                .interpolationMethod(.catmullRom)
            }
            ForEach(stroke.points) { pt in
                LineMark(
                    x: .value("Time", pt.time),
                    y: .value("Value", pt.acceleration),
                    series: .value("Series", "Prev Acc")
                )
                .foregroundStyle(Color.red.opacity(opacity))
                .interpolationMethod(.catmullRom)
            }

            // Live building stroke — bright (only on latest page)
            if !livePoints.isEmpty {
                ForEach(livePoints) { pt in
                    LineMark(
                        x: .value("Time", pt.time),
                        y: .value("Value", pt.velocity),
                        series: .value("Series", "Velocity (m/s)")
                    )
                    .foregroundStyle(by: .value("Metric", "Velocity (m/s)"))
                    .interpolationMethod(.catmullRom)
                }
                ForEach(livePoints) { pt in
                    LineMark(
                        x: .value("Time", pt.time),
                        y: .value("Value", pt.acceleration),
                        series: .value("Series", "Acceleration (m/s²)")
                    )
                    .foregroundStyle(by: .value("Metric", "Acceleration (m/s²)"))
                    .interpolationMethod(.catmullRom)
                }
            }
        }
        .chartForegroundStyleScale([
            "Velocity (m/s)": Color.blue,
            "Acceleration (m/s²)": Color.red
        ])
        .chartXAxisLabel("Time (s)")
        .chartLegend(position: .top)
    }

    // MARK: - Shared chart builder

    private func strokeChart(for stroke: StrokeRecord) -> some View {
        Chart {
            ForEach(stroke.points) { pt in
                LineMark(
                    x: .value("Time", pt.time),
                    y: .value("Value", pt.velocity),
                    series: .value("Series", "Velocity (m/s)")
                )
                .foregroundStyle(by: .value("Metric", "Velocity (m/s)"))
                .interpolationMethod(.catmullRom)
            }
            ForEach(stroke.points) { pt in
                LineMark(
                    x: .value("Time", pt.time),
                    y: .value("Value", pt.acceleration),
                    series: .value("Series", "Acceleration (m/s²)")
                )
                .foregroundStyle(by: .value("Metric", "Acceleration (m/s²)"))
                .interpolationMethod(.catmullRom)
            }
        }
        .chartForegroundStyleScale([
            "Velocity (m/s)": Color.blue,
            "Acceleration (m/s²)": Color.red
        ])
        .chartXAxisLabel("Time (s)")
        .chartLegend(position: .top)
    }

    // MARK: - Stat Helpers

    private func statItem(_ label: String, _ value: String, _ unit: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.headline.monospacedDigit())
            Text(unit.isEmpty ? label : "\(label) \(unit)")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private func statRow(_ label: String, _ value: String, _ unit: String) -> some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.subheadline.monospacedDigit().bold())
            if !unit.isEmpty {
                Text(unit)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Session List View

private struct SessionListView: View {
    let sessions: [SessionRecord]
    let onSelect: (SessionRecord) -> Void
    let onDelete: (UUID) -> Void
    let onRename: (UUID, String) -> Void

    @State private var renamingSession: SessionRecord?
    @State private var renameText: String = ""

    var body: some View {
        NavigationStack {
            Group {
                if sessions.isEmpty {
                    ContentUnavailableView(
                        "No Sessions",
                        systemImage: "tray",
                        description: Text("Completed sessions will appear here.")
                    )
                } else {
                    List {
                        ForEach(sessions) { session in
                            Button { onSelect(session) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(session.name ?? session.startDate.formatted(
                                        date: .abbreviated,
                                        time: .shortened
                                    ))
                                    .font(.headline)

                                    // Always show the recorded date when a custom name is set
                                    if session.name != nil {
                                        Text(session.startDate.formatted(
                                            date: .abbreviated,
                                            time: .shortened
                                        ))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    }

                                    HStack(spacing: 12) {
                                        Label(
                                            "\(session.strokeCount) strokes",
                                            systemImage: "waveform.path"
                                        )
                                        if let rate = session.averageStrokeRate {
                                            Label(
                                                String(format: "%.0f spm", rate),
                                                systemImage: "metronome"
                                            )
                                        }
                                        if let end = session.endDate {
                                            let dur = end.timeIntervalSince(session.startDate)
                                            Label(
                                                formatDuration(dur),
                                                systemImage: "clock"
                                            )
                                        }
                                    }
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                }
                            }
                            .tint(.primary)
                            .swipeActions(edge: .leading) {
                                Button {
                                    renameText = session.name ?? ""
                                    renamingSession = session
                                } label: {
                                    Label("Rename", systemImage: "pencil")
                                }
                                .tint(.blue)
                            }
                        }
                        .onDelete { offsets in
                            offsets.forEach { onDelete(sessions[$0].id) }
                        }
                    }
                }
            }
            .navigationTitle("Sessions")
            .navigationBarTitleDisplayMode(.inline)
            .alert("Rename Session", isPresented: .init(
                get: { renamingSession != nil },
                set: { if !$0 { renamingSession = nil } }
            )) {
                TextField("Session name", text: $renameText)
                Button("Save") {
                    if let id = renamingSession?.id {
                        onRename(id, renameText)
                    }
                    renamingSession = nil
                }
                Button("Cancel", role: .cancel) {
                    renamingSession = nil
                }
            } message: {
                if let session = renamingSession {
                    Text(session.startDate.formatted(date: .abbreviated, time: .shortened))
                }
            }
        }
    }

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let mins = Int(seconds) / 60
        let secs = Int(seconds) % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

// MARK: - Preview

#Preview {
    ContentView()
}
