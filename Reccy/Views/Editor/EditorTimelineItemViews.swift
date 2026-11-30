import AppKit
import SwiftUI

struct TimelineGapView: View {
    let gap: TimelineGapSegment
    let pixelsPerSecond: Double
    let isSelected: Bool
    let onSelect: (TimeInterval) -> Void
    let onSetFillMode: (TimelineGapFillMode) -> Void

    var body: some View {
        gapArtwork
            .contentShape(Rectangle())
            .simultaneousGesture(
                SpatialTapGesture().onEnded { value in
                    select(at: value.location.x)
                }
            )
            .highPriorityGesture(
                DragGesture(minimumDistance: 3)
                    .onChanged { value in select(at: value.location.x) }
            )
            .reccyTooltip("Empty video space • Click to select • Drag to scrub")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                "\(gap.fillMode.title) video gap, \(accessibilityDuration) seconds"
            )
            .accessibilityValue(isSelected ? "Selected" : "Not selected")
            .accessibilityHint("Activate to select this gap, then choose its fill mode in the editor toolbar")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onSelect(gap.timelineStart) }
            .accessibilityAction(named: "Fill with Black") { onSetFillMode(.black) }
            .accessibilityAction(named: "Hold Previous Frame") { onSetFillMode(.holdPrevious) }
            .accessibilityAction(named: "Hold Next Frame") { onSetFillMode(.holdNext) }
    }

    private var gapArtwork: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                Image(systemName: gap.fillMode.systemImage)
                Text(gap.fillMode.title)
                    .lineLimit(1)
            }
            Image(systemName: gap.fillMode.systemImage)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.white.opacity(0.82))
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(gapBackground)
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(
                    isSelected ? Color.accentColor : Color.white.opacity(0.14),
                    lineWidth: isSelected ? 2 : 1
                )
        }
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private var gapBackground: some ShapeStyle {
        switch gap.fillMode {
        case .black:
            AnyShapeStyle(Color.black)
        case .holdPrevious:
            AnyShapeStyle(Color(nsColor: .darkGray).gradient)
        case .holdNext:
            AnyShapeStyle(Color(nsColor: .gray).opacity(0.72).gradient)
        }
    }

    private func select(at localX: CGFloat) {
        let localTime = min(max(localX / pixelsPerSecond, 0), gap.duration)
        onSelect(gap.timelineStart + localTime)
    }

    private var accessibilityDuration: String {
        gap.duration.formatted(
            .number.precision(.fractionLength(gap.duration < 1 ? 2 : 1))
        )
    }
}

struct TimelineMouseFollowZoomSegmentView: View {
    let segment: MouseFollowZoomSegment
    @ObservedObject var editor: TimelineEditorController

    @State private var isMoving = false
    @State private var trimmingEdge: TimelineTrimEdge?

    private var pixelsPerSecond: Double { editor.pixelsPerSecond }
    private var frameRate: Double { editor.project?.frameRate ?? 30 }
    private var isSelected: Bool { editor.selectedMouseFollowZoomSegmentID == segment.id }

    var body: some View {
        interactiveSegment
            .modifier(
                TimelineTrimFeedbackModifier(
                    edge: trimmingEdge,
                    boundaryTime: trimmingEdge == .trailing
                        ? segment.timelineEnd
                        : segment.timelineStart,
                    frameRate: frameRate
                )
            )
            .modifier(
                TimelineMouseZoomAccessibilityModifier(
                    segment: segment,
                    frameRate: frameRate,
                    isSelected: isSelected,
                    editor: editor
                )
            )
    }

