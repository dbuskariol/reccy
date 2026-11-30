import AVKit
import Combine
import AppKit
import SwiftUI

struct EditorView: View {
    @Environment(\.undoManager) private var undoManager
    @EnvironmentObject private var coordinator: CaptureCoordinator
    @EnvironmentObject private var editor: TimelineEditorController
    @EnvironmentObject private var transcription: TranscriptionController
    @EnvironmentObject private var navigation: AppNavigationModel
    @State private var exportSource: ExportSource?
    @State private var exportError: String?
    @State private var showsTranscript = false
    @State private var inspectorMode = EditorInspectorMode.transcript
    @State private var transcriptSearch = ""
    @State private var transcriptCorrection: ProjectedTranscriptSegment?
    @State private var confirmsCaptionReplacement = false
    @State private var showsVoiceoverInputPopover = false
    @State private var playbackSyncTask: Task<Void, Never>?
    @State private var programmaticScrollResetTask: Task<Void, Never>?
    @State private var timelineVerticalScrollOffset: CGFloat = 0
    @State private var timelineHorizontalScrollPosition = ScrollPosition(idType: UUID.self)
    @State private var timelineHorizontalMetrics = TimelineHorizontalMetrics()
    @State private var timelineHorizontalScrollPhase: ScrollPhase = .idle
    @State private var timelineFollowSuppressedUntil = Date.distantPast
    @State private var previousObservedPlayhead: TimeInterval = 0
    @State private var isProgrammaticTimelineScroll = false
    @State private var confirmsClipDeletion = false
    @State private var confirmsRippleDeletion = false

    private let trackHeaderWidth: CGFloat = 176
    private let rulerHeight: CGFloat = 32
    private let laneHeight: CGFloat = 68
    private let timelineToolbarControlSize: CGFloat = 34

