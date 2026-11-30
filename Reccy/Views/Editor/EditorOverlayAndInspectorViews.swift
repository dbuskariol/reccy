import AppKit
import SwiftUI

struct TimelineSelectionCommandResponder: NSViewRepresentable {
    let onSelectAll: @MainActor () -> Void

    func makeNSView(context: Context) -> TimelineSelectionResponderView {
        let view = TimelineSelectionResponderView()
        view.onSelectAll = onSelectAll
        return view
    }

    func updateNSView(_ view: TimelineSelectionResponderView, context: Context) {
        view.onSelectAll = onSelectAll
    }

    static func dismantleNSView(_ view: TimelineSelectionResponderView, coordinator: Void) {
        view.uninstallEventMonitor()
    }
}

final class TimelineSelectionResponderView: NSView {
    var onSelectAll: (@MainActor () -> Void)?
    private var eventMonitor: Any?
    private var isTimelineActive = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        uninstallEventMonitor()
        guard let window else { return }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown]) {
            [weak self, weak window] event in
            guard let self, let window, event.window === window else { return event }
            switch event.type {
            case .leftMouseDown:
                let location = convert(event.locationInWindow, from: nil)
                isTimelineActive = bounds.contains(location)
            case .keyDown:
                let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                if isTimelineActive,
                   !(window.firstResponder is NSTextView),
                   modifiers == .command,
                   event.charactersIgnoringModifiers?.lowercased() == "a"
                {
                    onSelectAll?()
                    return nil
                }
            default:
                break
            }
            return event
        }
    }

    func uninstallEventMonitor() {
        guard let eventMonitor else { return }
        NSEvent.removeMonitor(eventMonitor)
        self.eventMonitor = nil
        isTimelineActive = false
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

struct VideoAdjustmentInspector: View {
    let clipName: String
    let onCommit: (TimelineVideoAdjustment) -> Void
    let onClose: () -> Void

    @State private var draft: TimelineVideoAdjustment

    init(
        clipName: String,
        adjustment: TimelineVideoAdjustment,
        onCommit: @escaping (TimelineVideoAdjustment) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.clipName = clipName
        self.onCommit = onCommit
        self.onClose = onClose
        _draft = State(initialValue: adjustment.clamped())
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Label("Video", systemImage: "crop")
                    .font(.headline)
                Spacer()
                Text(clipName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Button(action: onClose) {
                    Image(systemName: "sidebar.trailing")
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.borderless)
                .reccyAccessibleControl("Close Video Inspector")
            }
            .padding(.horizontal, 14)
            .frame(height: 46)
            .background(.bar)

            Divider()

            Form {
                Section("Crop") {
                    adjustmentSlider("Top", value: $draft.cropTop, range: 0...0.45, format: .percent)
                    adjustmentSlider("Bottom", value: $draft.cropBottom, range: 0...0.45, format: .percent)
                    adjustmentSlider("Left", value: $draft.cropLeading, range: 0...0.45, format: .percent)
                    adjustmentSlider("Right", value: $draft.cropTrailing, range: 0...0.45, format: .percent)
                }

                Section("Sizing") {
                    adjustmentSlider("Scale", value: $draft.scale, range: 0.25...4, format: .scale)
                }

                Section {
                    Button("Reset Crop and Size", systemImage: "arrow.counterclockwise") {
                        draft = TimelineVideoAdjustment()
                        commit()
                    }
                    .disabled(draft.clamped().isIdentity)
                }
            }
            .formStyle(.grouped)
        }
    }

    private func adjustmentSlider(
        _ title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        format: AdjustmentValueFormat
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text(format.string(value.wrappedValue))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Slider(value: value, in: range) { editing in
                if !editing { commit() }
            }
            .accessibilityLabel(title)
            .accessibilityValue(format.string(value.wrappedValue))
        }
    }

    private func commit() {
        draft = draft.clamped()
        onCommit(draft)
    }

    private enum AdjustmentValueFormat {
        case percent
        case scale

        func string(_ value: Double) -> String {
            switch self {
            case .percent:
                value.formatted(.percent.precision(.fractionLength(0)))
            case .scale:
                ReccyFormat.multiplier(value)
            }
        }
    }
}

struct TranscriptCorrectionSheet: View {
    let segment: ProjectedTranscriptSegment
    let onSave: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text: String

