import AppKit
import NotanCore
import SwiftUI
import UniformTypeIdentifiers

public struct ContentView: View {
    @State private var model: FitModel
    @State private var original: CGImage?
    @State private var holdingOriginal = false
    @State private var importing = false

    private let initialPhoto: URL?

    /// `initialPhoto` is opened as soon as the window appears.
    @MainActor
    public init(model: FitModel? = nil, initialPhoto: URL? = nil) {
        _model = State(initialValue: model ?? FitModel())
        self.initialPhoto = initialPhoto
    }

    public var body: some View {
        VStack(spacing: 0) {
            kindTabs
            Divider()
            controls
            Divider()
            HStack(spacing: 0) {
                pictureArea
                Divider()
                lockPanel
            }
            Divider()
            levelBar
        }
        .frame(minWidth: 900, minHeight: 560)
        .background(.windowBackground)
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            model.open(url)
            return true
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image]) { result in
            if case .success(let url) = result { model.open(url) }
        }
        .alert(
            "Notan", isPresented: Binding(
                get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
        ) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .onOpenURL { model.open($0) }
        .onAppear { if let initialPhoto { model.open(initialPhoto) } }
        .onChange(of: model.photoURL, initial: true) { _, url in
            original = url.flatMap { loadPreview(url: $0, maxPixelSize: 2048) }
        }
    }

    // MARK: Top

    /// What the picture is built from, as tabs across the top: each has its own result
    /// and, below, only the controls that apply to it.
    private var kindTabs: some View {
        Picker("Kind", selection: $model.settings.kind) {
            Text("Curves").tag(ShapeKind.curves)
            Text("Tiles").tag(ShapeKind.tiles)
            Text("Curved tiles").tag(ShapeKind.curved)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.large)
        .fixedSize()
        .help(
            "Curves: curved shapes laid over one another, fitted with Start. Tiles: straight-edged tiles that share edges and never overlap, fitted with Start. Curved tiles: tiles whose edges have been bent to follow the photo, made from Tiles with Convert. Each tab keeps its own result."
        )
        .disabled(model.isRefining)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
    }

    private var controls: some View {
        VStack(spacing: 8) {
            HStack(spacing: 16) {
                Button("Open…") { importing = true }
                if !model.isCurved {
                    Picker(model.isTiling ? "Tiles" : "Shapes", selection: $model.settings.totalShapes) {
                        ForEach(FitModel.shapeChoices, id: \.self) { Text("\($0)").tag($0) }
                    }
                    .fixedSize()
                    Picker("Size", selection: $model.settings.workingSize) {
                        ForEach(FitModel.sizeChoices, id: \.self) { Text("\($0) px").tag($0) }
                    }
                    .fixedSize()
                }
                Picker("Min width", selection: $model.settings.minWidth) {
                    ForEach(FitModel.minWidthChoices, id: \.self) { width in
                        Text(width == 0 ? "Off" : "\(Int(width)) px").tag(width)
                    }
                }
                .fixedSize()
                .help(
                    model.isTiling
                        ? "Keeps tiles from being cut into slivers: no cut may leave a piece thinner than this."
                        : "Keeps shapes from thinning into slivers and spikes. The value is the narrowest allowed at the last level; earlier shapes must be wider."
                )
                if !model.isTiling { foldControls }
                if !model.isCurved {
                    Toggle("Gradients", isOn: $model.settings.gradients)
                        .toggleStyle(.checkbox)
                        .help(
                            "Fills each shape or tile with a linear gradient between two colours instead of one flat colour. Smooth areas such as sky come closer to the photo; each one costs 11 more bytes."
                        )
                }
                LabeledContent("Steps") {
                    TextField("Steps", value: $model.settings.stepsPerStage, format: .number)
                        .labelsHidden()
                        .frame(width: 56)
                        .multilineTextAlignment(.trailing)
                }
                .fixedSize()
                .help(
                    model.isCurved
                        ? "Optimisation steps for a conversion, \(FitModel.stepsRange.lowerBound) to \(FitModel.stepsRange.upperBound)"
                        : "Optimisation steps per stage, \(FitModel.stepsRange.lowerBound) to \(FitModel.stepsRange.upperBound)")
                Spacer()
            }
            .disabled(model.isFitting)
            HStack(spacing: 16) {
                if model.isTiling {
                    Picker("Cuts", selection: $model.settings.tileOrder) {
                        Text("Strict tree").tag(TileOrder.tree)
                        Text("Worst first").tag(TileOrder.worst)
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                    .help(
                        "Strict tree: every tile is cut once more at each level. Worst first: the tiles that gain most are cut first."
                    )
                    InfoButton(
                        about: "Cuts",
                        entries: [
                            (
                                "Strict tree",
                                "At each stage every tile is cut in two, so the number of tiles doubles from level to level: 1, 2, 4, 8 and so on. Every part of the picture is divided equally often, whether it needs it or not."
                            ),
                            (
                                "Worst first",
                                "At each stage only the tiles that a cut improves most are cut. Detailed parts of the picture get many small tiles and plain parts keep a few large ones. This usually gives a better picture for the same number of tiles."
                            ),
                        ])
                }
                Picker("Levels", selection: $model.settings.mode) {
                    Text("Re-fit").tag(LevelMode.refit)
                    Text("Prefix").tag(LevelMode.prefix)
                }
                .pickerStyle(.segmented)
                .fixedSize()
                .help(
                    model.isTiling
                        ? "Re-fit: every corner keeps moving at every level. Prefix: a tile's outline is fixed once it is cut, so each level's tiles are made up exactly of the next level's."
                        : "Re-fit: every level is re-optimised as a whole. Prefix: each level is exactly the first shapes of the next."
                )
                .disabled(model.isRefining)
                InfoButton(
                    about: "Levels",
                    entries: model.isTiling
                        ? [
                            (
                                "Re-fit",
                                "At every stage all corners of all tiles keep moving. Each level is the best tiling found with that many tiles, but a tile has a different outline on every level."
                            ),
                            (
                                "Prefix",
                                "A tile's outline is fixed once it has been cut. Each level's tiles are made up exactly of the next level's, so the levels nest. The fit is somewhat worse at the same number of tiles."
                            ),
                        ]
                        : [
                            (
                                "Re-fit",
                                "At every stage all shapes are adjusted again, the earlier ones too. Each level is the best picture found with that many shapes, but a shape differs from level to level."
                            ),
                            (
                                "Prefix",
                                "A shape is fixed once its stage ends. Each level is exactly the first shapes of the next, so one list of shapes holds every level. The fit is somewhat worse at the same number of shapes."
                            ),
                        ])
                Divider().frame(height: 16)
                Text(model.selectionLabel)
                    .foregroundStyle(model.selected.isEmpty ? .secondary : .primary)
                    .help(
                        model.isTiling
                            ? "Click a tile to select it; Shift-click to add one to the selection or take it out; click outside the picture or press Esc to select the whole picture again. A selected tile stays selected as you move through the levels."
                            : "Click a shape, or a gap between shapes, to select it; Shift-click to add one to the selection or take it out; click outside the picture or press Esc to select the whole picture again.")
                Button("Parent") { model.selectParent() }
                    .disabled(model.selection == nil || model.isFitting)
                    .help(
                        model.isTiling
                            ? "Select the tile this one was cut from. Needs exactly one tile selected."
                            : "Select the shape this one was fitted inside. Needs exactly one shape selected.")
                Spacer()
                if !model.isCurved { fitButtons }
            }
            if model.isTiling { convertRow }
        }
        .padding(12)
    }

    /// Refine and Start, for the kinds that are fitted from the photo.
    @ViewBuilder private var fitButtons: some View {
                Button("Refine selection") { model.refine() }
                    .disabled(!model.canRefine)
                    .help(
                        model.isTiling
                            ? "Cut each selected tile further, zoomed into that part of the photo, using the settings above. The finer tiles take the tile's place. Several tiles are refined side by side."
                            : "Fit finer shapes only inside each selected shape, zoomed into that part of the photo, using the settings above. Several shapes are refined side by side."
                    )
                // Return starts a fit, but must not restart one that is already running.
                Button(model.isFitting ? "Restart" : "Start") { model.start() }
                    .keyboardShortcut(model.isFitting ? nil : .defaultAction)
                    .disabled(model.photoURL == nil || model.isRefining)
    }

    /// The settings that keep curved shapes from crossing over themselves.
    @ViewBuilder private var foldControls: some View {
                Toggle("Limit folds", isOn: $model.settings.limitsFolds)
                    .toggleStyle(.checkbox)
                    .help(
                        "Keeps shapes from crossing over themselves, as set by Folds and Strength. Off, shapes may fold as they like: the fit is a little closer and takes about a third less time, and most shapes end up crossing themselves."
                    )
                LabeledContent("Folds") {
                    HStack(spacing: 4) {
                        Slider(
                            value: $model.settings.foldTolerance,
                            in: 0...FitSettings.maxFoldTolerance, step: 0.05
                        )
                        .frame(width: 80)
                        Text(FitModel.foldLabel(model.settings.foldTolerance))
                            .monospacedDigit()
                            .frame(width: 36, alignment: .leading)
                    }
                }
                .disabled(!model.settings.limitsFolds)
                .help(
                    "How far a shape may fold over itself. At None, no outline crosses itself. At Any, nothing is checked. In between, a shape may fold that far: 100% would be a bow-tie. Thin tails that cross themselves fold very little, so any setting above None lets them through."
                )
                LabeledContent("Strength") {
                    HStack(spacing: 4) {
                        Slider(
                            value: Binding(
                                get: { Double(FitModel.foldStrengthIndex(model.settings.foldStrength)) },
                                set: {
                                    model.settings.foldStrength =
                                        FitModel.foldStrengthChoices[Int($0.rounded())]
                                }),
                            in: 0...Double(FitModel.foldStrengthChoices.count - 1), step: 1
                        )
                        .frame(width: 60)
                        Text(FitModel.foldStrengthLabel(model.settings.foldStrength))
                            .monospacedDigit()
                            .frame(width: 40, alignment: .leading)
                    }
                }
                .disabled(model.settings.allowsAnyFold)  // includes Limit folds off
                .help(
                    "How strongly shapes are held to the Folds setting. With Folds at None no outline can cross itself whatever this is, and it only sets how much shapes that curl round something are discouraged. With Folds higher, it is what keeps shapes from folding further than allowed. Higher values follow the photo less closely."
                )
    }

    /// Converting tiles to curved tiles.
    private var convertRow: some View {
        HStack(spacing: 16) {
            Picker("Bend", selection: $model.convertMode) {
                Text("Edges only").tag(ConvertMode.edges)
                Text("Edges and corners").tag(ConvertMode.corners)
            }
            .pickerStyle(.segmented)
            .fixedSize()
            .help(
                "What Convert may move. Edges only: every corner stays where it is and the edges between corners bend. Edges and corners: the corners move as well."
            )
            InfoButton(
                about: "Bend",
                entries: [
                    (
                        "Edges only",
                        "Every corner of every tile stays exactly where it is. Each straight edge between two tiles becomes a curve, bent to follow the photo. The edges along the border of the picture stay straight."
                    ),
                    (
                        "Edges and corners",
                        "The edges bend, and the corners move too, so the tiles can shift as well as change shape. Corners on the border of the picture move along it. This usually comes closer to the photo."
                    ),
                ])
            LabeledContent("Resistance") {
                HStack(spacing: 4) {
                    Slider(value: $model.resistance, in: 0...1, step: 0.05)
                        .frame(width: 120)
                    Text(FitModel.resistanceLabel(model.resistance))
                        .monospacedDigit()
                        .frame(width: 40, alignment: .leading)
                }
            }
            .help(
                "How strongly Convert holds edges and corners where the tiles have them. At None they go wherever fits the photo best. Higher, they move less, and the picture stays closer to the straight-edged tiles."
            )
            Spacer()
            Button(model.isCurved ? "Convert again" : "Convert") { model.convert() }
                .disabled(!model.canConvert)
                .help(
                    model.isCurved
                        ? "Convert the same tiles again with Bend, Resistance and Steps as they are now. The new curved tiles replace these. To convert another level of the tiles, go to the Tiles tab."
                        : "Make curved tiles from the tiles of the level shown: the edges between tiles bend to follow the photo. Uses Bend, Resistance and Steps. The result opens in the Curved tiles tab, where level 0 is the tiles as they were and level 1 the curved ones."
                )
        }
        .disabled(model.isFitting)
    }

    // MARK: Middle

    private var pictureArea: some View {
        ZStack {
            PictureView(
                picture: model.shownPicture, original: original,
                showsOriginal: holdingOriginal || (model.shownPicture == nil && original != nil),
                maxDepth: model.shownDepth, selectedShapes: model.selectedShapes,
                backgroundSelected: model.backgroundSelected,
                selectedGapMasks: model.selectedGapMasks, selectedTiles: model.selectedTiles,
                onClick: { model.select(at: $0, toggling: $1) })
            if model.photoURL == nil {
                Text("Drop a photo here")
                    .font(.title2)
                    .foregroundStyle(.secondary)
            } else if model.isCurved, model.levels.isEmpty, !model.isFitting {
                // Curved tiles are made from tiles, so an empty tab says where to go.
                VStack(spacing: 10) {
                    Text("No curved tiles yet")
                        .font(.title2)
                    Text(
                        "Curved tiles are made from tiles. Fit the photo in the Tiles tab with these Cuts and Levels, show the level you want, and press Convert."
                    )
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    Button("Go to Tiles") { model.settings.kind = .tiles }
                }
                .padding(20)
                .frame(maxWidth: 360)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Side

    /// The refined areas as a tree: level, then area, then what was refined inside it.
    private var lockPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Refined areas")
                .font(.headline)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .help(
                    model.isTiling
                        ? "With Prefix levels a refined tile is locked: on every later level it stays as it was refined. Click the lock to switch that off or on for one tile; click a name to go to it. With Re-fit levels a tile has another outline on every level, so a refined tile shows only on the level it was refined on."
                        : "A refined area is locked: on every later level it stays as it was refined, painted on top. Click the lock to switch that off or on for one area; click a name to go to it."
                )
            Divider()
            if model.lockTree.isEmpty {
                Text("None yet. Select a \(model.isTiling ? "tile" : "shape") and choose Refine selection.")
                    .foregroundStyle(.secondary)
                    .padding(12)
                Spacer()
            } else {
                List(model.lockTree, children: \.children) { node in
                    HStack(spacing: 6) {
                        if let isLocked = node.isLocked {
                            Button {
                                model.setLocked(!isLocked, area: node)
                            } label: {
                                Image(systemName: isLocked ? "lock.fill" : "lock.open")
                                    .foregroundStyle(isLocked ? .primary : .secondary)
                                    .frame(width: 16)
                            }
                            .buttonStyle(.plain)
                            .disabled(model.isFitting)
                            .help(
                                isLocked
                                    ? "Locked: stays on top on later levels. Click to unlock."
                                    : "Unlocked: not kept on top on later levels. Click to lock.")
                        }
                        Text(node.title)
                            .fontWeight(node.kind == .level ? .semibold : .regular)
                            .foregroundStyle(node.kind == .inside ? .secondary : .primary)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { if node.kind != .inside { model.show(area: node) } }
                }
                .listStyle(.sidebar)
            }
        }
        .frame(width: 220)
    }

    // MARK: Bottom

    private var stopLabel: String {
        guard !model.levels.isEmpty else { return "" }
        // While the whole picture is being fitted, count against the stages still to come.
        if model.selected.isEmpty, !model.isRefining, !model.isConverting,
            case .fitting(_, let stageCount) = model.status
        {
            return "\(model.sliderStop) of \(stageCount)"
        }
        if model.selected.count > 1, !model.isTiling { return "" }
        return "\(model.sliderStop) of \(model.sliderLast)"
    }

    private var levelBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text(model.sliderStepsSelection ? "Level in selection" : "Level")
                    .frame(minWidth: 116, alignment: .leading)
                    .help(
                        model.isTiling
                            ? "Steps through the levels of the picture, or of the selected tile if it has been refined. Selected tiles stay selected: on a later level as the pieces they were cut into, on an earlier one as the tile they were cut from."
                            : "Steps through the levels of the selected shape, or of the whole picture when nothing is selected. With several shapes selected it is off.")
                Slider(
                    value: Binding(
                        get: { Double(model.sliderStop) },
                        set: { model.userMovedSlider(to: Int($0.rounded())) }),
                    in: 0...Double(max(model.sliderLast, 1)), step: 1
                )
                .disabled(model.sliderLast < 1 || model.isRefining)
                Text(stopLabel)
                    .monospacedDigit()
                    .frame(minWidth: 64, alignment: .trailing)
            }
            // Depth is about refinements, which tiles do not have.
            if !model.isTiling {
            HStack(spacing: 12) {
                Text("Depth")
                    .frame(minWidth: 116, alignment: .leading)
                    .help("How many layers of refinement inside shapes are shown, across the whole picture")
                Slider(
                    value: Binding(
                        get: { Double(model.shownDepth) },
                        set: { model.setDepth(Int($0.rounded())) }),
                    in: 0...Double(max(model.maxDepth, 1)), step: 1
                )
                .disabled(model.maxDepth < 1 || model.isRefining)
                Text(model.levels.isEmpty ? "" : "\(model.shownDepth) of \(model.maxDepth)")
                    .monospacedDigit()
                    .frame(minWidth: 64, alignment: .trailing)
            }
            }
            HStack(spacing: 12) {
                Text(model.caption.isEmpty ? " " : model.caption)
                    .monospacedDigit()
                Spacer()
                Text("Hold: original")
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        holdingOriginal ? AnyShapeStyle(.selection) : AnyShapeStyle(.quaternary),
                        in: RoundedRectangle(cornerRadius: 6)
                    )
                    .opacity(original == nil ? 0.4 : 1)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { _ in holdingOriginal = original != nil }
                            .onEnded { _ in holdingOriginal = false })
                    .help("Press and hold to compare with the original photo")
            }
            HStack(spacing: 12) {
                statusView
                Spacer()
                Button("Export SVG…") { exportSVG() }
                    .disabled(model.levels.isEmpty)
            }
        }
        .padding(12)
        .background {
            // Left and right arrows step through the levels from anywhere in the window.
            Group {
                Button("") { model.userMovedSlider(to: model.sliderStop - 1) }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                    .disabled(model.sliderLast < 1)
                Button("") { model.userMovedSlider(to: model.sliderStop + 1) }
                    .keyboardShortcut(.rightArrow, modifiers: [])
                    .disabled(model.sliderLast < 1)
                // Esc goes back to the whole picture.
                Button("") { model.select(at: nil) }
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.selected.isEmpty)
            }
            .opacity(0)
        }
    }

    @ViewBuilder private var statusView: some View {
        switch model.status {
        case .idle:
            Text(model.photoURL == nil ? " " : "Ready").foregroundStyle(.secondary)
        case .fitting(let stage, let stageCount):
            Text(
                model.isConverting
                    ? "Converting, step \(stage) of \(stageCount)"
                    : "\(model.isRefining ? "Refining" : "Fitting") stage \(max(stage, 1)) of \(stageCount)")
            ProgressView(value: Double(stage), total: Double(max(stageCount, 1)))
                .frame(width: 160)
            Button("Cancel") { model.cancel() }
        case .done:
            Text("Done").foregroundStyle(.secondary)
        case .cancelled:
            Text("Cancelled").foregroundStyle(.secondary)
        }
    }

    private func exportSVG() {
        guard let level = model.shownLevel else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.svg]
        let base = model.photoURL?.deletingPathExtension().lastPathComponent ?? "picture"
        panel.nameFieldStringValue = "\(base)-\(level.picture.shapes.count)-shapes.svg"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try model.exportSVG(to: url)
        } catch {
            model.errorMessage = error.localizedDescription
        }
    }
}

/// A small "i" button that opens a popover explaining each choice of the control next
/// to it.
private struct InfoButton: View {
    let about: String
    let entries: [(name: String, text: String)]
    @State private var showing = false

    var body: some View {
        Button {
            showing.toggle()
        } label: {
            Image(systemName: "info.circle")
        }
        .buttonStyle(.borderless)
        .padding(.leading, -10)
        .help("What the choices for \(about) mean")
        .accessibilityLabel("About \(about)")
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(entries, id: \.name) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.name).font(.headline)
                        Text(entry.text).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(14)
            .frame(width: 320, alignment: .leading)
        }
    }
}