    var body: some View {
        Group {
            if editor.isLoading {
                ProgressView("Preparing editor…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let project = editor.project {
                editorWorkspace(project)
            } else {
                WorkspaceEmptyState(
                    "Open a Recording",
                    systemImage: "timeline.selection",
                    description: "Choose Edit in the Library to create a non-destructive project.",
                    actionTitle: "Open Library"
                ) {
                    navigation.section = .library
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Editor")
        .toolbar {
            ToolbarSpacer(.flexible)
            ToolbarItemGroup(placement: .primaryAction) {
                saveProjectToolbarButton
                exportToolbarButton
            }
        }
        .sheet(item: $exportSource) { source in
            ExportSheet(source: source)
        }
        .sheet(item: $transcriptCorrection) { segment in
            TranscriptCorrectionSheet(segment: segment) { text in
                transcription.correctSegment(
                    mediaURL: segment.mediaURL,
                    sourceTrackID: segment.sourceTrackID,
                    role: segment.role,
                    segmentID: segment.sourceSegmentID,
                    text: text
                )
            }
        }
        .onAppear {
            editor.connectUndoManager(undoManager)
            editor.refreshVoiceoverInputDevices()
            loadProjectTranscripts()
        }
        .onChange(of: editor.project) { _, _ in loadProjectTranscripts() }
        .onDisappear {
            playbackSyncTask?.cancel()
            playbackSyncTask = nil
            programmaticScrollResetTask?.cancel()
            programmaticScrollResetTask = nil
        }
        .alert("Export Failed", isPresented: Binding(
            get: { exportError != nil },
            set: { if !$0 { exportError = nil } }
        )) {
            Button("OK") { exportError = nil }
        } message: {
            Text(exportError ?? "Unknown error")
        }
        .alert(
            editor.canResetUnsupportedProject ? "Reset Editor Project?" : "Editor Couldn’t Apply Change",
            isPresented: Binding(
                get: { editor.errorMessage != nil },
                set: { if !$0 { editor.dismissError() } }
            )
        ) {
            if editor.canResetUnsupportedProject {
                Button("Reset Project", role: .destructive) {
                    Task { await editor.resetUnsupportedProject() }
                }
                Button("Cancel", role: .cancel) { editor.dismissError() }
            } else {
                Button("OK") { editor.dismissError() }
            }
        } message: {
            Text(editor.errorMessage ?? "Unknown error")
        }
        .alert(deleteConfirmationTitle, isPresented: $confirmsClipDeletion) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                editor.deleteSelection()
            }
        } message: {
            Text(deleteConfirmationMessage)
        }
        .alert("Delete Time Across All Tracks?", isPresented: $confirmsRippleDeletion) {
            Button("Cancel", role: .cancel) {}
            Button("Delete and Close Gap", role: .destructive) {
                editor.rippleDeleteSelection()
            }
        } message: {
            Text("This deletes the selected clip’s time range from every track and shifts later clips earlier. It does not just remove empty space. Source media stays unchanged, and you can undo the edit.")
        }
        .alert("Reset All Edits?", isPresented: $editor.confirmsResetEdits) {
            Button("Cancel", role: .cancel) {}
            Button("Reset Edits", role: .destructive) {
                Task { await editor.resetProjectEdits() }
            }
        } message: {
            Text("This restores the original recording’s tracks. Your previous edit decisions are backed up inside the project, and all source, imported, and voiceover media is kept. You can undo this reset until you close the project.")
        }
    }

    private func editorWorkspace(_ project: TimelineProject) -> some View {
        Group {
            if showsTranscript {
                ReccySplitView(
                    axis: .horizontal,
                    autosaveName: "editor.workspace-inspector",
                    initialFraction: 0.72,
                    firstMinimum: 460,
                    secondMinimum: 280,
                    secondMaximum: 520,
                    firstPaneName: "editor workspace",
                    secondPaneName: "transcript inspector",
                    first: { editorCore(project) },
                    second: {
                        Group {
                            switch inspectorMode {
                            case .transcript:
                                transcriptPanel(project)
                            case .captions:
                                captionPanel(project)
                            case .video:
                                videoAdjustmentPanel()
                            }
                        }
                    }
                )
            } else {
                editorCore(project)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onReceive(editor.player.publisher(for: \.timeControlStatus)) { status in
            updatePlaybackSync(for: status)
        }
    }

    private func updatePlaybackSync(for status: AVPlayer.TimeControlStatus) {
        playbackSyncTask?.cancel()
        playbackSyncTask = nil
        guard status == .playing else { return }

        playbackSyncTask = Task { @MainActor in
            while !Task.isCancelled, editor.player.timeControlStatus == .playing {
                editor.syncPlayheadFromPlayer()
                do {
                    try await Task.sleep(for: .milliseconds(100))
                } catch {
                    return
                }
            }
        }
    }

    private func editorCore(_ project: TimelineProject) -> some View {
        ReccySplitView(
            axis: .vertical,
            autosaveName: "editor.preview-timeline",
            initialFraction: 0.56,
            firstMinimum: 250,
            secondMinimum: 285,
            firstPaneName: "video preview",
            secondPaneName: "timeline",
            first: { previewPane(project) },
            second: { timelinePane(project) }
        )
    }

    private func previewPane(_ project: TimelineProject) -> some View {
        VStack(spacing: 0) {
            ZStack {
                if project.hasMedia {
                    NativeVideoPlayer(player: editor.player)
                        .background(.black)
                } else {
                    ContentUnavailableView {
                        Label("No Clips in Timeline", systemImage: "timeline.selection")
                    } description: {
                        Text("Your source recording is unchanged. Undo the deletion, import media, or reset edits to restore the original tracks.")
                    } actions: {
                        Button("Reset Edits…") { editor.requestResetEdits() }
                            .disabled(!editor.canResetProjectEdits)
                    }
                }

                if editor.previewRenderSize.width > 0,
                   editor.previewRenderSize.height > 0
                {
                    ForEach(editor.activeOverlayVideoClips) { clip in
                        VideoOverlayManipulator(
                            clip: clip,
                            renderSize: editor.previewRenderSize,
                            isSelected: editor.selectedClipID == clip.id,
                            onSelect: {
                                guard editor.selectedClipID != clip.id else { return }
                                editor.select(clip, at: editor.playhead)
                            },
                            onCommit: { layout in
                                editor.setVideoLayout(layout, clipID: clip.id)
                            },
                            onReset: {
                                editor.resetVideoLayout(clipID: clip.id)
                            }
                        )
                    }
                }

                if project.hasMedia, let captionTrack = project.captionTrack {
                    TimelineCaptionOverlay(
                        track: captionTrack,
                        time: editor.playhead,
                        renderSize: editor.previewRenderSize
                    )
                    .allowsHitTesting(false)
                    .zIndex(2)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(.separator.opacity(0.45), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            transportBar(project)
        }
    }

    private func transportBar(_ project: TimelineProject) -> some View {
        HStack(spacing: 10) {
            transportButton("gobackward.5", help: "Back 5 seconds") {
                editor.seekBy(-5)
            }
            transportButton("backward.frame.fill", help: "Previous frame") {
                editor.stepFrames(-1)
            }

            Button {
                editor.playPause()
            } label: {
                Image(systemName: editor.isPlaying ? "pause.fill" : "play.fill")
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .clipShape(Circle())
            .reccyAccessibleControl(
                editor.isPlaying ? "Pause" : "Play",
                help: editor.isPlaying ? "Pause (Space)" : "Play (Space)"
            )
            .keyboardShortcut(.space, modifiers: [])

            transportButton("forward.frame.fill", help: "Next frame") {
                editor.stepFrames(1)
            }
            transportButton("goforward.5", help: "Forward 5 seconds") {
                editor.seekBy(5)
            }

            Divider()
                .frame(height: 22)

            Text(timecode(editor.playhead, includeFrames: true))
                .font(.body.monospacedDigit().weight(.semibold))
            Text("/ \(timecode(project.duration))")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)

            Spacer()

            transportButton(
                "photo.badge.checkmark",
                help: "Use Current Frame as Poster"
            ) {
                editor.useCurrentFrameAsPoster()
                if let sourceURL = editor.sourceRecordingURL,
                   let item = coordinator.library.recordings.first(where: { $0.url == sourceURL })
                {
                    Task { await coordinator.library.refreshThumbnail(for: item) }
                }
            }
            .help("Use this composed frame for previews throughout Reccy")

            if editor.isRebuilding {
                ProgressView()
                    .controlSize(.small)
                Text("Updating preview")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(.bar)
        .disabled(!editor.hasTimelineMedia)
    }

    private func transportButton(
        _ systemImage: String,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .frame(width: 19, height: 19)
        }
        .buttonStyle(.borderless)
        .controlSize(.large)
        .reccyAccessibleControl(help)
    }

    private func timelinePane(_ project: TimelineProject) -> some View {
        VStack(spacing: 0) {
            timelineToolbar
            Divider()

            GeometryReader { geometry in
                let paddingDuration = max(4, 480 / max(editor.pixelsPerSecond, 1))
                let canvasDuration = max(project.duration + paddingDuration, 12)
                let trackWidth = canvasDuration * editor.pixelsPerSecond
                let rowsHeight = timelineRowsHeight(project)
                let visibleRowsHeight = max(geometry.size.height - rulerHeight - 1, 0)
                let maximumVerticalOffset = max(rowsHeight - visibleRowsHeight, 0)
                let timelineViewportWidth = max(geometry.size.width - trackHeaderWidth - 1, 0)

                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        Text("TRACKS")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .frame(height: rulerHeight)

                        Divider()

                        GeometryReader { _ in
                            trackHeaderRows(project)
                                .frame(
                                    width: trackHeaderWidth,
                                    height: rowsHeight,
                                    alignment: .top
                                )
                                .offset(
                                    y: -min(
                                        max(timelineVerticalScrollOffset, 0),
                                        maximumVerticalOffset
                                    )
                                )
                        }
                        .clipped()
                    }
                    .frame(width: trackHeaderWidth)
                    .background(.bar.opacity(0.72))

                    Divider()

                    ScrollView(.horizontal) {
                        VStack(spacing: 0) {
                            ZStack(alignment: .topLeading) {
                                ruler(width: trackWidth, duration: canvasDuration)

                                TimelinePlayhead()
                                    .frame(height: rulerHeight)
                                    .offset(x: editor.playhead * editor.pixelsPerSecond - 5)
                                    .allowsHitTesting(false)
                                    .zIndex(20)
                            }
                            .frame(width: trackWidth, height: rulerHeight, alignment: .topLeading)

                            Divider()

                            ScrollView(.vertical) {
                                timelineTrackRows(
                                    project,
                                    trackWidth: trackWidth,
                                    rowsHeight: rowsHeight
                                )
                            }
                            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                                max(0, geometry.contentOffset.y + geometry.contentInsets.top)
                            } action: { _, offset in
                                timelineVerticalScrollOffset = offset
                            }
                            .frame(height: visibleRowsHeight, alignment: .topLeading)
                            .scrollIndicators(.visible)
                        }
                        .frame(width: trackWidth, height: geometry.size.height, alignment: .topLeading)
                        .coordinateSpace(name: "timelineCanvas")
                    }
                    .scrollPosition($timelineHorizontalScrollPosition)
                    .onScrollGeometryChange(for: TimelineHorizontalMetrics.self) { geometry in
                        TimelineHorizontalMetrics(
                            offset: max(0, geometry.visibleRect.minX),
                            viewportWidth: geometry.visibleRect.width
                        )
                    } action: { _, metrics in
                        timelineHorizontalMetrics = metrics
                    }
                    .onScrollPhaseChange { _, phase in
                        timelineHorizontalScrollPhase = phase
                        if !isProgrammaticTimelineScroll,
                           phase == .tracking || phase == .interacting || phase == .decelerating
                        {
                            suppressTimelineFollowing(for: 1.5)
                        }
                    }
                    .onChange(of: editor.playhead) { oldValue, newValue in
                        followPlayheadIfNeeded(from: oldValue, to: newValue, trackWidth: trackWidth)
                    }
                    .onChange(of: editor.pixelsPerSecond) { _, _ in
                        keepPlayheadVisibleAfterZoom(trackWidth: trackWidth)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .scrollIndicators(.visible)
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .onAppear {
                    editor.updateTimelineViewport(width: timelineViewportWidth)
                    previousObservedPlayhead = editor.playhead
                }
                .onChange(of: timelineViewportWidth) { _, width in
                    editor.updateTimelineViewport(width: width)
                }
                .onChange(of: project.duration) { _, _ in
                    editor.updateTimelineViewport(width: timelineViewportWidth)
                }
            }
            .background(Color(nsColor: .controlBackgroundColor))
            .background {
                TimelineSelectionCommandResponder(onSelectAll: editor.selectAllClips)
                    .accessibilityHidden(true)
            }
        }
    }

    private func timelineRowsHeight(_ project: TimelineProject) -> CGFloat {
        CGFloat(project.lanes.count + 2) * (laneHeight + 1)
    }

    private func trackHeaderRows(_ project: TimelineProject) -> some View {
        VStack(spacing: 0) {
            ForEach(project.lanes) { lane in
                laneHeader(lane)
                    .frame(height: laneHeight)
                Divider()
            }

            mouseFollowZoomLaneHeader(project.mouseFollowZoomTrack)
                .frame(height: laneHeight)
            Divider()

            captionLaneHeader(project.captionTrack)
                .frame(height: laneHeight)
            Divider()
        }
    }

    private func laneHeader(_ lane: TimelineLane) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                Image(systemName: lane.kind.systemImage)
                    .foregroundStyle(laneColor(lane.kind))
                    .accessibilityHidden(true)
                Text(lane.name)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }

            if lane.kind.isAudio {
                HStack(spacing: 7) {
                    Button {
                        editor.toggleMute(laneID: lane.id)
                    } label: {
                        Image(systemName: lane.isMuted ? "speaker.slash.fill" : "speaker.wave.1.fill")
                            .frame(width: 16)
                    }
                    .buttonStyle(.borderless)
                    .reccyAccessibleControl(lane.isMuted ? "Unmute \(lane.name)" : "Mute \(lane.name)")

                    Slider(
                        value: Binding(
                            get: { lane.volume },
                            set: { editor.setVolume($0, laneID: lane.id) }
                        ),
                        in: 0...2
                    )
                    .controlSize(.small)
                    .accessibilityLabel("\(lane.name) volume")
                }
            }
        }
        .padding(.horizontal, 12)
    }

    private func captionLaneHeader(_ track: TimelineCaptionTrack?) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                Image(systemName: "captions.bubble.fill")
                    .foregroundStyle(.indigo)
                    .accessibilityHidden(true)
                Text("Captions")
                    .font(.caption.weight(.semibold))
                Spacer(minLength: 0)
            }

            HStack(spacing: 8) {
                if let track {
                    Button {
                        editor.setCaptionsVisible(!track.isVisible)
                    } label: {
                        Image(systemName: track.isVisible ? "eye.fill" : "eye.slash.fill")
                            .frame(width: 16, height: 16)
                    }
                    .buttonStyle(.borderless)
                    .reccyAccessibleControl(track.isVisible ? "Hide Captions" : "Show Captions")
                }

                Button {
                    addCaptionAtPlayhead()
                } label: {
                    Image(systemName: "plus")
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.borderless)
                .reccyAccessibleControl("Add Caption at Playhead")

                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 12)
    }

    private func mouseFollowZoomLaneHeader(_ track: MouseFollowZoomTrack?) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                Image(systemName: "cursorarrow.motionlines")
                    .foregroundStyle(.purple)
                    .accessibilityHidden(true)
                Text("Mouse Zoom")
                    .font(.caption.weight(.semibold))
                Spacer(minLength: 0)
            }

            HStack(spacing: 8) {
                Button {
                    editor.addMouseFollowZoom(
                        at: editor.playhead,
                        zoomScale: coordinator.settings.mouseFollowZoomLevel.rawValue
                    )
                } label: {
                    Image(systemName: "plus")
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.borderless)
                .reccyAccessibleControl("Add Mouse Zoom at Playhead")

                Text(track?.segments.isEmpty == false ? "Editable effects" : "No effects")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 12)
    }