    private var segmentArtwork: some View {
        HStack(spacing: 7) {
            Image(systemName: "cursorarrow.motionlines")
            Text("\(zoomTitle) Mouse Follow")
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 9)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.purple.gradient)
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(
                    isSelected ? Color.white : Color.white.opacity(0.16),
                    lineWidth: isSelected ? 2 : 1
                )
        }
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .shadow(color: isSelected ? Color.purple.opacity(0.5) : .clear, radius: 5)
    }

    private var interactiveSegment: some View {
        segmentArtwork
            .contentShape(Rectangle())
            .simultaneousGesture(
                SpatialTapGesture().onEnded { value in
                    let localTime = min(max(value.location.x / pixelsPerSecond, 0), segment.duration)
                    editor.select(segment, at: segment.timelineStart + localTime)
                }
            )
            .highPriorityGesture(
                DragGesture(minimumDistance: 3, coordinateSpace: .named("timelineCanvas"))
                    .onChanged { value in
                        guard trimmingEdge == nil else { return }
                        if !isMoving {
                            isMoving = true
                            editor.beginMouseFollowZoomMove(id: segment.id)
                        }
                        editor.updateMouseFollowZoomMove(
                            id: segment.id,
                            by: value.translation.width / pixelsPerSecond
                        )
                    }
                    .onEnded { value in
                        guard isMoving else { return }
                        editor.updateMouseFollowZoomMove(
                            id: segment.id,
                            by: value.translation.width / pixelsPerSecond
                        )
                        editor.endMouseFollowZoomMove(id: segment.id)
                        isMoving = false
                    }
            )
            .pointerStyle(isMoving ? .grabActive : .grabIdle)
            .overlay {
                HStack(spacing: 0) {
                    trimHandle(.leading)
                    Spacer(minLength: 0)
                    trimHandle(.trailing)
                }
            }
            .reccyTooltip("Click to seek • Drag the body to move • Drag either edge to resize")
    }

    private func trimHandle(_ edge: TimelineTrimEdge) -> some View {
        Rectangle()
            .fill(.clear)
            .frame(width: 12)
            .contentShape(Rectangle())
            .overlay(alignment: edge == .leading ? .leading : .trailing) {
                Capsule()
                    .fill(isSelected ? Color.white.opacity(0.95) : Color.white.opacity(0.4))
                    .frame(width: isSelected ? 3 : 2, height: 28)
                    .padding(edge == .leading ? .leading : .trailing, 3)
            }
            .pointerStyle(.columnResize)
            .highPriorityGesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named("timelineCanvas"))
                    .onChanged { value in
                        guard !isMoving else { return }
                        if trimmingEdge == nil {
                            trimmingEdge = edge
                            editor.beginMouseFollowZoomTrim(id: segment.id, edge: edge)
                        }
                        guard trimmingEdge == edge else { return }
                        editor.updateMouseFollowZoomTrim(
                            id: segment.id,
                            edge: edge,
                            by: value.translation.width / pixelsPerSecond
                        )
                    }
                    .onEnded { value in
                        guard trimmingEdge == edge else { return }
                        editor.updateMouseFollowZoomTrim(
                            id: segment.id,
                            edge: edge,
                            by: value.translation.width / pixelsPerSecond
                        )
                        editor.endMouseFollowZoomTrim(id: segment.id, edge: edge)
                        trimmingEdge = nil
                    }
            )
    }

    private var zoomTitle: String {
        MouseFollowZoomScale.title(segment.zoomScale)
    }
}

private struct TimelineMouseZoomAccessibilityModifier: ViewModifier {
    let segment: MouseFollowZoomSegment
    let frameRate: Double
    let isSelected: Bool
    @ObservedObject var editor: TimelineEditorController

    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Mouse-follow zoom effect")
            .accessibilityValue(accessibilityValue)
            .accessibilityHint("Activate to select. Additional actions move, resize, or delete this effect.")
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { editor.select(segment, at: segment.timelineStart) }
            .accessibilityAction(named: "Move Earlier by One Frame") {
                editor.nudgeMouseFollowZoomSegment(id: segment.id, byFrames: -1)
            }
            .accessibilityAction(named: "Move Later by One Frame") {
                editor.nudgeMouseFollowZoomSegment(id: segment.id, byFrames: 1)
            }
            .accessibilityAction(named: "Move Start Earlier by One Frame") {
                editor.nudgeMouseFollowZoomBoundary(id: segment.id, edge: .leading, byFrames: -1)
            }
            .accessibilityAction(named: "Move Start Later by One Frame") {
                editor.nudgeMouseFollowZoomBoundary(id: segment.id, edge: .leading, byFrames: 1)
            }
            .accessibilityAction(named: "Move End Earlier by One Frame") {
                editor.nudgeMouseFollowZoomBoundary(id: segment.id, edge: .trailing, byFrames: -1)
            }
            .accessibilityAction(named: "Move End Later by One Frame") {
                editor.nudgeMouseFollowZoomBoundary(id: segment.id, edge: .trailing, byFrames: 1)
            }
            .accessibilityAction(named: "Delete Mouse Zoom") {
                editor.select(segment)
                editor.deleteSelection()
            }
    }

    private var accessibilityValue: String {
        let selection = isSelected ? "Selected" : "Not selected"
        let zoom = MouseFollowZoomScale.title(segment.zoomScale)
        let timecode = ReccyFormat.timecode(segment.timelineStart, frameRate: frameRate)
        let duration = segment.duration.formatted(.number.precision(.fractionLength(1)))
        return "\(selection), \(zoom), starts at \(timecode), \(duration) seconds"
    }
}

