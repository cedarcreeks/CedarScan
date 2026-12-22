import AppKit
import SwiftUI
import CedarScanKit

/// `@State` is a macro whose plugin ships only with Xcode; the property wrapper itself is the same, so the Command
/// Line Tools build with this name. Works with Xcode too.
typealias ViewState = SwiftUI.State

/// The whole scanning window: settings on the left, the preview with its frames on the right, the status bar below.
public struct ScanView: View {
    @ObservedObject var model: AppModel
    /// Read here so that choosing another language redraws the whole window in it.
    @AppStorage(Tx.languageKey) private var language = Language.en.rawValue

    public init(model: AppModel) { self.model = model }

    public var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                SettingsPanel(model: model)
                    .frame(minWidth: 300, idealWidth: 330, maxWidth: 380)
                PreviewPane(model: model)
                    .frame(minWidth: 480)
            }
            Divider()
            StatusBar(model: model)
        }
        .id(language)
        .frame(minWidth: 860, minHeight: 560)
    }
}

struct SettingsPanel: View {
    @ObservedObject var model: AppModel

    private var busy: Bool { model.phase == .busy }

    var body: some View {
        Form {
            Section(Tx.t("original")) {
                Picker(Tx.t("source"), selection: Binding(
                    get: { model.settings.source },
                    set: { s in Task { await model.setSource(s) } }
                )) {
                    ForEach(model.sources, id: \.self) { Text(Tx.t("src." + $0.rawValue)).tag($0) }
                }
                if model.ownDriver != nil {
                    Picker(Tx.t("driver"), selection: Binding(
                        get: { model.usesOwnDriver },
                        set: { own in Task { await model.setOwnDriver(own) } }
                    )) {
                        Text(Tx.t("driver.epson")).tag(false)
                        Text(Tx.t("driver.own")).tag(true)
                    }
                }
            }
            Section(Tx.t("destination")) {
                Picker(Tx.t("imageType"), selection: $model.settings.imageType) {
                    ForEach(model.settings.source.imageTypes, id: \.self) { Text(Tx.t("it." + $0.rawValue)).tag($0) }
                }
                Picker(Tx.t("resolution"), selection: $model.settings.resolution) {
                    let all = model.resolutions, film = model.settings.source.isFilm
                    let real = all.filter { !model.isInterpolated($0) }, more = all.filter { model.isInterpolated($0) }
                    ForEach(real, id: \.self) { r in Text(Tx.resolutionLabel(r, film: film, interpolated: false)).tag(r) }
                    if !real.isEmpty && !more.isEmpty { Divider() }
                    ForEach(more, id: \.self) { r in Text(Tx.resolutionLabel(r, film: film, interpolated: true)).tag(r) }
                }
            }
            Section(Tx.t("adjustments")) {
                levelPicker(Tx.t("unsharp"), \.unsharpMask, prefix: "lvl.", count: 4)
                if !model.settings.source.isFilm { levelPicker(Tx.t("descreen"), \.descreening, prefix: "ds.", count: 5) }
                levelPicker(Tx.t("backlight"), \.backlightCorrection, prefix: "lvl.", count: 4)
                levelPicker(Tx.t("dust"), \.dustRemoval, prefix: "lvl.", count: 4)
                Toggle(Tx.t("colorRestoration"), isOn: $model.settings.corrections.colorRestoration)
            }
            Section(Tx.t("file")) {
                HStack {
                    Text(model.folder.path).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    Spacer()
                    Button(Tx.t("choose")) { chooseFolder() }
                }
                TextField(Tx.t("prefix"), text: $model.settings.prefix)
                Stepper("\(Tx.t("start")): \(model.settings.startNumber)", value: $model.settings.startNumber, in: 0...99_999)
                Picker(Tx.t("format"), selection: $model.settings.format) {
                    ForEach(FileFormat.allCases, id: \.self) { Text($0.rawValue.uppercased()).tag($0) }
                }
                Picker(Tx.t("rotate"), selection: $model.settings.rotation) {
                    ForEach(Rotation.allCases, id: \.self) { Text(Tx.t("rot.\($0.rawValue)")).tag($0) }
                }
            }
            if model.settings.source.isFilm {
                Section(Tx.t("frames")) {
                    Picker(Tx.t("crop"), selection: $model.crop) {
                        ForEach(FrameCrop.allCases, id: \.self) { Text(Tx.t("crop.\($0.rawValue)")).tag($0) }
                    }
                    .help(Tx.t("crop.help"))
                    .onChange(of: model.crop) { _ in model.save(); model.detectFrames() }
                    if model.crop == .tight {
                        Stepper(String(format: "\(Tx.t("margin")): %.1f", model.marginMM), value: $model.marginMM, in: 0...3, step: 0.5)
                            .onChange(of: model.marginMM) { _ in model.detectFrames() }
                    }
                    HStack {
                        Button(Tx.t("all")) { model.selectAll(true) }
                        Button(Tx.t("none")) { model.selectAll(false) }
                    }
                }
            }
            if let p = model.problem {
                Text(p).foregroundStyle(.red).font(.callout)
            }
        }
        .formStyle(.grouped)
        .disabled(busy || model.phase != .ready)
        .onChange(of: model.settings) { _ in model.save() }
    }