    init(segment: ProjectedTranscriptSegment, onSave: @escaping (String) -> Void) {
        self.segment = segment
        self.onSave = onSave
        _text = State(initialValue: segment.text)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Correct Transcript", systemImage: "pencil.and.outline")
                .font(.title2.weight(.semibold))
            Text("This updates the source transcript. Regenerate captions to apply the correction to an existing caption track.")
                .font(.callout)
                .foregroundStyle(.secondary)

            TextEditor(text: $text)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
                .frame(minHeight: 100)

            HStack {
                Text(segment.role.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Save") {
                    onSave(text)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 460)
    }
}

struct CaptionCueEditorRow: View {
    let cue: TimelineCaptionCue
    let isSelected: Bool
    let timecode: String
    let onSelect: () -> Void
    let onSave: (String) -> Void
    let onDelete: () -> Void

    @State private var draft: String
    @FocusState private var isEditing: Bool

    init(
        cue: TimelineCaptionCue,
        isSelected: Bool,
        timecode: String,
        onSelect: @escaping () -> Void,
        onSave: @escaping (String) -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.cue = cue
        self.isSelected = isSelected
        self.timecode = timecode
        self.onSelect = onSelect
        self.onSave = onSave
        self.onDelete = onDelete
        _draft = State(initialValue: cue.text)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Button(action: onSelect) {
                Text(timecode)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 40, alignment: .trailing)
            }
            .buttonStyle(.plain)

            TextField("Caption text", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...3)
                .focused($isEditing)
                .onSubmit { commit() }

            Button(role: .destructive, action: onDelete) {
                Image(systemName: "trash")
                    .frame(width: 16, height: 16)
            }
            .buttonStyle(.borderless)
            .reccyAccessibleControl("Delete caption")
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .background(
            isSelected ? Color.accentColor.opacity(0.10) : Color.clear,
            in: RoundedRectangle(cornerRadius: 8)
        )
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded(onSelect))
        .onChange(of: isEditing) { wasEditing, isEditing in
            if wasEditing && !isEditing { commit() }
        }
        .onChange(of: cue.text) { _, text in
            guard !isEditing else { return }
            draft = text
        }
    }

    private func commit() {
        let normalized = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else {
            draft = cue.text
            return
        }
        draft = normalized
        if normalized != cue.text { onSave(normalized) }
    }
}

/// Direct manipulation for an active overlay-video clip. The outline updates at
/// pointer rate while AVFoundation rebuilds once on commit, keeping editing
/// responsive without asking the compositor to reconstruct on every mouse event.
struct VideoOverlayManipulator: View {
    let clip: TimelineClip
    let renderSize: CGSize
    let isSelected: Bool
    let onSelect: () -> Void
    let onCommit: (TimelineVideoLayout) -> Void
    let onReset: () -> Void

    @State private var draftLayout: TimelineVideoLayout?
    @State private var isHovering = false

    var body: some View {
        GeometryReader { geometry in
            let videoRect = timelineAspectFitRect(content: renderSize, in: geometry.size)
            let layout = (draftLayout ?? clip.videoLayout ?? .defaultCamera).clamped()
            let overlayRect = CGRect(
                x: videoRect.minX + CGFloat(layout.x) * videoRect.width,
                y: videoRect.minY + CGFloat(layout.y) * videoRect.height,
                width: CGFloat(layout.width) * videoRect.width,
                height: CGFloat(layout.height) * videoRect.height
            )

            ZStack(alignment: .topLeading) {
                overlayControl(layout: layout, overlayRect: overlayRect, videoRect: videoRect)

                if isSelected {
                    resizeHandle(overlayRect: overlayRect, videoRect: videoRect)
                }
            }
        }
    }