struct TimelineClipView: View {
    let clip: TimelineClip
    let lane: TimelineLane
    let pixelsPerSecond: Double
    let frameRate: Double
    let isSelected: Bool
    let color: Color
    let onSelect: (TimeInterval, NSEvent.ModifierFlags) -> Void
    let onBeginMove: (TimeInterval) -> Void
    let onMoveChanged: (TimeInterval) -> Void
    let onEndMove: () -> Void
    let onBeginTrim: (TimelineTrimEdge) -> Void
    let onTrimChanged: (TimelineTrimEdge, TimeInterval) -> Void
    let onEndTrim: (TimelineTrimEdge) -> Void
    let onNudge: (Int) -> Void
    let onNudgeTrim: (TimelineTrimEdge, Int) -> Void
    let onDelete: () -> Void

    @State private var isMoving = false
    @State private var trimmingEdge: TimelineTrimEdge?

    var body: some View {
        interactiveClip
            .modifier(
                TimelineTrimFeedbackModifier(
                    edge: trimmingEdge,
                    boundaryTime: trimmingEdge == .trailing ? clip.timelineEnd : clip.timelineStart,
                    frameRate: frameRate
                )
            )
            .reccyTooltip("Click to seek • Drag the body to move • Drag either edge to trim")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(lane.name) clip, \(clip.name)")
            .accessibilityValue(accessibilityValue)
            .accessibilityHint("Activate to select. Additional actions move or trim by one frame.")
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { onSelect(clip.timelineStart, []) }
            .accessibilityAction(named: "Move Earlier by One Frame") { onNudge(-1) }
            .accessibilityAction(named: "Move Later by One Frame") { onNudge(1) }
            .accessibilityAction(named: "Trim Start Later by One Frame") {
                onNudgeTrim(.leading, 1)
            }
            .accessibilityAction(named: "Trim End Earlier by One Frame") {
                onNudgeTrim(.trailing, -1)
            }
            .accessibilityAction(named: "Delete Selected Clips") { onDelete() }
    }

