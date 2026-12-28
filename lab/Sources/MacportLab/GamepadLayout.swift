// SPDX-License-Identifier: GPL-3.0-or-later
// Раскладка экранного геймпада на iPhone Duo, где кнопки лежат поверх картинки: три блока, которые игрок ставит, куда
// ему удобно (TouchGamepad.layoutOverPicture):
// - правый — A, B, X, Y с RT и RB; левый — крестовина с LT и LB; у обоих точка посередине ромба кнопок;
// - верхний — «Вид», «Меню» и клавиатура; точка справа от них.
// За точку (GripDot) блок тянут сразу, без удержания. Долгое нажатие на точку левого или правого блока показывает
// сбоку от него диагональную стрелку (ResizeHandle): за неё меняют размер блока, от 50 до 200 %. Рядом со стрелкой —
// кнопка с текущим размером (ScaleButton): каждое нажатие ставит следующий из готовых размеров, по кругу. Блок целиком
// остаётся на экране. Место и размер — в файле, а не в UserDefaults: во время игры главный бандл подменён на бандл игры.

import UIKit

enum GamepadBlock: String, CaseIterable {
    case right, left, top

    static let scales: ClosedRange<CGFloat> = 0.5...2
    static let presets: [CGFloat] = [1, 1.5, 0.75, 0.85]  // готовые размеры, в порядке переключения

    // Размер, как он написан на кнопке: «1×», «0.75×» — до сотых, без лишних нулей.
    static func label(_ scale: CGFloat) -> String {
        Double(scale).formatted(.number.precision(.fractionLength(0...2)).locale(Locale(identifier: "en_US_POSIX"))) + "×"
    }

    // Следующий готовый размер. Размер, подобранный стрелкой, — не из готовых: после него — первый, 1×. Сравниваем
    // надписи: 0.998 на кнопке — уже «1×», и нажатие должно вести дальше, а не снова к 1×.
    static func nextPreset(after scale: CGFloat) -> CGFloat {
        guard let i = presets.firstIndex(where: { label($0) == label(scale) }) else { return presets[0] }
        return presets[(i + 1) % presets.count]
    }

    var resizable: Bool { self != .top }

    // Границы блока относительно точки при размере 100 % и высоте экрана 669 точек.
    var extent: CGRect {
        switch self {
        case .right: CGRect(x: -76, y: -177, width: 152, height: 253)
        case .left: CGRect(x: -71, y: -177, width: 142, height: 248)
        case .top: CGRect(x: -150, y: -18, width: 168, height: 36)
        }
    }

    // Где точка, пока блок не двигали; s — масштаб раскладки по высоте экрана.
    func home(in bounds: CGRect, s: CGFloat) -> CGPoint {
        switch self {
        case .right: CGPoint(x: bounds.maxX - 96 * s, y: bounds.maxY - 96 * s)
        case .left: CGPoint(x: bounds.minX + 96 * s, y: bounds.maxY - 96 * s)
        case .top: CGPoint(x: bounds.midX + 88 * s, y: bounds.minY + 26 * s)
        }
    }

    // Точка, сдвинутая так, чтобы блок был на экране целиком; unit — точек экрана в единице extent.
    func clamp(_ p: CGPoint, unit: CGFloat, in bounds: CGRect) -> CGPoint {
        let e = extent, edge: CGFloat = 4
        func fit(_ v: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
            low <= high ? min(max(v, low), high) : (low + high) / 2
        }
        return CGPoint(x: fit(p.x, bounds.minX + edge - e.minX * unit, bounds.maxX - edge - e.maxX * unit),
                       y: fit(p.y, bounds.minY + edge - e.minY * unit, bounds.maxY - edge - e.maxY * unit))
    }

    // Размер, при котором верхний угол блока со стороны стрелки (left — слева) приходится на corner, а нижний угол с
    // другой стороны остаётся в fixed.
    func scale(corner: CGPoint, fixed: CGPoint, left: Bool, s: CGFloat) -> CGFloat {
        let dx = (left ? -extent.width : extent.width) * s, dy = -extent.height * s
        let along = ((corner.x - fixed.x) * dx + (corner.y - fixed.y) * dy) / (dx * dx + dy * dy)
        return min(max(along, Self.scales.lowerBound), Self.scales.upperBound)
    }
}

// Что игрок изменил; блока нет в словаре — он на своём месте.
struct GamepadLayout: Codable, Equatable {
    struct Place: Codable, Equatable {
        var x, y: CGFloat  // точка блока — в долях экрана
        var scale: CGFloat = 1
    }

    var places: [String: Place] = [:]

    subscript(_ block: GamepadBlock) -> Place? {
        get { places[block.rawValue] }
        set { places[block.rawValue] = newValue }
    }

    static var file: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Application Support/Macport/gamepad-layout.json")
    }

    // Файла нет или он испорчен — исходная раскладка; негодные числа отбрасываются.
    static func load(from file: URL = file) -> GamepadLayout {
        guard let data = try? Data(contentsOf: file),
              var layout = try? JSONDecoder().decode(GamepadLayout.self, from: data) else { return GamepadLayout() }
        layout.places = layout.places.filter { (0...1).contains($0.value.x) && (0...1).contains($0.value.y) }
            .mapValues { place in
                var place = place
                place.scale = min(max(place.scale, GamepadBlock.scales.lowerBound), GamepadBlock.scales.upperBound)
                return place
            }
        return layout
    }

    func save(to file: URL = file) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: file, options: .atomic)
    }
}