    private func timelineTrackRows(
        _ project: TimelineProject,
        trackWidth: Double,
        rowsHeight: CGFloat
    ) -> some View {
        ZStack(alignment: .topLeading) {
            VStack(spacing: 0) {
                ForEach(project.lanes) { lane in
                    laneRow(
                        lane,
                        videoGaps: lane.kind == .video ? project.videoGaps : [],
                        frameRate: project.frameRate,
                        trackWidth: trackWidth
                    )
                        .frame(height: laneHeight)
                    Divider()
                }

                mouseFollowZoomLaneRow(
                    project.mouseFollowZoomTrack,
                    trackWidth: trackWidth
                )
                .frame(height: laneHeight)
                Divider()

                captionLaneRow(
                    project.captionTrack,
                    projectDuration: project.duration,
                    frameRate: project.frameRate,
                    trackWidth: trackWidth
                )
                .frame(height: laneHeight)
                Divider()
            }

            Rectangle()
                .fill(.red)
                .frame(width: 1.5, height: rowsHeight)
                .offset(x: editor.playhead * editor.pixelsPerSecond)
                .allowsHitTesting(false)
                .zIndex(20)
        }
        .frame(width: trackWidth, height: rowsHeight, alignment: .topLeading)
        .clipped()
    }

    private func mouseFollowZoomLaneRow(
        _ track: MouseFollowZoomTrack?,
        trackWidth: Double
    ) -> some View {
        ZStack(alignment: .leading) {
            Rectangle()
                .fill(Color(nsColor: .controlBackgroundColor))
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .named("timelineCanvas"))
                        .onChanged { value in
                            seekFromTimeline(
                                to: value.location.x / editor.pixelsPerSecond,
                                clearsClips: true
                            )
                        }
                )