    private var clipArtwork: some View {
        ZStack(alignment: .leading) {
            if lane.kind.isAudio {
                ReccyAssetWaveform(
                    sourceURL: clip.sourceURL,
                    sourceTrackID: clip.sourceTrackID,
                    sourceStart: clip.sourceStart,
                    duration: clip.sourceSpanDuration,
                    color: .white,
                    isReversed: clip.effectiveEffects.direction == .reverse
                )
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .opacity(0.72)
                .allowsHitTesting(false)
            }

            HStack(spacing: 7) {
                Image(systemName: lane.kind.systemImage)
                Text(clip.name)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if clip.effectiveEffects.direction == .reverse {
                    Image(systemName: "backward.end.fill")
                        .accessibilityHidden(true)
                }
                if clip.effectiveEffects.playbackRate != 1 {
                    Text(speedLabel)
                        .monospacedDigit()
                }
                if clip.effectiveEffects.fadeInDuration > 0
                    || clip.effectiveEffects.fadeOutDuration > 0
                {
                    Image(systemName: "waveform.path")
                        .accessibilityHidden(true)
                }
                if lane.kind.isVideo, !clip.effectiveVideoAdjustment.isIdentity {
                    Image(systemName: "crop")
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 9)
            .shadow(color: .black.opacity(lane.kind.isVideo ? 0 : 0.45), radius: 2)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(color.gradient)
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(isSelected ? Color.white : Color.white.opacity(0.12), lineWidth: isSelected ? 2 : 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .shadow(color: isSelected ? color.opacity(0.45) : .clear, radius: 5)
    }

    private var interactiveClip: some View {
        clipArtwork
            .contentShape(Rectangle())
            .simultaneousGesture(
                SpatialTapGesture().onEnded { value in
                    let localTime = min(max(value.location.x / pixelsPerSecond, 0), clip.duration)
                    onSelect(
                        clip.timelineStart + localTime,
                        NSApp.currentEvent?.modifierFlags ?? []
                    )
                }
            )
            .highPriorityGesture(
                DragGesture(minimumDistance: 3, coordinateSpace: .named("timelineCanvas"))
                    .onChanged { value in
                        guard trimmingEdge == nil else { return }
                        if !isMoving {
                            isMoving = true
                            let localX = value.startLocation.x - clip.timelineStart * pixelsPerSecond
                            onBeginMove(min(max(localX / pixelsPerSecond, 0), clip.duration))
                        }
                        onMoveChanged(value.translation.width / pixelsPerSecond)
                    }
                    .onEnded { value in
                        guard isMoving else { return }
                        onMoveChanged(value.translation.width / pixelsPerSecond)
                        onEndMove()
                        isMoving = false
                    }
            )
            .pointerStyle(isMoving ? .grabActive : .grabIdle)
            .overlay {
                HStack(spacing: 0) {
                    trimHandle(edge: .leading)
                    Spacer(minLength: 0)
                    trimHandle(edge: .trailing)
                }
            }
    }

    private var accessibilityValue: String {
        let selection = isSelected ? "Selected" : "Not selected"
        let duration = clip.duration.formatted(.number.precision(.fractionLength(1)))
        return "\(selection), starts at \(accessibilityTimecode), \(duration) seconds, \(effectSummary)"
    }

    private var speedLabel: String {
        ReccyFormat.multiplier(clip.effectiveEffects.playbackRate)
    }

    private var effectSummary: String {
        var values = [speedLabel, clip.effectiveEffects.direction.title]
        if clip.effectiveEffects.fadeInDuration > 0 { values.append("fade in") }
        if clip.effectiveEffects.fadeOutDuration > 0 { values.append("fade out") }
        if lane.kind.isVideo, !clip.effectiveVideoAdjustment.isIdentity {
            values.append("cropped or resized")
        }
        return values.joined(separator: ", ")
    }

    private var accessibilityTimecode: String {
        ReccyFormat.timecode(clip.timelineStart, frameRate: frameRate)
    }

    private func trimHandle(edge: TimelineTrimEdge) -> some View {
        Rectangle()
            .fill(Color.clear)
            .frame(width: 11)
            .contentShape(Rectangle())
            .overlay(alignment: edge == .leading ? .leading : .trailing) {
                Capsule()
                    .fill(isSelected ? Color.white.opacity(0.92) : Color.white.opacity(0.35))
                    .frame(width: isSelected ? 3 : 2, height: 28)
                    .padding(edge == .leading ? .leading : .trailing, 3)
            }
            .pointerStyle(.columnResize)
            .highPriorityGesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named("timelineCanvas"))
                    .onChanged { value in
                        guard !isMoving else { return }
                        if trimmingEdge == nil {
                            trimmingEdge = edge
                            onBeginTrim(edge)
                        }
                        guard trimmingEdge == edge else { return }
                        onTrimChanged(edge, value.translation.width / pixelsPerSecond)
                    }
                    .onEnded { value in
                        guard trimmingEdge == edge else { return }
                        onTrimChanged(edge, value.translation.width / pixelsPerSecond)
                        onEndTrim(edge)
                        trimmingEdge = nil
                    }
            )
            .reccyTooltip(edge == .leading ? "Trim clip in-point" : "Trim clip out-point")
    }
}

struct TimelinePlayhead: View {
    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: "triangle.fill")
                .font(.system(size: 9))
                .rotationEffect(.degrees(180))
            Rectangle()
                .frame(width: 1.5)
        }
        .foregroundStyle(.red)
        .frame(width: 11)
        .accessibilityHidden(true)
    }
}

struct TimelineTrimFeedbackModifier: ViewModifier {
    let edge: TimelineTrimEdge?
    let boundaryTime: TimeInterval
    let frameRate: Double

    func body(content: Content) -> some View {
        content
            .overlay {
                if let edge {
                    HStack(spacing: 0) {
                        if edge == .trailing { Spacer(minLength: 0) }
                        TimelineTrimTimecodeBadge(time: boundaryTime, frameRate: frameRate)
                        if edge == .leading { Spacer(minLength: 0) }
                    }
                    .offset(y: -26)
                    .allowsHitTesting(false)
                }
            }
            .scaleEffect(x: 1, y: edge == nil ? 1 : 1.08, anchor: .center)
            .zIndex(edge == nil ? 0 : 10)
            .animation(.snappy(duration: 0.12), value: edge)
    }
}

struct TimelineTrimTimecodeBadge: View {
    let time: TimeInterval
    let frameRate: Double

    var body: some View {
        Text(ReccyFormat.timecode(time, frameRate: frameRate))
            .font(.caption2.monospacedDigit().weight(.semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(.regularMaterial, in: Capsule())
            .overlay {
                Capsule()
                    .stroke(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.24), radius: 4, y: 2)
    }
}