    private func levelPicker(_ title: String, _ kp: WritableKeyPath<Corrections, Int>, prefix: String, count: Int) -> some View {
        Picker(title, selection: Binding(
            get: { model.settings.corrections[keyPath: kp] },
            set: { model.settings.corrections[keyPath: kp] = $0 }
        )) {
            ForEach(0..<count, id: \.self) { Text(Tx.t(prefix + "\($0)")).tag($0) }
        }
    }

    private func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.directoryURL = model.folder
        if p.runModal() == .OK, let u = p.url { model.folder = u; model.save() }
    }
}

struct PreviewPane: View {
    @ObservedObject var model: AppModel
    @ViewState private var drag: (CGPoint, CGPoint)?

    var body: some View {
        if model.settings.source.isFilm && model.shown != nil {
            // the strip as the scanner sees it, at its own height (at most 45 % of the pane), and below it the chosen
            // frame, large and positive, in all the rest
            GeometryReader { geo in
                let d = PreviewGeometry(imageSize: model.previewSize, viewSize: geo.size, rotated: model.geometryRotated).displaySize
                let natural = d.width > 0 ? geo.size.width * d.height / d.width + 16 : 120
                let stripHeight = min(max(natural, 90), geo.size.height * 0.45)
                VStack(spacing: 0) {
                    strip.frame(height: stripHeight)
                    Divider()
                    FrameDetail(model: model).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        } else {
            strip
        }
    }

    private var strip: some View {
        GeometryReader { geo in
            let g = PreviewGeometry(imageSize: model.previewSize, viewSize: geo.size, rotated: model.geometryRotated)
            ZStack(alignment: .topLeading) {
                Color(nsColor: .underPageBackgroundColor)
                if let img = model.shown {
                    Image(decorative: img, scale: 1)
                        .resizable()
                        .interpolation(.medium)
                        .frame(width: g.imageFrame.width, height: g.imageFrame.height)
                        .offset(x: g.imageFrame.minX, y: g.imageFrame.minY)
                        .gesture(dragGesture(g))
                    ForEach(Array(model.marquees.enumerated()), id: \.element.id) { i, m in
                        marquee(m, number: i + 1, in: g)
                    }
                    if let (a, b) = drag {
                        let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
                        Rectangle().strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
                            .frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY)
                            .allowsHitTesting(false)
                    }
                } else {
                    Text(model.settings.source.isFilm ? Tx.t("hint.film") : Tx.t("hint.flatbed"))
                        .foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .frame(width: geo.size.width, height: geo.size.height)
                }
            }
        }
    }

    /// A frame on the strip: clicking it shows it large below; its box (top left) puts it in or out of the scan.
    private func marquee(_ m: Marquee, number: Int, in g: PreviewGeometry) -> some View {
        let r = g.toView(m.rect)
        let color: Color = m.selected ? .accentColor : .gray
        let isFocused = model.focused == m.id
        return ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(color.opacity(m.selected ? 0.12 : 0.02))
                .overlay(Rectangle().strokeBorder(color, lineWidth: m.selected ? 2.5 : 1))
                .overlay(Rectangle().strokeBorder(Color.white, lineWidth: isFocused ? 2 : 0).padding(3))
            Button { model.toggle(m.id) } label: {
                HStack(spacing: 2) {
                    Image(systemName: m.selected ? "checkmark.square.fill" : "square")
                    Text("\(number)")
                }
                .font(.caption.bold()).padding(.horizontal, 4).padding(.vertical, 1)
                .background(color).foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .help(Tx.t("include"))
        }
        .frame(width: r.width, height: r.height)
        .contentShape(Rectangle())
        .onTapGesture { model.focus(m.id) }
        .contextMenu { if m.manual { Button(Tx.t("remove")) { model.remove(m.id) } } }
        .offset(x: r.minX, y: r.minY)
    }

    private func dragGesture(_ g: PreviewGeometry) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .local)
            .onChanged { v in
                let o = g.imageFrame.origin
                drag = (CGPoint(x: v.startLocation.x + o.x, y: v.startLocation.y + o.y),
                        CGPoint(x: v.location.x + o.x, y: v.location.y + o.y))
            }
            .onEnded { _ in
                if let (a, b) = drag {
                    model.addManual(g.toImage(CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))))
                }
                drag = nil
            }
    }
}