            if track?.segments.isEmpty != false {
                Text("Toggle during recording or add an effect at the playhead")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 12)
                    .allowsHitTesting(false)
            }

            ForEach(track?.segments ?? []) { segment in
                TimelineMouseFollowZoomSegmentView(
                    segment: segment,
                    editor: editor
                )
                .frame(
                    width: max(segment.duration * editor.pixelsPerSecond, 18),
                    height: laneHeight - 12
                )
                .offset(x: segment.timelineStart * editor.pixelsPerSecond)
            }
        }
        .frame(width: trackWidth, alignment: .leading)
    }

    private func captionLaneRow(
        _ track: TimelineCaptionTrack?,
        projectDuration: TimeInterval,
        frameRate: Double,
        trackWidth: Double
    ) -> some View {
        let cues = track?.presentationCues(through: projectDuration) ?? []

        return ZStack(alignment: .leading) {
            Rectangle()
                .fill(Color(nsColor: .controlBackgroundColor))
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .named("timelineCanvas"))
                        .onChanged { value in
                            seekFromTimeline(
                                to: value.location.x / editor.pixelsPerSecond,
                                clearsClips: true
                            )
                        }
                )

            if cues.isEmpty {
                Text("Add a caption at the playhead")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 12)
                    .allowsHitTesting(false)
            }

            ForEach(cues) { cue in
                TimelineCaptionCueView(
                    cue: cue,
                    pixelsPerSecond: editor.pixelsPerSecond,
                    frameRate: frameRate,
                    isSelected: editor.selectedCaptionID == cue.id,
                    isVisible: track?.isVisible == true,
                    onSelect: {
                        editor.selectCaption(cue)
                        inspectorMode = .captions
                        showsTranscript = true
                    },
                    onMove: { start in editor.moveCaption(cue.id, to: start) },
                    onNudge: { frames in editor.nudgeCaption(cue.id, byFrames: frames) },
                    onDelete: { editor.deleteCaption(cue.id) }
                )
                .frame(width: max(cue.duration * editor.pixelsPerSecond, 18), height: laneHeight - 12)
                .offset(x: cue.timelineStart * editor.pixelsPerSecond)
            }
        }
        .frame(width: trackWidth, alignment: .leading)
    }

    private func ruler(width: Double, duration: TimeInterval) -> some View {
        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(Color(nsColor: .controlBackgroundColor))

            let interval = rulerInterval
            ForEach(Array(stride(from: 0.0, through: duration, by: interval)), id: \.self) { value in
                VStack(alignment: .leading, spacing: 2) {
                    Text(timecode(value, includeHours: false))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Rectangle()
                        .fill(.separator)
                        .frame(width: 1, height: 6)
                }
                .offset(x: value * editor.pixelsPerSecond + 4, y: 3)
            }
        }
        .frame(width: width, height: rulerHeight)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named("timelineCanvas"))
                .onChanged { value in
                seekFromTimeline(
                    to: value.location.x / editor.pixelsPerSecond,
                    clearsClips: true
                )
            }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Timeline ruler")
        .accessibilityValue(timecode(editor.playhead, includeFrames: true))
        .accessibilityHint("Adjust to seek by one second")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: editor.seekBy(1)
            case .decrement: editor.seekBy(-1)
            @unknown default: break
            }
        }
    }

    private var rulerInterval: TimeInterval {
        TimelineViewportPolicy.rulerInterval(pixelsPerSecond: editor.pixelsPerSecond)
    }

    private func laneRow(
        _ lane: TimelineLane,
        videoGaps: [TimelineGapSegment],
        frameRate: Double,
        trackWidth: Double
    ) -> some View {
        ZStack(alignment: .leading) {
            Rectangle()
                .fill(Color(nsColor: .controlBackgroundColor))
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .named("timelineCanvas"))
                        .onChanged { value in
                        seekFromTimeline(
                            to: value.location.x / editor.pixelsPerSecond,
                            clearsClips: true
                        )
                    }
                )

            ForEach(videoGaps) { gap in
                TimelineGapView(
                    gap: gap,
                    pixelsPerSecond: editor.pixelsPerSecond,
                    isSelected: editor.selectedGapID == gap.id,
                    onSelect: { time in editor.select(gap, at: time) },
                    onSetFillMode: { mode in
                        editor.select(gap)
                        editor.setSelectedGapFillMode(mode)
                    }
                )
                .frame(width: max(gap.duration * editor.pixelsPerSecond, 18), height: laneHeight - 12)
                .offset(x: gap.timelineStart * editor.pixelsPerSecond)
            }

            ForEach(lane.clips) { clip in
                TimelineClipView(
                    clip: clip,
                    lane: lane,
                    pixelsPerSecond: editor.pixelsPerSecond,
                    frameRate: frameRate,
                    isSelected: editor.selectedClipIDs.contains(clip.id),
                    color: laneColor(lane.kind),
                    onSelect: { time, modifiers in
                        suppressTimelineFollowing(for: 1.25)
                        editor.select(clip, at: time, modifiers: modifiers)
                    },
                    onBeginMove: { anchorTime in
                        editor.beginClipMove(id: clip.id, anchorTime: anchorTime)
                    },
                    onMoveChanged: { translation in
                        editor.updateClipMove(id: clip.id, by: translation)
                    },
                    onEndMove: { editor.endClipMove(id: clip.id) },
                    onBeginTrim: { edge in editor.beginClipTrim(id: clip.id, edge: edge) },
                    onTrimChanged: { edge, translation in
                        editor.updateClipTrim(id: clip.id, edge: edge, by: translation)
                    },
                    onEndTrim: { edge in editor.endClipTrim(id: clip.id, edge: edge) },
                    onNudge: { frames in editor.nudgeClip(id: clip.id, byFrames: frames) },
                    onNudgeTrim: { edge, frames in
                        editor.nudgeClipTrim(id: clip.id, edge: edge, byFrames: frames)
                    },
                    onDelete: {
                        if !editor.selectedClipIDs.contains(clip.id) {
                            editor.select(clip)
                        }
                        requestDeleteSelection()
                    }
                )
                .frame(width: max(clip.duration * editor.pixelsPerSecond, 18), height: laneHeight - 12)
                .offset(x: clip.timelineStart * editor.pixelsPerSecond)
            }
        }
        .frame(width: trackWidth, alignment: .leading)
    }

    private var timelineToolbar: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    importTimelineToolbarButton

                    Divider().frame(height: 20)

                    timelineToolbarButton(
                        "Split Clip",
                        systemImage: "scissors",
                        help: "Split the selected clip at the playhead (⌘B)"
                    ) {
                        editor.splitSelectionAtPlayhead()
                    }
                    .disabled(!editor.canSplitSelection)
                    .keyboardShortcut("b", modifiers: .command)

                    timelineToolbarButton(
                        "Split All Tracks",
                        systemImage: "timeline.selection",
                        help: "Split every track at the playhead (⇧⌘B)"
                    ) {
                        editor.splitAllAtPlayhead()
                    }
                    .disabled(!editor.canSplitAll)
                    .keyboardShortcut("b", modifiers: [.command, .shift])

                    timelineToolbarButton(
                        "Delete Selection",
                        systemImage: "trash",
                        help: "Delete the selected clip or effect",
                        tint: .red
                    ) {
                        requestDeleteSelection()
                    }
                    .disabled(
                        editor.selectedClipID == nil
                            && editor.selectedMouseFollowZoomSegmentID == nil
                    )
                    .keyboardShortcut(.delete, modifiers: [])

                    timelineToolbarButton(
                        "Delete and Close Gap",
                        systemImage: "arrow.left.and.right",
                        help: "Delete the selected time range across all tracks and close the gap (⌘Delete)"
                    ) {
                        confirmsRippleDeletion = true
                    }
                    .disabled(!editor.canRippleSelection)
                    .keyboardShortcut(.delete, modifiers: .command)

                    if editor.selectedClipIsOverlayVideo, let selectedClipID = editor.selectedClipID {
                        timelineToolbarButton(
                            "Reset Video Position",
                            systemImage: "arrow.counterclockwise",
                            help: "Reset overlay video position and size"
                        ) {
                            editor.resetVideoLayout(clipID: selectedClipID)
                        }
                    }

                    if let segment = editor.selectedMouseFollowZoomSegment {
                        Menu {
                            ForEach(MouseFollowZoomLevel.allCases) { level in
                                Button {
                                    editor.setMouseFollowZoomScale(
                                        level.rawValue,
                                        segmentID: segment.id
                                    )
                                } label: {
                                    if abs(segment.zoomScale - level.rawValue) < 0.001 {
                                        Label(level.title, systemImage: "checkmark")
                                    } else {
                                        Text(level.title)
                                    }
                                }
                            }
                        } label: {
                            Label(
                                MouseFollowZoomScale.title(segment.zoomScale),
                                systemImage: "plus.magnifyingglass"
                            )
                        }
                        .menuStyle(.button)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .frame(height: timelineToolbarControlSize)
                        .accessibilityLabel("Mouse zoom level")
                        .accessibilityValue(MouseFollowZoomScale.title(segment.zoomScale))
                        .reccyTooltip("Mouse zoom level: \(MouseFollowZoomScale.title(segment.zoomScale))")
                    }

                    Divider().frame(height: 20)

                    linkedClipsButton
                    clipEffectsMenu
                    ForEach(TimelineGapFillMode.allCases) { mode in
                        gapFillButton(mode)
                    }

                    Divider().frame(height: 20)

                    voiceoverInputMenu
                    voiceoverButton

                    Divider().frame(height: 20)

                    inspectorButton(.transcript, title: "Transcript", systemImage: "captions.bubble")
                    inspectorButton(.captions, title: "Captions", systemImage: "captions.bubble.fill")
                    inspectorButton(.video, title: "Video", systemImage: "crop")
                        .disabled(editor.selectedVideoClips.isEmpty)
                }
                .padding(.vertical, 4)
            }
            .scrollIndicators(.hidden)
            .frame(maxWidth: .infinity, minHeight: timelineToolbarControlSize + 8)

            HStack(spacing: 6) {
                Divider().frame(height: 20)

                Button {
                    suppressTimelineFollowing(for: 1.25)
                    editor.zoomTimelineOut()
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.borderless)
                .frame(width: 24, height: 24)
                .disabled(editor.pixelsPerSecond <= editor.minimumPixelsPerSecond + 0.000_1)
                .reccyAccessibleControl("Zoom Out")
                .reccyTooltip("Zoom out of the timeline")

                Slider(
                    value: Binding(
                        get: { editor.pixelsPerSecond },
                        set: {
                            suppressTimelineFollowing(for: 1.25)
                            editor.setTimelineZoom($0)
                        }
                    ),
                    in: editor.minimumPixelsPerSecond...TimelineViewportPolicy.maximumPixelsPerSecond
                )
                    .frame(width: 96)
                    .accessibilityLabel("Timeline zoom")
                    .accessibilityValue(
                        "\(editor.pixelsPerSecond.formatted(.number.precision(.fractionLength(editor.pixelsPerSecond < 10 ? 1 : 0)))) points per second"
                    )

                Button {
                    suppressTimelineFollowing(for: 1.25)
                    editor.zoomTimelineToFit()
                } label: {
                    Image(systemName: "arrow.left.and.right")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.borderless)
                .frame(width: 24, height: 24)
                .disabled(abs(editor.pixelsPerSecond - editor.minimumPixelsPerSecond) < 0.000_1)
                .reccyAccessibleControl("Zoom Timeline to Fit")
                .reccyTooltip("Fit the complete project in the timeline")

                Button {
                    suppressTimelineFollowing(for: 1.25)
                    editor.zoomTimelineIn()
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.borderless)
                .frame(width: 24, height: 24)
                .disabled(editor.pixelsPerSecond >= TimelineViewportPolicy.maximumPixelsPerSecond)
                .reccyAccessibleControl("Zoom In")
                .reccyTooltip("Zoom in to the timeline")
            }
            .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    private func timelineToolbarButton(
        _ title: String,
        systemImage: String,
        help: String,
        tint: Color? = nil,
        isSelected: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .medium))
                .symbolRenderingMode(.monochrome)
                .frame(width: 16, height: 16)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .frame(width: timelineToolbarControlSize, height: timelineToolbarControlSize)
        .tint(tint)
        .reccyAccessibleControl(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .reccyTooltip(help)
    }

    private var linkedClipsButton: some View {
        timelineToolbarButton(
            "Move linked audio and video",
            systemImage: editor.moveLinkedClips ? "link" : "link.badge.plus",
            help: editor.moveLinkedClips
                ? "Linked movement is on — video and matching audio move or trim together"
                : "Independent movement is on — each audio or video clip moves and trims separately",
            tint: editor.moveLinkedClips ? .accentColor : nil,
            isSelected: editor.moveLinkedClips
        ) {
            editor.moveLinkedClips.toggle()
        }
    }

    private var clipEffectsMenu: some View {
        Menu {
            Menu("Speed") {
                ForEach(TimelineClipEffects.supportedPlaybackRates, id: \.self) { rate in
                    Button {
                        editor.setSelectedPlaybackRate(rate)
                    } label: {
                        if editor.commonPlaybackRate == rate {
                            Label(speedTitle(rate), systemImage: "checkmark")
                        } else {
                            Text(speedTitle(rate))
                        }
                    }
                }
            }

            Button {
                let direction: TimelinePlaybackDirection = editor.commonPlaybackDirection == .reverse
                    ? .forward
                    : .reverse
                editor.setSelectedPlaybackDirection(direction)
            } label: {
                Label(
                    editor.commonPlaybackDirection == .reverse ? "Play Forward" : "Reverse",
                    systemImage: editor.commonPlaybackDirection == .reverse
                        ? "play.fill"
                        : "backward.end.fill"
                )
            }

            Divider()

            fadeMenu(title: "Fade In", current: editor.commonFadeInDuration) {
                editor.setSelectedFadeInDuration($0)
            }
            fadeMenu(title: "Fade Out", current: editor.commonFadeOutDuration) {
                editor.setSelectedFadeOutDuration($0)
            }
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 13, weight: .medium))
                .frame(width: 16, height: 16)
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .controlSize(.small)
        .frame(width: timelineToolbarControlSize, height: timelineToolbarControlSize)
        .disabled(editor.selectedClipCount == 0 || editor.isRebuilding)
        .reccyAccessibleControl("Clip Effects")
        .reccyTooltip("Speed, reverse, and fades for the selected clips")
    }

    private func fadeMenu(
        title: String,
        current: TimeInterval?,
        action: @escaping (TimeInterval) -> Void
    ) -> some View {
        Menu(title) {
            ForEach([0.0, 0.25, 0.5, 1, 2], id: \.self) { duration in
                Button {
                    action(duration)
                } label: {
                    let label = duration == 0 ? "None" : "\(duration.formatted()) seconds"
                    if current == duration {
                        Label(label, systemImage: "checkmark")
                    } else {
                        Text(label)
                    }
                }
            }
        }
    }

    private func speedTitle(_ rate: Double) -> String {
        ReccyFormat.multiplier(rate)
    }

    private func gapFillButton(_ mode: TimelineGapFillMode) -> some View {
        timelineToolbarButton(
            mode.title,
            systemImage: mode.systemImage,
            help: "\(mode.title). \(gapFillHelp)",
            tint: editor.selectedGapFillMode == mode ? .accentColor : nil,
            isSelected: editor.selectedGapID != nil && editor.selectedGapFillMode == mode
        ) {
            editor.setSelectedGapFillMode(mode)
        }
        .disabled(editor.selectedGapID == nil)
    }

    private var gapFillHelp: String {
        editor.selectedGapID == nil
            ? "Select a video gap to choose how it renders"
            : "Render this gap as black, the previous frame, or the next frame"
    }

    private var voiceoverInputMenu: some View {
        timelineToolbarButton(
            "Voiceover Input",
            systemImage: "mic.badge.plus",
            help: "Voiceover input: \(editor.selectedVoiceoverInputName)"
        ) {
            showsVoiceoverInputPopover.toggle()
        }
        .disabled(editor.isVoiceoverRecording)
        .popover(isPresented: $showsVoiceoverInputPopover, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 14) {
                Label("Voiceover Input", systemImage: "mic")
                    .font(.headline)

                Picker(
                    "Input",
                    selection: Binding(
                        get: { editor.selectedVoiceoverInputID },
                        set: { editor.selectedVoiceoverInputID = $0 }
                    )
                ) {
                    Text("System Default").tag(String?.none)
                    ForEach(editor.voiceoverInputDevices) { device in
                        Text(device.name).tag(Optional(device.id))
                    }
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
            }
            .padding(16)
            .frame(width: 280, alignment: .leading)
        }
    }

    private var voiceoverButton: some View {
        timelineToolbarButton(
            editor.isVoiceoverRecording ? "Stop Voiceover" : "Record Voiceover",
            systemImage: editor.isVoiceoverRecording ? "stop.fill" : "mic.fill",
            help: "Record a new, independently editable audio clip at the playhead",
            tint: editor.isVoiceoverRecording ? .red : nil
        ) {
            editor.toggleVoiceover()
        }
    }

    private func inspectorButton(
        _ mode: EditorInspectorMode,
        title: String,
        systemImage: String
    ) -> some View {
        timelineToolbarButton(
            title,
            systemImage: systemImage,
            help: "Show or hide the \(title.lowercased()) panel",
            tint: showsTranscript && inspectorMode == mode ? .accentColor : nil,
            isSelected: showsTranscript && inspectorMode == mode
        ) {
            toggleInspector(mode)
        }
    }

    private var exportToolbarButton: some View {
        Button {
            do {
                exportSource = try editor.makeExportSource()
            } catch {
                exportError = error.localizedDescription
            }
        } label: {
            Label("Export", systemImage: "square.and.arrow.up")
                .labelStyle(.iconOnly)
        }
        .disabled(!editor.hasTimelineMedia || editor.isRebuilding)
        .reccyAccessibleControl("Export")
        .reccyTooltip("Export the current project")
    }

    private var saveProjectToolbarButton: some View {
        Button {
            editor.saveProject()
        } label: {
            Label("Save Project", systemImage: "square.and.arrow.down")
                .labelStyle(.iconOnly)
        }
        .disabled(!editor.hasProject || editor.isRebuilding)
        .reccyAccessibleControl("Save Project")
        .reccyTooltip("Save the non-destructive project (⌘S)")
    }

    private var importTimelineToolbarButton: some View {
        Button {
            editor.chooseMediaToImport()
        } label: {
            if editor.isImportingMedia {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 16, height: 16)
            } else {
                Image(systemName: "plus")
                    .font(.system(size: 13, weight: .medium))
                    .symbolRenderingMode(.monochrome)
                    .frame(width: 16, height: 16)
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .frame(width: timelineToolbarControlSize, height: timelineToolbarControlSize)
        .disabled(!editor.hasProject || editor.isRebuilding || editor.isImportingMedia)
        .reccyAccessibleControl("Import Media")
        .reccyTooltip("Import video, audio, or images as new timeline tracks (⌘I)")
    }

    private func videoAdjustmentPanel() -> some View {
        Group {
            if let clip = editor.selectedVideoClips.first {
                VideoAdjustmentInspector(
                    clipName: editor.selectedVideoClips.count == 1
                        ? clip.name
                        : "\(editor.selectedVideoClips.count) Selected Videos",
                    adjustment: clip.effectiveVideoAdjustment,
                    onCommit: { editor.setSelectedVideoAdjustment($0) },
                    onClose: { showsTranscript = false }
                )
                .id(editor.selectedVideoClips.map(\.id.uuidString).joined(separator: ":"))
            } else {
                ContentUnavailableView(
                    "Select a Video Clip",
                    systemImage: "crop",
                    description: Text("Crop and sizing controls apply non-destructively to selected video clips.")
                )
            }
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private func captionPanel(_ project: TimelineProject) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Label("Captions", systemImage: "captions.bubble.fill")
                    .font(.headline)
                Spacer()
                Button {
                    showsTranscript = false
                } label: {
                    Image(systemName: "sidebar.trailing")
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.borderless)
                .reccyAccessibleControl("Close Captions")
            }
            .padding(.horizontal, 14)
            .frame(height: 46)
            .background(.bar)

            Divider()

            if let track = project.captionTrack {
                HStack(spacing: 10) {
                    Toggle("Show", isOn: Binding(
                        get: { track.isVisible },
                        set: { editor.setCaptionsVisible($0) }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)

                    Spacer()

                    Menu(track.style.placement.title) {
                        ForEach(TimelineCaptionPlacement.allCases) { placement in
                            Button(placement.title) { editor.setCaptionPlacement(placement) }
                        }
                    }
                    .menuStyle(.borderlessButton)

                    Menu(track.style.size.title) {
                        ForEach(TimelineCaptionSize.allCases) { size in
                            Button(size.title) { editor.setCaptionSize(size) }
                        }
                    }
                    .menuStyle(.borderlessButton)
                }
                .padding(.horizontal, 12)
                .frame(height: 44)

                Divider()

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(track.cues) { cue in
                                CaptionCueEditorRow(
                                    cue: cue,
                                    isSelected: editor.selectedCaptionID == cue.id,
                                    timecode: timecode(cue.timelineStart, includeHours: false),
                                    onSelect: { editor.selectCaption(cue) },
                                    onSave: { editor.updateCaptionText($0, cueID: cue.id) },
                                    onDelete: { editor.deleteCaption(cue.id) }
                                )
                                .id(cue.id)
                            }
                        }
                        .padding(8)
                    }
                    .onChange(of: editor.selectedCaptionID) { _, id in
                        guard let id else { return }
                        withAnimation(.easeOut(duration: 0.18)) {
                            proxy.scrollTo(id, anchor: .center)
                        }
                    }
                }

                Divider()

                HStack(spacing: 8) {
                    Button("Add Caption", systemImage: "plus") {
                        addCaptionAtPlayhead()
                    }
                    .buttonStyle(.borderedProminent)

                    Button("Regenerate", systemImage: "arrow.triangle.2.circlepath") {
                        confirmsCaptionReplacement = true
                    }
                    .disabled(projectedTranscriptSegments.isEmpty)

                    Spacer()
                    Text("\(track.cues.count) cues")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(12)
                .background(.bar)
                .confirmationDialog(
                    "Replace edited captions?",
                    isPresented: $confirmsCaptionReplacement,
                    titleVisibility: .visible
                ) {
                    Button("Replace Captions", role: .destructive) {
                        installTranscriptCaptions(project)
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This rebuilds the caption track from the latest corrected transcript.")
                }
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "captions.bubble")
                        .font(.system(size: 30))
                        .foregroundStyle(.tertiary)
                    Text("Add captions to the video")
                        .font(.headline)
                    Text("Create readable timed cues from the transcript, then correct or add any wording you need.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    if projectedTranscriptSegments.isEmpty {
                        Button("Transcribe Sources", systemImage: "waveform.badge.magnifyingglass") {
                            transcription.transcribeMissingSources(in: project)
                            inspectorMode = .transcript
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        Button("Add Transcript Captions", systemImage: "text.badge.plus") {
                            installTranscriptCaptions(project)
                        }
                        .buttonStyle(.borderedProminent)
                    }

                    Button("Add Manually", systemImage: "plus") {
                        addCaptionAtPlayhead()
                    }
                }
                .padding(28)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private func transcriptPanel(_ project: TimelineProject) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Label("Transcript", systemImage: "captions.bubble.fill")
                    .font(.headline)
                Spacer()
                Menu {
                    ForEach(TranscriptExportFormat.allCases) { format in
                        Button(format.title) { exportProjectTranscript(project, format: format) }
                    }
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .frame(width: 18, height: 18)
                }
                .menuStyle(.borderlessButton)
                .frame(width: 28)
                .disabled(projectedTranscriptSegments.isEmpty)
                .reccyAccessibleControl("Export Transcript or Captions")

                Button {
                    showsTranscript = false
                } label: {
                    Image(systemName: "sidebar.trailing")
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.borderless)
                .reccyAccessibleControl("Close Transcript")
            }
            .padding(.horizontal, 14)
            .frame(height: 46)
            .background(.bar)

            Divider()

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search transcript", text: $transcriptSearch)
                    .textFieldStyle(.plain)
                if !transcriptSearch.isEmpty {
                    Button {
                        transcriptSearch = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .reccyAccessibleControl("Clear Transcript Search")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 40)

            Divider()

            if projectedTranscriptSegments.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "captions.bubble")
                        .font(.system(size: 28))
                        .foregroundStyle(.tertiary)
                    Text("No project transcript")
                        .font(.headline)
                    Text("Transcribe each source track without changing the timeline or media.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("Transcribe Sources") {
                        transcription.transcribeMissingSources(in: project)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(28)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 3) {
                            ForEach(filteredProjectedTranscript) { segment in
                                HStack(alignment: .top, spacing: 4) {
                                    Button {
                                        editor.seek(to: segment.timelineStart)
                                    } label: {
                                    HStack(alignment: .top, spacing: 9) {
                                        Text(timecode(segment.timelineStart, includeHours: false))
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.tertiary)
                                            .frame(width: 40, alignment: .trailing)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(segment.role.title)
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(laneColor(segment.role.timelineLaneKind))
                                            Text(segment.text)
                                                .font(.callout)
                                                .foregroundStyle(.primary)
                                                .multilineTextAlignment(.leading)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(
                                        segment.timelineStart <= editor.playhead && editor.playhead < segment.timelineEnd
                                            ? Color.accentColor.opacity(0.08)
                                            : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 7)
                                    )
                                    .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(
                                        "Play transcript from \(timecode(segment.timelineStart)): \(segment.text)"
                                    )
                                    .accessibilityHint("Seek the editor to this transcript segment")

                                    Button {
                                        transcriptCorrection = segment
                                    } label: {
                                        Image(systemName: "pencil")
                                            .frame(width: 18, height: 18)
                                    }
                                    .buttonStyle(.borderless)
                                    .reccyAccessibleControl(
                                        "Correct \(segment.role.title) transcript at \(timecode(segment.timelineStart))"
                                    )
                                    .padding(.top, 8)
                                }
                                .id(segment.id)
                            }
                        }
                        .padding(8)
                    }
                    .onChange(of: activeTranscriptSegmentID) { _, id in
                        guard let id else { return }
                        withAnimation(.easeOut(duration: 0.18)) { proxy.scrollTo(id, anchor: .center) }
                    }
                }
            }
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var projectedTranscriptSegments: [ProjectedTranscriptSegment] {
        guard let project = editor.project else { return [] }
        let urls = Set(project.lanes.flatMap(\.clips).map(\.sourceURL))
        let documents = Dictionary(uniqueKeysWithValues: urls.compactMap { url in
            transcription.document(for: url).map { (url, $0) }
        })
        return TranscriptProjection.project(project: project, documentsByMediaURL: documents)
    }

    private var filteredProjectedTranscript: [ProjectedTranscriptSegment] {
        let query = transcriptSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return projectedTranscriptSegments }
        return projectedTranscriptSegments.filter { $0.text.localizedCaseInsensitiveContains(query) }
    }

    private var activeTranscriptSegmentID: String? {
        projectedTranscriptSegments.first {
            $0.timelineStart <= editor.playhead && editor.playhead < $0.timelineEnd
        }?.id
    }

    private func loadProjectTranscripts() {
        guard let project = editor.project else { return }
        for url in Set(project.lanes.flatMap(\.clips).map(\.sourceURL)) {
            transcription.loadDocument(for: url)
        }
    }

    private func exportProjectTranscript(_ project: TimelineProject, format: TranscriptExportFormat) {
        let panel = NSSavePanel()
        panel.title = "Export Project Transcript"
        panel.nameFieldStringValue = "\(project.name).\(format.fileExtension)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try TranscriptExportFormatter.string(segments: projectedTranscriptSegments, format: format)
                .write(to: url, atomically: true, encoding: .utf8)
        } catch {
            exportError = error.localizedDescription
        }
    }

    private func toggleInspector(_ mode: EditorInspectorMode) {
        if showsTranscript, inspectorMode == mode {
            showsTranscript = false
        } else {
            inspectorMode = mode
            showsTranscript = true
        }
    }

    private func installTranscriptCaptions(_ project: TimelineProject) {
        let cues = TimelineCaptionCueGenerator.cues(
            from: projectedTranscriptSegments,
            projectDuration: project.duration
        )
        editor.replaceCaptions(with: cues)
    }

    private func addCaptionAtPlayhead() {
        guard editor.addCaption(at: editor.playhead) != nil else { return }
        inspectorMode = .captions
        showsTranscript = true
    }

    private func seekFromTimeline(to time: TimeInterval, clearsClips: Bool) {
        suppressTimelineFollowing(for: 1.25)
        if clearsClips {
            editor.clearEditorSelection()
        }
        editor.seek(to: time)
    }

    private func suppressTimelineFollowing(for seconds: TimeInterval) {
        timelineFollowSuppressedUntil = Date().addingTimeInterval(seconds)
    }

    private func followPlayheadIfNeeded(
        from oldTime: TimeInterval,
        to newTime: TimeInterval,
        trackWidth: Double
    ) {
        previousObservedPlayhead = newTime
        guard editor.isPlaying,
              Date() >= timelineFollowSuppressedUntil,
              timelineHorizontalScrollPhase != .tracking,
              timelineHorizontalScrollPhase != .interacting,
              timelineHorizontalMetrics.viewportWidth > 0
        else { return }

        let target = TimelinePlaybackFollowPolicy.targetOffset(
            previousTime: oldTime,
            currentTime: newTime,
            pixelsPerSecond: editor.pixelsPerSecond,
            viewportOffset: timelineHorizontalMetrics.offset,
            viewportWidth: timelineHorizontalMetrics.viewportWidth
        )
        guard let target else { return }
        scrollTimeline(to: target, trackWidth: trackWidth, animated: true)
    }

    private func keepPlayheadVisibleAfterZoom(trackWidth: Double) {
        guard timelineHorizontalMetrics.viewportWidth > 0 else { return }
        let playheadX = CGFloat(editor.playhead * editor.pixelsPerSecond)
        scrollTimeline(
            to: playheadX - timelineHorizontalMetrics.viewportWidth / 2,
            trackWidth: trackWidth,
            animated: false
        )
    }

    private func scrollTimeline(to proposedOffset: CGFloat, trackWidth: Double, animated: Bool) {
        let maximumOffset = max(0, CGFloat(trackWidth) - timelineHorizontalMetrics.viewportWidth)
        let offset = min(max(proposedOffset, 0), maximumOffset)
        isProgrammaticTimelineScroll = true
        if animated {
            withAnimation(.easeOut(duration: 0.18)) {
                timelineHorizontalScrollPosition.scrollTo(x: offset)
            }
        } else {
            timelineHorizontalScrollPosition.scrollTo(x: offset)
        }
        programmaticScrollResetTask?.cancel()
        programmaticScrollResetTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            isProgrammaticTimelineScroll = false
        }
    }

    private func requestDeleteSelection() {
        if editor.selectedClipCount > 0 {
            confirmsClipDeletion = true
        } else {
            editor.deleteSelection()
        }
    }

    private var deleteConfirmationTitle: String {
        editor.selectedClipCount == 1
            ? "Delete Selected Clip?"
            : "Delete \(editor.selectedClipCount) Clips?"
    }

    private var deleteConfirmationMessage: String {
        "This removes the selection from the project without changing its source media. You can undo the edit."
    }

    private func laneColor(_ kind: TimelineLaneKind) -> Color {
        switch kind {
        case .video: .indigo
        case .camera: .blue
        case .importedVideo: .purple
        case .systemAudio: .teal
        case .microphone: .orange
        case .voiceover: .pink
        case .importedAudio: .mint
        }
    }

    private func timecode(
        _ time: TimeInterval,
        includeHours: Bool = true,
        includeFrames: Bool = false
    ) -> String {
        ReccyFormat.timecode(
            time,
            includeHours: includeHours,
            frameRate: includeFrames ? (editor.project?.frameRate ?? 30) : nil
        )
    }
}

private struct TimelineHorizontalMetrics: Equatable {
    var offset: CGFloat = 0
    var viewportWidth: CGFloat = 0
}

private enum EditorInspectorMode {
    case transcript
    case captions
    case video
}