    private func overlayControl(
        layout: TimelineVideoLayout,
        overlayRect: CGRect,
        videoRect: CGRect
    ) -> some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(.clear)
            .contentShape(Rectangle())
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(
                        isSelected || isHovering ? Color.accentColor : .white.opacity(0.45),
                        style: StrokeStyle(lineWidth: isSelected ? 2 : 1, dash: isSelected ? [] : [5, 4])
                    )
            }
            .frame(width: overlayRect.width, height: overlayRect.height)
            .offset(x: overlayRect.minX, y: overlayRect.minY)
            .onHover { isHovering = $0 }
            .simultaneousGesture(TapGesture().onEnded(onSelect))
            .gesture(moveGesture(videoRect: videoRect))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(clip.name) video overlay")
            .accessibilityValue(accessibilityValue(for: layout))
            .accessibilityHint("Activate to select. Additional actions move, resize, or reset the overlay video.")
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { onSelect() }
            .accessibilityActions {
                Button("Move Left") {
                    commitAccessibilityLayout { $0.movedBy(x: -0.02, y: 0) }
                }
                Button("Move Right") {
                    commitAccessibilityLayout { $0.movedBy(x: 0.02, y: 0) }
                }
                Button("Move Up") {
                    commitAccessibilityLayout { $0.movedBy(x: 0, y: -0.02) }
                }
                Button("Move Down") {
                    commitAccessibilityLayout { $0.movedBy(x: 0, y: 0.02) }
                }
                Button("Make Smaller") {
                    commitAccessibilityLayout { $0.scaledBy(1 / 1.1) }
                }
                Button("Make Larger") {
                    commitAccessibilityLayout { $0.scaledBy(1.1) }
                }
                Button("Reset Position and Size", action: onReset)
            }
    }

    private func resizeHandle(overlayRect: CGRect, videoRect: CGRect) -> some View {
        Circle()
            .fill(Color.accentColor)
            .overlay(Circle().stroke(.white, lineWidth: 2))
            .frame(width: 14, height: 14)
            .position(x: overlayRect.maxX, y: overlayRect.maxY)
            .shadow(color: .black.opacity(0.35), radius: 2)
            .highPriorityGesture(resizeGesture(videoRect: videoRect))
            .pointerStyle(.frameResize(position: .bottomTrailing))
            .accessibilityHidden(true)
    }

    private func moveGesture(videoRect: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                onSelect()
                draftLayout = movedLayout(
                    clip.videoLayout ?? .defaultCamera,
                    translation: value.translation,
                    videoRect: videoRect
                )
            }
            .onEnded { value in
                let final = movedLayout(
                    clip.videoLayout ?? .defaultCamera,
                    translation: value.translation,
                    videoRect: videoRect
                )
                onCommit(final)
                draftLayout = nil
            }
    }

    private func resizeGesture(videoRect: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                onSelect()
                draftLayout = resizedLayout(
                    clip.videoLayout ?? .defaultCamera,
                    translation: value.translation,
                    videoRect: videoRect
                )
            }
            .onEnded { value in
                let final = resizedLayout(
                    clip.videoLayout ?? .defaultCamera,
                    translation: value.translation,
                    videoRect: videoRect
                )
                onCommit(final)
                draftLayout = nil
            }
    }

    private func accessibilityValue(for layout: TimelineVideoLayout) -> String {
        "\(isSelected ? "Selected" : "Not selected"), "
            + "position \(Int(layout.x * 100)) by \(Int(layout.y * 100)) percent, "
            + "size \(Int(layout.width * 100)) by \(Int(layout.height * 100)) percent"
    }

    private func commitAccessibilityLayout(
        _ transform: (TimelineVideoLayout) -> TimelineVideoLayout
    ) {
        onSelect()
        onCommit(transform(clip.videoLayout ?? .defaultCamera))
    }

    private func movedLayout(
        _ original: TimelineVideoLayout,
        translation: CGSize,
        videoRect: CGRect
    ) -> TimelineVideoLayout {
        guard videoRect.width > 0, videoRect.height > 0 else { return original.clamped() }
        return original.movedBy(
            x: Double(translation.width / videoRect.width),
            y: Double(translation.height / videoRect.height)
        )
    }

    private func resizedLayout(
        _ original: TimelineVideoLayout,
        translation: CGSize,
        videoRect: CGRect
    ) -> TimelineVideoLayout {
        let original = original.clamped()
        guard videoRect.width > 0,
              videoRect.height > 0,
              original.width > 0,
              original.height > 0
        else { return original }
        let horizontalScale = (original.width + Double(translation.width / videoRect.width)) / original.width
        let verticalScale = (original.height + Double(translation.height / videoRect.height)) / original.height
        let requestedScale = max(horizontalScale, verticalScale)
        let minimumScale = max(0.08 / original.width, 0.08 / original.height)
        let maximumScale = min(
            (1 - original.x) / original.width,
            (1 - original.y) / original.height
        )
        let scale = min(max(requestedScale, minimumScale), maximumScale)
        return TimelineVideoLayout(
            x: original.x,
            y: original.y,
            width: original.width * scale,
            height: original.height * scale
        ).clamped()
    }
}