/// The frame chosen on the strip, large: a negative shown positive (a quick conversion, for choosing), turned as its scan
/// will be saved; with the frame's number, the way to the next one and whether it goes into the scan.
struct FrameDetail: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 8) {
            if let img = model.detail, let i = model.focusedIndex {
                let id = model.marquees[i].id, count = model.marquees.count
                Image(decorative: img, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .help(Tx.t("detail.note"))
                // two rows that fit the narrowest pane (480 points): wider, they pushed the pane and cut the strip
                HStack(spacing: 10) {
                    Button { model.focusStep(-1) } label: { Image(systemName: "chevron.left") }
                        .keyboardShortcut(.leftArrow, modifiers: [])
                        .help(Tx.t("prev")).disabled(i == 0)
                    Text(String(format: Tx.t("frameOf"), i + 1, count)).monospacedDigit().fixedSize()
                    Button { model.focusStep(1) } label: { Image(systemName: "chevron.right") }
                        .keyboardShortcut(.rightArrow, modifiers: [])
                        .help(Tx.t("next")).disabled(i == count - 1)
                    Spacer(minLength: 8)
                    Toggle(Tx.t("include"), isOn: Binding(
                        get: { model.marquees.first(where: { $0.id == id })?.selected ?? false },
                        set: { model.setSelected(id, $0) }))
                        .fixedSize()
                }
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Picker("", selection: $model.look) {
                        ForEach(PositivePreview.Look.allCases, id: \.self) { Text(Tx.t("look." + $0.rawValue)).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    Text(Tx.t("detail.note")).font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                Text(Tx.t("detail.hint"))
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(10)
    }
}

struct StatusBar: View {
    @ObservedObject var model: AppModel
    @AppStorage(Tx.languageKey) private var language = Language.en.rawValue

    var body: some View {
        HStack(spacing: 12) {
            Picker(Tx.t("language"), selection: $language) {
                ForEach(Language.allCases, id: \.self) { Text($0.name).tag($0.rawValue) }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            .help(Tx.t("language"))
            Circle().fill(dot).frame(width: 9, height: 9)
            Text(model.scannerName.isEmpty ? "—" : model.scannerName).font(.callout.bold())
            Text(model.message).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            if model.phase == .noDriver {
                Link(Tx.t("getDriver"), destination: URL(string: Scanner.driverPage(productID: model.missingDriverFor?.productID))!)
            }
            if model.phase == .noDriver || model.phase == .notConnected || isFailed {
                Button(Tx.t("retry")) { Task { await model.connect() } }
            }
            Spacer()
            if let p = model.progress { ProgressView(value: p).frame(width: 140) }
            if !model.lastFiles.isEmpty && model.phase != .busy {
                Button(Tx.t("showInFinder")) { NSWorkspace.shared.activateFileViewerSelecting(model.lastFiles) }
            }
            Button(Tx.t("preview")) { Task { await model.runPreview() } }
                .disabled(model.phase != .ready)
            if model.phase == .busy {
                Button(Tx.t("cancel")) { model.cancel() }
            } else {
                Button(model.selectedCount > 0 ? "\(Tx.t("scan")) (\(model.selectedCount))" : Tx.t("scan")) {
                    Task { await model.runScan() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.phase != .ready || model.problem != nil)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
    }

    private var isFailed: Bool { if case .failed = model.phase { return true } else { return false } }
    private var dot: Color {
        switch model.phase {
        case .ready: return .green
        case .busy: return .orange
        case .searching: return .yellow
        default: return .red
        }
    }
}