// Точка, за которую тянут блок. Видимая часть меньше области касания.
final class GripDot: UIView {
    var onDrag: ((CGPoint) -> Void)?  // новое место точки
    var onDragEnd: (() -> Void)?
    var onLongPress: (() -> Void)?
    private static let slop: CGFloat = 4  // меньше — палец дрожит, а не тянет
    private static let holdSeconds = 0.45
    private let dot = UIView()
    private var start: (touch: CGPoint, center: CGPoint)?
    private var dragging = false
    private var hold: DispatchWorkItem?

    init() {
        super.init(frame: .zero)
        dot.isUserInteractionEnabled = false
        dot.layer.borderColor = UIColor(white: 0, alpha: 0.55).cgColor
        dot.layer.borderWidth = 1.5
        addSubview(dot)
        paint()
    }

    required init?(coder: NSCoder) { fatalError() }

    // Место и размер: unit — точек экрана в единице раскладки. Касание — всё место между кнопками (48 единиц), но
    // не меньше 34 точек.
    func place(at center: CGPoint, unit: CGFloat) {
        let hit = max(34, 48 * unit), size = min(max(14, 18 * unit), 26)
        bounds = CGRect(x: 0, y: 0, width: hit, height: hit)
        self.center = center
        dot.frame = CGRect(x: (hit - size) / 2, y: (hit - size) / 2, width: size, height: size)
        dot.layer.cornerRadius = size / 2
    }

    private func paint() {
        dot.backgroundColor = start == nil ? UIColor(white: 1, alpha: 0.6)
            : UIColor(red: 0.11, green: 0.62, blue: 0.46, alpha: 1)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard start == nil, let touch = touches.first else { return }
        start = (touch.location(in: superview), center)
        paint()
        guard onLongPress != nil else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.start != nil, !self.dragging else { return }
                self.onLongPress?()
            }
        }
        hold = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.holdSeconds, execute: work)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let start, let touch = touches.first else { return }
        let p = touch.location(in: superview)
        let dx = p.x - start.touch.x, dy = p.y - start.touch.y
        if !dragging {
            guard hypot(dx, dy) > Self.slop else { return }
            dragging = true
            hold?.cancel()
        }
        onDrag?(CGPoint(x: start.center.x + dx, y: start.center.y + dy))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { finish() }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { finish() }

    // Палец убран или точку спрятали под ним.
    func finish() {
        hold?.cancel()
        hold = nil
        guard start != nil else { return }
        start = nil
        paint()
        if dragging { onDragEnd?() }
        dragging = false
    }
}

// Тёмная подложка стрелки и кнопки размера; пока на ней палец — зелёная.
private final class Plate: UIView {
    var isActive = false { didSet { paint() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = frame.height / 2
        layer.borderColor = UIColor(white: 1, alpha: 0.7).cgColor
        layer.borderWidth = 1.5
        isUserInteractionEnabled = false
        paint()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func paint() {
        backgroundColor = isActive ? UIColor(red: 0.11, green: 0.62, blue: 0.46, alpha: 1)
            : UIColor(white: 0.1, alpha: 0.85)
    }
}

// Кнопка рядом со стрелкой: на ней текущий размер блока, нажатие — следующий готовый (GamepadBlock.presets).
final class ScaleButton: UIControl {
    static let size = CGSize(width: 68, height: ResizeHandle.size)
    var onPress: (() -> Void)?
    private let plate = Plate(frame: CGRect(origin: .zero, size: ScaleButton.size).insetBy(dx: 3, dy: 6))
    private let label = UILabel()

    var scale: CGFloat = 1 {
        didSet {
            label.text = GamepadBlock.label(scale)
            accessibilityValue = label.text
        }
    }

    override var isHighlighted: Bool { didSet { plate.isActive = isHighlighted } }

    init() {
        super.init(frame: CGRect(origin: .zero, size: Self.size))
        addSubview(plate)
        label.frame = plate.frame.insetBy(dx: 5, dy: 0)
        label.font = .monospacedDigitSystemFont(ofSize: 15, weight: .bold)
        label.textColor = .white
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        addSubview(label)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = "Size"
        // По касанию, а не по отпусканию, как и у кнопок геймпада: быстрые нажатия подряд не теряются.
        addAction(UIAction { [weak self] _ in self?.onPress?() }, for: .touchDown)
    }

    required init?(coder: NSCoder) { fatalError() }
}

// Двунаправленная диагональная стрелка сбоку от блока: тянут от блока — он растёт, к блоку — уменьшается.
final class ResizeHandle: UIView {
    static let size: CGFloat = 48
    var onStart: (() -> Void)?
    var onDrag: ((CGVector) -> Void)?  // сдвиг пальца от начала
    var onEnd: (() -> Void)?
    private let plate = Plate(frame: CGRect(x: 6, y: 6, width: size - 12, height: size - 12))
    private let arrow = UIImageView()
    private var start: CGPoint?
    var isDragging: Bool { start != nil }

    // Стрелка смотрит вдоль диагонали блока: от левого верхнего угла (true) или от правого верхнего.
    var left = true {
        didSet { arrow.transform = left ? .identity : CGAffineTransform(rotationAngle: .pi / 2) }
    }

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: Self.size, height: Self.size))
        addSubview(plate)
        arrow.image = UIImage(systemName: "arrow.up.left.and.arrow.down.right",
                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .bold))
        arrow.tintColor = .white
        arrow.contentMode = .center
        arrow.frame = bounds
        addSubview(arrow)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard start == nil, let touch = touches.first else { return }
        start = touch.location(in: superview)
        plate.isActive = true
        onStart?()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let start, let p = touches.first?.location(in: superview) else { return }
        onDrag?(CGVector(dx: p.x - start.x, dy: p.y - start.y))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { finish() }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { finish() }

    func finish() {
        guard start != nil else { return }
        start = nil
        plate.isActive = false
        onEnd?()
    }
}
