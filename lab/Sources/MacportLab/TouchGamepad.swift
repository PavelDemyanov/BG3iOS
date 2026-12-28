// Свой экранный геймпад вместо системного GCVirtualController: тот не умеет «Меню» и «Вид», не даёт левый стик
// вместе с крестовиной и рисует всё поверх картинки. Здесь все кнопки — в чёрных полосах по бокам (безопасная
// область, остров камеры — слева):
// - слева: LT (в углу, по скруглению экрана), LB, «Вид» и «Меню» над островом, X и Y под ним;
// - справа: RT, RB, клавиатура (KeyboardInput — поля ввода игры), крестовина четырьмя кнопками в столбик (↑ ← → ↓),
//   A и B.
// Стики появляются там, где палец повели по картинке (левая половина — левый стик, правая — правый), и исчезают,
// когда палец убран. Быстрое двойное касание — нажатие стика (L3 слева, R3 справа; повести вторым касанием —
// стик с нажатием). Щелчок мыши (mp_appkit_tap в MPAppKit) — только короткое касание в верхней трети картинки,
// поодаль от кнопок: иначе BG3 от случайного касания переключает интерфейс на мышь.
// Такой щелчок (и клавиатура) включает режим мыши, как у самой BG3 после мыши: вся картинка — мышь (mp_appkit_mouse:
// касание — нажатие левой кнопки, повели — перетаскивание), стиков нет. Обратно в геймпад — любая кнопка в полосах,
// кроме клавиатуры.
//
// Для игры это обычный контроллер GameController: GCController.withExtendedGamepad(), значения — setValue у
// элементов. Такой контроллер не попадает в GCController.controllers() и сам о себе не объявляет — список
// дополняется подменой метода, подключение объявляется уведомлением. «Меню» BG3 ловит устаревшим
// controllerPausedHandler (buttonMenu игра не читает), «Вид» — buttonOptions.
//
// Играют подключённым контроллером (Controls.mode) — кнопок и стиков на экране нет, остаются щелчки и жест трёх
// пальцев, а наш контроллер к игре подключается, только если подключённых не осталось (тогда появляются и кнопки).

import GameController
import ObjectiveC
import UIKit

@MainActor
enum TouchGamepad {
    nonisolated(unsafe) static var controller: GCController?
    // setValue у контроллера из withExtendedGamepad() может не звать обработчики — тогда зовём их сами.
    private static var manualHandlers = false
    private static var window: UIWindow?
    private static var view: GamepadView?
    fileprivate static var log: (String) -> Void = { _ in }
    private static var waiting: NSObjectProtocol?
    fileprivate static let haptic = UIImpactFeedbackGenerator(style: .light)
    private static var arrows: Set<Button> = []  // нажатые стрелки крестовины

    enum Button { case a, b, x, y, lb, rb, lt, rt, view, menu, up, down, left, right, l3, r3 }

    // Форма окна — по его размеру, не по модели. Длинный экран (17 Pro, 17 Pro Max) — кнопки в боковых полосах.
    // Почти квадратный — iPhone Duo: раскрытый (внутренний экран, 951 × 669 точек) — картинка во весь экран, кнопки
    // поверх неё; сложенный (внешний, 678 × 466) — не играем, просим раскрыть.
    enum Shape { case bars, overPicture, folded }

    static func shape(of size: CGSize) -> Shape {
        let long = max(size.width, size.height), short = min(size.width, size.height)
        guard short > 0, long < short * 1.7 else { return .bars }
        return short < 560 ? .folded : .overPicture
    }

    // iPhone Duo — раскрытый или сложенный: оба его экрана почти квадратные.
    static func isDuo(_ screen: UIScreen) -> Bool { shape(of: screen.bounds.size) != .bars }

    // Радиус скругления экрана (закрытое свойство UIScreen); у iPhone 17 Pro Max около 62 точек.
    static func cornerRadius(of screen: UIScreen?) -> CGFloat {
        let key = "_displayCornerRadius"
        guard let screen, screen.responds(to: NSSelectorFromString(key)),
              let radius = screen.value(forKey: key) as? CGFloat, radius > 0 else { return 55 }
        return radius
    }

    // Игра ищет контроллеры, когда её окно уже на экране: подключаем, когда ключевым станет окно игры
    // (уровень выше окна хоста).
    static func startWhenGameWindowIsKey(host: UIWindow?, log: @escaping (String) -> Void) {
        nonisolated(unsafe) let log = log
        nonisolated(unsafe) let host = host
        waiting = NotificationCenter.default.addObserver(forName: UIWindow.didBecomeKeyNotification, object: nil,
                                                         queue: .main) { note in
            nonisolated(unsafe) let object = note.object
            MainActor.assumeIsolated {
                guard let game = object as? UIWindow, game !== host, game.windowLevel.rawValue > 0,
                      window == nil else { return }
                if let waiting { NotificationCenter.default.removeObserver(waiting) }
                waiting = nil
                start(scene: game.windowScene, log: log)
            }
        }
    }

    // Окно поверх игры — всегда (щелчки, жест трёх пальцев); кнопки — смотря чем играют.
    static func start(scene: UIWindowScene?, log: @escaping (String) -> Void) {
        guard window == nil, let scene else { return }
        self.log = log
        let pad = GamepadView()
        let overlay = UIWindow(windowScene: scene)
        overlay.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.normal.rawValue + 50)
        overlay.backgroundColor = .clear
        overlay.rootViewController = GamepadController(pad: pad)
        overlay.isHidden = false
        window = overlay
        view = pad
        haptic.prepare()
        pad.shape = shape(of: scene.coordinateSpace.bounds.size)  // до первой раскладки: от формы зависят кнопки
        followControllers()
    }

    // Кнопки и стики на экране; первый показ подключает к игре наш контроллер.
    private static func showButtons(_ show: Bool) {
        view?.showsButtons = show
        if show, controller == nil { connect() }
    }

    // Кнопки на экране и подключение контроллеров (updateButtons).
    private static func followControllers() {
        updateButtons(gone: nil)
        for name in [Notification.Name.GCControllerDidConnect, .GCControllerDidDisconnect] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
                nonisolated(unsafe) let object = note.object as? GCController
                MainActor.assumeIsolated {
                    guard object !== controller else { return }  // наш — его подключение объявляем сами
                    updateButtons(gone: name == .GCControllerDidDisconnect ? object : nil)
                }
            }
        }
        // Приняла ли игра подключённый контроллер (как у нашего — обработчики профиля и паузы).
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
            MainActor.assumeIsolated {
                for pad in Controls.connected() {
                    log("контроллер \(Controls.name(pad)) у игры: обработчик профиля " +
                        "\(pad.extendedGamepad?.valueChangedHandler != nil ? "есть" : "нет"), " +
                        "паузы \(pad.controllerPausedHandler != nil ? "есть" : "нет")")
                }
            }
        }
    }

    // Кнопки на экране — пока не подключено ни одного контроллера. Исключение — Touch Gamepad на длинном экране:
    // там кнопки в чёрных полосах и игре не мешают, поэтому остаются и с контроллером. На Duo они поверх картинки —
    // с контроллером прячутся при любом выборе; сложенный Duo — кнопок нет совсем (вместо игры просьба раскрыть).
    // Зовётся при подключении и отключении контроллера и при смене формы окна (GamepadView).
    fileprivate static func updateButtons(gone: GCController? = nil) {
        guard let view else { return }
        let pads = Controls.connected(except: gone)
        let show = view.shape != .folded && (pads.isEmpty || (Controls.mode == .touch && view.shape == .bars))
        guard view.showsButtons != show else { return }
        showButtons(show)
        if view.shape == .folded {
            log("Duo сложен — кнопки спрятаны")
        } else {
            log(show ? (pads.isEmpty ? "контроллера нет — экранный геймпад" : "экранный геймпад и контроллер")
                : "контроллер: \(pads.map(Controls.name).joined(separator: ", ")), экранные кнопки спрятаны")
        }
    }

    private static func connect() {
        let gamepad = GCController.withExtendedGamepad()
        guard let pad = gamepad.extendedGamepad else {
            log("геймпад: нет профиля extendedGamepad")
            return
        }
        // Сразу, ещё до самопроверки: второй раз не подключаем, и за подключённый (Controls.connected) он не сойдёт.
        controller = gamepad
        // Самопроверка: зовёт ли setValue обработчик профиля. Обработчики идут в handlerQueue — главная очередь
        // выполнит их раньше нашего блока, поставленного после.
        nonisolated(unsafe) var fired = false
        gamepad.handlerQueue = .main
        pad.valueChangedHandler = { _, _ in fired = true }
        pad.buttonA.setValue(1)
        pad.buttonA.setValue(0)
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                pad.valueChangedHandler = nil
                manualHandlers = !fired
                // Ввод — сразу, не дожидаясь, пока игра разберёт главную очередь (она крутит её раз в кадр).
                gamepad.handlerQueue = DispatchQueue(label: "macport.gamepad", qos: .userInteractive)
                addToControllerList()
                NotificationCenter.default.post(name: .GCControllerDidConnect, object: gamepad)
                log("геймпад подключён (свой), обработчики \(manualHandlers ? "зовём сами" : "зовёт GameController")")
                // Приняла ли игра контроллер: она вешает обработчики на профиль и паузу («Меню»).
                DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
                    MainActor.assumeIsolated {
                        log("геймпад у игры: обработчик профиля \(pad.valueChangedHandler != nil ? "есть" : "нет"), " +
                            "кнопки A \(pad.buttonA.valueChangedHandler != nil ? "есть" : "нет"), " +
                            "паузы \(gamepad.controllerPausedHandler != nil ? "есть" : "нет")")
                    }
                }
            }
        }
    }

    // GCController.controllers() — со своим контроллером.
    private static func addToControllerList() {
        guard let original = class_getClassMethod(GCController.self, #selector(GCController.controllers)),
              let ours = class_getClassMethod(GCController.self, #selector(GCController.macport_controllers))
        else { return }
        method_exchangeImplementations(original, ours)
    }

    static func set(_ button: Button, pressed: Bool) {
        guard let controller, let pad = controller.extendedGamepad else { return }
        if pressed { haptic.impactOccurred() }
        let input: GCControllerButtonInput?
        switch button {
        case .a: input = pad.buttonA
        case .b: input = pad.buttonB
        case .x: input = pad.buttonX
        case .y: input = pad.buttonY
        case .lb: input = pad.leftShoulder
        case .rb: input = pad.rightShoulder
        case .lt: input = pad.leftTrigger
        case .rt: input = pad.rightTrigger
        case .view: input = pad.buttonOptions
        case .l3: input = pad.leftThumbstickButton
        case .r3: input = pad.rightThumbstickButton
        case .menu:
            if pressed { controller.controllerPausedHandler?(controller) }
            input = nil
        case .up, .down, .left, .right:
            if pressed { arrows.insert(button) } else { arrows.remove(button) }
            // Две стрелки сразу — диагональ.
            setDpad(x: (arrows.contains(.right) ? 1 : 0) - (arrows.contains(.left) ? 1 : 0),
                    y: (arrows.contains(.up) ? 1 : 0) - (arrows.contains(.down) ? 1 : 0))
            input = nil
        }
        guard let input else { return }
        let value: Float = pressed ? 1 : 0
        input.setValue(value)
        if manualHandlers {
            input.valueChangedHandler?(input, value, pressed)
            input.pressedChangedHandler?(input, value, pressed)
            pad.valueChangedHandler?(pad, input)
        }
    }

    // Где картинка игры — для --gamepad-preview (кадр игры под кнопками, -MacportPreviewImage).
    static var onGameRect: ((CGRect) -> Void)?

    // Dynamic Island в альбомной ориентации (LandscapeRight: верх телефона слева) — у всех iPhone с островом
    // (14 Pro … 17 Pro Max) 126 × 37 точек, в 11 точках от края, посередине по высоте.
    static func island(in bounds: CGRect) -> CGRect {
        CGRect(x: bounds.minX + 11, y: bounds.midY - 63, width: 37, height: 126)
    }

    static func setStick(left: Bool, x: Float, y: Float) {
        guard let pad = controller?.extendedGamepad else { return }
        let stick = left ? pad.leftThumbstick : pad.rightThumbstick
        stick.setValueForXAxis(x, yAxis: y)
        if manualHandlers {
            stick.valueChangedHandler?(stick, x, y)
            pad.valueChangedHandler?(pad, stick)
        }
    }

    private static func setDpad(x: Float, y: Float) {
        guard let pad = controller?.extendedGamepad else { return }
        pad.dpad.setValueForXAxis(x, yAxis: y)
        if manualHandlers {
            pad.dpad.valueChangedHandler?(pad.dpad, x, y)
            pad.valueChangedHandler?(pad, pad.dpad)
        }
    }

    static func tap(at point: CGPoint, clicks: Int) {
        typealias Tap = @convention(c) (Double, Double, Int) -> Void
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "mp_appkit_tap") else { return }
        unsafeBitCast(symbol, to: Tap.self)(point.x, point.y, clicks)
    }

    // Палец как мышь в режиме мыши (mp_appkit_mouse в MPAppKit): точка — в координатах сцены.
    enum MousePhase: Int32 { case down = 0, moved = 1, up = 2 }

    static func mouse(_ phase: MousePhase, at point: CGPoint, clicks: Int) {
        typealias Mouse = @convention(c) (Int32, Double, Double, Int) -> Void
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "mp_appkit_mouse") else { return }
        unsafeBitCast(symbol, to: Mouse.self)(phase.rawValue, point.x, point.y, clicks)
    }

    // Клавиша Mac для игры (mp_appkit_key в MPAppKit): нажатие и отпускание; code — kVK_…, characters — набранное.
    static func key(_ code: UInt16, _ characters: String) {
        typealias Key = @convention(c) (UInt16, UnsafePointer<CChar>?) -> Void
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "mp_appkit_key") else { return }
        characters.withCString { unsafeBitCast(symbol, to: Key.self)(code, $0) }
    }
}

extension GCController {
    // После обмена реализациями здесь — исходный controllers(), а этот метод отвечает за него.
    @objc dynamic class func macport_controllers() -> [GCController] {
        var list = macport_controllers()
        if let ours = TouchGamepad.controller, !list.contains(ours) { list.append(ours) }
        return list
    }
}

// Как у окна игры: без полоски «домой», жесты у краёв — со второго свайпа, без строки состояния, остров слева.
private final class GamepadController: UIViewController {
    private let pad: GamepadView
    init(pad: GamepadView) {
        self.pad = pad
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() { view = pad }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .all }
    override var prefersStatusBarHidden: Bool { true }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscapeRight }
}

// Весь экран: кнопки в боковых полосах, стики под пальцами. Касания мимо кнопок приходят сюда: по картинке —
// стик, нажатие стика или щелчок (в режиме мыши — мышь), по полосам — никуда. Без кнопок (играют контроллером) —
// только щелчки в верхней трети.
private final class GamepadView: UIView {
    @MainActor private final class Stick {
        let left: Bool
        let origin: CGPoint
        var thumb = false  // стик нажат (L3/R3): второе касание двойного
        let base = UIView()
        let knob = UIView()
        init(left: Bool, origin: CGPoint) {
            self.left = left
            self.origin = origin
        }
    }

    private var stickRadius: CGFloat = 58  // 58 точек на 17 Pro Max, дальше — по масштабу раскладки
    private static let startDistance: CGFloat = 10  // палец сдвинулся дальше — уже стик, а не щелчок
    private static let doubleTapSeconds = 0.3, doubleTapDistance: CGFloat = 70
    private static let mouseInset: CGFloat = 44  // зона щелчков — дальше от боковых полос

    private let buttons: [(PadButton, TouchGamepad.Button)]
    private let keyboardButton = PadButton(symbol: "keyboard")  // не кнопка контроллера: показать или спрятать клавиатуру
    private let keyboard = KeyboardInput()
    private var pending: [ObjectIdentifier: CGPoint] = [:]
    private var sticks: [ObjectIdentifier: Stick] = [:]
    private var lastTap: (time: TimeInterval, point: CGPoint)?  // первое касание возможного двойного
    private var gameRect = CGRect.zero
    private var mouseRect = CGRect.zero  // верхняя треть картинки без краёв у полос
    // Режим мыши (только с кнопками на экране): вся картинка — мышь, стиков нет. Мышь — один палец, первый.
    private var mouseMode = false
    private var mouseTouch: ObjectIdentifier?
    // iPhone Duo: блоки кнопок, которые игрок двигает и меняет в размере (GamepadLayout).
    private var layout = GamepadLayout.load()
    private let grips = Dictionary(uniqueKeysWithValues: GamepadBlock.allCases.map { ($0, GripDot()) })
    private let resizeHandle = ResizeHandle()
    private let scaleButton = ScaleButton()  // рядом со стрелкой: готовые размеры по кругу
    private var resizing: GamepadBlock?  // у какого блока стрелка и кнопка размера
    private var resizeStart: (corner: CGPoint, fixed: CGPoint)?  // углы блока, когда стрелку взяли
    private var hideResize: DispatchWorkItem?
    private static let resizeSeconds = 5.0  // стрелку и кнопку не трогают — прячутся
    private var cycleFixed: CGPoint?  // неподвижный угол блока, пока размер переключают кнопкой
    private var followBlock: DispatchWorkItem?  // есть — стрелка и кнопка пока стоят на месте, под пальцем
    private static let followSeconds = 1.0
    private var arrowLag = CGVector.zero  // стрелку взяли раньше, чем она догнала блок: на столько она от него отстоит
    var shape = TouchGamepad.Shape.bars  // форма окна (TouchGamepad.shape), обновляется при раскладке
    // Сложенный Duo: чёрный экран с просьбой раскрыть, касания до игры не доходят.
    private let foldedCover: UILabel = {
        let label = UILabel()
        label.text = "Unfold your iPhone to keep playing"
        label.textColor = .white
        label.font = .systemFont(ofSize: 22, weight: .semibold)
        label.textAlignment = .center
        label.numberOfLines = 0
        label.backgroundColor = .black
        label.isUserInteractionEnabled = true
        label.isHidden = true
        return label
    }()

    // Кнопки и стики. Прячутся — всё нажатое отпускается, клавиатура уходит.
    var showsButtons = false {
        didSet {
            guard showsButtons != oldValue else { return }
            for view in buttons.map(\.0) + [keyboardButton] {
                view.isHidden = !showsButtons
                view.release()
            }
            updateGrips()
            guard !showsButtons else { return }
            mouseMode = false
            keyboard.hide()
            for stick in sticks.values {
                stick.base.removeFromSuperview()
                TouchGamepad.setStick(left: stick.left, x: 0, y: 0)
                if stick.thumb { TouchGamepad.set(stick.left ? .l3 : .r3, pressed: false) }
            }
            sticks.removeAll()
            lastTap = nil
        }
    }

    init() {
        buttons = [
            (PadButton(text: "LT", shape: .corner(left: true)), .lt), (PadButton(text: "LB", shape: .bumper), .lb),
            (PadButton(symbol: "rectangle.on.rectangle"), .view), (PadButton(symbol: "line.3.horizontal"), .menu),
            (PadButton(text: "X", color: UIColor(red: 0.35, green: 0.6, blue: 1, alpha: 1)), .x),
            (PadButton(text: "Y", color: UIColor(red: 1, green: 0.8, blue: 0.2, alpha: 1)), .y),
            (PadButton(text: "RT", shape: .corner(left: false)), .rt), (PadButton(text: "RB", shape: .bumper), .rb),
            (PadButton(symbol: "arrowtriangle.up.fill", shape: .key), .up),
            (PadButton(symbol: "arrowtriangle.left.fill", shape: .key), .left),
            (PadButton(symbol: "arrowtriangle.right.fill", shape: .key), .right),
            (PadButton(symbol: "arrowtriangle.down.fill", shape: .key), .down),
            (PadButton(text: "A", color: UIColor(red: 0.45, green: 0.85, blue: 0.3, alpha: 1)), .a),
            (PadButton(text: "B", color: UIColor(red: 1, green: 0.35, blue: 0.35, alpha: 1)), .b),
        ]
        super.init(frame: .zero)
        backgroundColor = .clear
        isMultipleTouchEnabled = true
        for (view, button) in buttons {
            view.onChange = { [weak self] pressed in
                if pressed {
                    self?.mouseMode = false  // кнопка геймпада — снова геймпад
                    self?.endResizing()
                }
                TouchGamepad.set(button, pressed: pressed)
            }
            view.isHidden = true
            addSubview(view)
        }
        keyboardButton.onChange = { [weak self] pressed in
            if pressed { self?.keyboard.toggle() }
        }
        keyboardButton.isHidden = true
        keyboardButton.accessibilityLabel = "Keyboard"
        addSubview(keyboardButton)
        // Клавиатура — режим мыши с клавиатурой: поле набрали — тут же можно нажать «Войти» на картинке.
        keyboard.onShow = { [weak self] shown in
            self?.keyboardButton.isOn = shown
            if shown { self?.mouseMode = true }
        }
        addSubview(keyboard)
        setUpGrips()
        addSubview(foldedCover)
        FPSOverlay.shared.attachToggle(to: self, target: self, action: #selector(statsGesture(_:)))
    }

    // Три пальца держат экран — показать или спрятать строку статистики; эти касания ни щелчком, ни двойным
    // касанием не становятся.
    @objc private func statsGesture(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began else { return }
        pending.removeAll()
        lastTap = nil
        FPSOverlay.shared.toggle()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        setNeedsLayout()
    }

    // Полосы — отступы безопасной области слева и справа (снизу картинка идёт до края). Остров камеры — посередине
    // левой полосы: над ним LT, LB, «Вид», «Меню», под ним X и Y. Справа под RB, напротив «Вида», — клавиатура, ниже
    // стрелки крестовины (44 × 40: с клавиатурой выше 44 × 44 не помещаются над A).
    // Размеры подобраны на iPhone 17 Pro Max (высота 440 точек); на экранах ниже (17 Pro — 402) всё уменьшается
    // в масштабе: по высоте экрана и так, чтобы блок над островом (148 точек при масштабе 1) кончался не ближе
    // 6 точек к нему. Ширина полос (62 точки) у обоих одна — ширина кнопок от неё и идёт.
    override func layoutSubviews() {
        super.layoutSubviews()
        defer { TouchGamepad.onGameRect?(gameRect) }
        let shape = TouchGamepad.shape(of: bounds.size)
        foldedCover.frame = bounds
        foldedCover.isHidden = shape != .folded
        if shape != self.shape {
            self.shape = shape
            TouchGamepad.updateButtons()
        }
        updateGrips()
        if shape != .bars {
            layoutOverPicture()
            return
        }
        let left = max(safeAreaInsets.left, 50), right = max(safeAreaInsets.right, 50)
        let w = bounds.width, h = bounds.height
        let island = TouchGamepad.island(in: bounds)
        let s = min(1, h / 440, (island.minY - 6) / 148)
        stickRadius = 58 * s
        gameRect = CGRect(x: left, y: 0, width: w - left - right, height: h)
        mouseRect = CGRect(x: gameRect.minX + Self.mouseInset, y: 0, width: gameRect.width - 2 * Self.mouseInset,
                           height: h / 3)
        let lx = left / 2, rx = w - right / 2
        let screenRadius = TouchGamepad.cornerRadius(of: window?.windowScene?.screen)
        let edge: CGFloat = 4  // зазор от края экрана у угловых курков
        let face = 46 * s, small = 30 * s, key = 44 * s, keyHeight = 40 * s, gap = 5 * s
        let xCenter = h - 114 * s, yCenter = h - 58 * s
        var frames: [TouchGamepad.Button: CGRect] = [
            .lt: CGRect(x: edge, y: edge, width: left - 2 * edge, height: 44 * s),
            .rt: CGRect(x: w - right + edge, y: edge, width: right - 2 * edge, height: 44 * s),
            .lb: CGRect(x: lx - (left - 14) / 2, y: 54 * s, width: left - 14, height: 22 * s),
            .rb: CGRect(x: rx - (right - 14) / 2, y: 54 * s, width: right - 14, height: 22 * s),
            .view: CGRect(x: lx - small / 2, y: 84 * s, width: small, height: small),
            .menu: CGRect(x: lx - small / 2, y: 84 * s + small + 4 * s, width: small, height: small),
            .x: CGRect(x: lx - face / 2, y: xCenter - face / 2, width: face, height: face),
            .y: CGRect(x: lx - face / 2, y: yCenter - face / 2, width: face, height: face),
            .a: CGRect(x: rx - face / 2, y: xCenter - face / 2, width: face, height: face),
            .b: CGRect(x: rx - face / 2, y: yCenter - face / 2, width: face, height: face),
        ]
        let keyboardFrame = CGRect(x: rx - small / 2, y: 84 * s, width: small, height: small)
        // Стрелки — столбиком посередине между клавиатурой и A.
        let column = 4 * keyHeight + 3 * gap, top = (keyboardFrame.maxY + (xCenter - face / 2)) / 2 - column / 2
        for (i, arrow) in [TouchGamepad.Button.up, .left, .right, .down].enumerated() {
            frames[arrow] = CGRect(x: rx - key / 2, y: top + CGFloat(i) * (keyHeight + gap), width: key, height: keyHeight)
        }
        for (view, button) in buttons {
            guard let frame = frames[button] else { continue }
            view.frame = frame
            view.scale = s
            view.cornerRadius = screenRadius - edge  // для угловых: дуга концентрична скруглению экрана
            view.alpha = 1
        }
        keyboardButton.frame = keyboardFrame
        keyboardButton.scale = s
        keyboardButton.alpha = 1
    }

    // iPhone Duo раскрыт: боковых полос нет, картинка во весь экран, кнопки поверх неё, полупрозрачные. По нижним
    // углам, куда ложатся большие пальцы: справа ромб ABXY, над ним RT и RB; слева крестовина, над ней LT и LB.
    // «Вид», «Меню» и клавиатура — в ряд сверху посередине. Игрок может передвинуть каждый из трёх блоков, а боковые —
    // и увеличить или уменьшить (GamepadLayout). Стики, как и на длинном экране, — под пальцем на картинке.
    // Размеры — на внутренний экран (высота 669 точек), на другой высоте — в масштабе. На сложенном Duo раскладка та
    // же, но кнопки спрятаны (TouchGamepad.updateButtons).
    private func layoutOverPicture() {
        gameRect = bounds
        stickRadius = 64 * pictureScale
        mouseRect = CGRect(x: Self.mouseInset, y: 0, width: bounds.width - 2 * Self.mouseInset, height: bounds.height / 3)
        for block in GamepadBlock.allCases { layoutBlock(block) }
    }

    private var pictureScale: CGFloat { min(1.2, max(0.7, bounds.height / 669)) }

    // Где точка блока и сколько точек экрана в единице его раскладки.
    private func placement(of block: GamepadBlock) -> (center: CGPoint, unit: CGFloat) {
        let place = layout[block], unit = pictureScale * (place?.scale ?? 1)
        let center = place.map { CGPoint(x: $0.x * bounds.width, y: $0.y * bounds.height) }
            ?? block.home(in: bounds, s: pictureScale)
        return (block.clamp(center, unit: unit, in: bounds), unit)
    }

    // Кнопки блока — вокруг его точки. Границы блоков (GamepadBlock.extent) — по этим числам, менять вместе.
    private func layoutBlock(_ block: GamepadBlock) {
        let (c, u) = placement(of: block)
        var frames: [TouchGamepad.Button: CGRect] = [:]
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
            CGRect(x: c.x + (x - w / 2) * u, y: c.y + (y - h / 2) * u, width: w * u, height: h * u)
        }
        // Ромб: смещение кнопок от центра, размер кнопки; кнопки — верх, лево, право, низ.
        func diamond(_ off: CGFloat, _ size: CGFloat, _ b: [TouchGamepad.Button]) {
            frames[b[0]] = box(0, -off, size, size)
            frames[b[1]] = box(-off, 0, size, size)
            frames[b[2]] = box(off, 0, size, size)
            frames[b[3]] = box(0, off, size, size)
        }
        switch block {
        case .right:
            diamond(50, 52, [.y, .x, .b, .a])
            frames[.rb] = box(0, -112, 100, 34)
            frames[.rt] = box(0, -156, 100, 42)
        case .left:
            diamond(48, 46, [.up, .left, .right, .down])
            frames[.lb] = box(0, -112, 100, 34)
            frames[.lt] = box(0, -156, 100, 42)
        case .top:
            frames[.view] = box(-132, 0, 36, 36)
            frames[.menu] = box(-88, 0, 36, 36)
            keyboardButton.frame = box(-44, 0, 36, 36)
            keyboardButton.scale = 1.1 * u
            keyboardButton.alpha = 0.8
        }
        for (view, button) in buttons {
            guard let frame = frames[button] else { continue }
            view.frame = frame
            view.scale = 1.1 * u
            view.cornerRadius = 0  // курки не в углу экрана — обычный прямоугольник (PadButton.cornerPath)
            view.alpha = 0.8
        }
        grips[block]?.place(at: c, unit: u)
        if resizing == block { placeResizeControls() }
    }

    // MARK: Перетаскивание и размер блоков (iPhone Duo)

    private func setUpGrips() {
        for (block, grip) in grips {
            grip.onDrag = { [weak self] point in self?.move(block, to: point) }
            grip.onDragEnd = { [weak self] in
                self?.saveLayout()
                self?.hideResizeLater()
            }
            if block.resizable { grip.onLongPress = { [weak self] in self?.toggleResizing(block) } }
            grip.isHidden = true
            addSubview(grip)
        }
        resizeHandle.isHidden = true
        resizeHandle.onStart = { [weak self] in
            guard let self, let block = resizing else { return }
            hideResize?.cancel()
            // Стрелка остаётся под пальцем, даже если ещё не догнала блок.
            let held = resizeHandle.center
            endCycle()
            placeResizeControls()
            arrowLag = CGVector(dx: held.x - resizeHandle.center.x, dy: held.y - resizeHandle.center.y)
            placeResizeControls()
            let box = frame(of: block)
            resizeStart = (CGPoint(x: resizeHandle.left ? box.minX : box.maxX, y: box.minY), fixedCorner(of: box))
        }
        resizeHandle.onDrag = { [weak self] shift in self?.resize(by: shift) }
        resizeHandle.onEnd = { [weak self] in
            self?.resizeStart = nil
            self?.arrowLag = .zero
            self?.catchUpWithBlock()
            self?.saveLayout()
            self?.hideResizeLater()
        }
        addSubview(resizeHandle)
        scaleButton.isHidden = true
        scaleButton.onPress = { [weak self] in self?.nextScale() }
        addSubview(scaleButton)
    }

    // Точки видны только вместе с кнопками поверх картинки.
    private func updateGrips() {
        let show = showsButtons && shape == .overPicture
        for grip in grips.values where grip.isHidden == show {
            grip.isHidden = !show
            if !show { grip.finish() }
        }
        if !show { endResizing() }
    }

    private func frame(of block: GamepadBlock) -> CGRect {
        let (c, u) = placement(of: block), e = block.extent
        return CGRect(x: c.x + e.minX * u, y: c.y + e.minY * u, width: e.width * u, height: e.height * u)
    }

    private func move(_ block: GamepadBlock, to point: CGPoint) {
        if resizing == block { endCycle() }
        set(block, center: point, scale: layout[block]?.scale ?? 1)
        guard resizing == block, !resizeHandle.isDragging else { return }
        pickSide(for: block)
        placeResizeControls()
    }

    private func set(_ block: GamepadBlock, center: CGPoint, scale: CGFloat) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let p = block.clamp(center, unit: pictureScale * scale, in: bounds)
        layout[block] = .init(x: p.x / bounds.width, y: p.y / bounds.height, scale: scale)
        layoutBlock(block)
    }

    private func toggleResizing(_ block: GamepadBlock) {
        TouchGamepad.haptic.impactOccurred()
        guard resizing != block else { return endResizing() }
        endResizing()
        resizing = block
        pickSide(for: block)
        resizeHandle.isHidden = false
        scaleButton.isHidden = false
        placeResizeControls()
        hideResizeLater()
    }

    // Стрелка — у верхнего угла блока, с той стороны, где до края экрана дальше. Пока меняют размер, сторона та же.
    private func pickSide(for block: GamepadBlock) {
        resizeHandle.left = frame(of: block).midX > bounds.midX
    }

    // Стрелка — вплотную к блоку, кнопка — за ней, дальше от блока.
    private func placeResizeControls() {
        guard let block = resizing else { return }
        scaleButton.scale = layout[block]?.scale ?? 1
        guard followBlock == nil else { return }
        let box = frame(of: block), left = resizeHandle.left, half = ResizeHandle.size / 2, width = ScaleButton.size.width
        let x = (left ? box.minX - 14 : box.maxX + 14) + arrowLag.dx
        let center = CGPoint(x: min(max(x, half + (left ? width : 0)), bounds.width - half - (left ? 0 : width)),
                             y: min(max(box.minY + arrowLag.dy, half), bounds.height - half))
        resizeHandle.center = center
        scaleButton.center = CGPoint(x: center.x + (left ? -1 : 1) * (half + width / 2), y: center.y)
    }

    // Нажимать можно и на ходу: иначе касание прошло бы сквозь кнопку в игру.
    private func catchUpWithBlock() {
        UIView.animate(withDuration: 0.2, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.placeResizeControls()
        }
    }

    // Угол блока, который при смене размера стоит на месте: нижний, напротив стрелки.
    private func fixedCorner(of box: CGRect) -> CGPoint {
        CGPoint(x: resizeHandle.left ? box.maxX : box.minX, y: box.maxY)
    }

    private func resize(by shift: CGVector) {
        guard let block = resizing, let start = resizeStart else { return }
        let corner = CGPoint(x: start.corner.x + shift.dx, y: start.corner.y + shift.dy)
        resize(block, to: block.scale(corner: corner, fixed: start.fixed, left: resizeHandle.left, s: pictureScale),
               fixed: start.fixed)
    }

    // Угол fixed стоит на месте, пока есть куда расти; дальше блок отодвигается от края.
    private func resize(_ block: GamepadBlock, to scale: CGFloat, fixed: CGPoint) {
        let e = block.extent, unit = pictureScale * scale
        set(block, center: CGPoint(x: fixed.x - (resizeHandle.left ? e.maxX : e.minX) * unit, y: fixed.y - e.maxY * unit),
            scale: scale)
    }

    // Кнопка размера. Угол запоминаем на весь круг: у края экрана большой блок отодвигается, а вернуться должен туда,
    // где был. Стрелка и кнопка догоняют блок, когда нажимать перестали: иначе кнопка уходила бы из-под пальца, и
    // второе нажатие попадало бы в картинку.
    private func nextScale() {
        guard let block = resizing, !resizeHandle.isDragging else { return }
        TouchGamepad.haptic.impactOccurred()
        grips[block]?.finish()  // точку ещё держат: дрогнувший палец вернул бы блок на старое место
        let fixed = cycleFixed ?? fixedCorner(of: frame(of: block))
        cycleFixed = fixed
        followBlock?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.followBlock = nil
                self?.catchUpWithBlock()
            }
        }
        followBlock = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.followSeconds, execute: work)
        resize(block, to: GamepadBlock.nextPreset(after: layout[block]?.scale ?? 1), fixed: fixed)
        saveLayout()
        hideResizeLater()
    }

    private func endCycle() {
        cycleFixed = nil
        followBlock?.cancel()
        followBlock = nil
    }

    private func hideResizeLater() {
        hideResize?.cancel()
        guard resizing != nil else { return }
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.endResizing() } }
        hideResize = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.resizeSeconds, execute: work)
    }

    private func endResizing() {
        guard resizing != nil else { return }
        resizeHandle.finish()
        endCycle()
        hideResize?.cancel()
        resizing = nil
        resizeHandle.isHidden = true
        scaleButton.isHidden = true
    }

    private func saveLayout() {
        do { try layout.save() } catch {
            TouchGamepad.log("раскладка геймпада не сохранена: \(error.localizedDescription)")
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard shape != .folded else { return }  // касания заставки «раскройте» доходят сюда — игре их не отдаём
        endResizing()
        for touch in touches {
            let p = touch.location(in: self)
            guard gameRect.contains(p) else { continue }
            // Режим мыши: палец — мышь с левой кнопкой (второй палец ни во что не превращается).
            if mouseMode {
                guard mouseTouch == nil else { continue }
                mouseTouch = ObjectIdentifier(touch)
                TouchGamepad.mouse(.down, at: p, clicks: max(touch.tapCount, 1))
                showClick(at: p)
                continue
            }
            let left = p.x < gameRect.midX
            // Второе касание двойного: стик сразу, с нажатием (L3/R3), пока палец на экране.
            if showsButtons, let last = lastTap, touch.timestamp - last.time < Self.doubleTapSeconds,
               hypot(p.x - last.point.x, p.y - last.point.y) < Self.doubleTapDistance,
               (last.point.x < gameRect.midX) == left, !sticks.values.contains(where: { $0.left == left }) {
                lastTap = nil
                let stick = makeStick(left: left, at: p)
                stick.thumb = true
                stick.base.layer.borderColor = UIColor(red: 0.11, green: 0.62, blue: 0.46, alpha: 1).cgColor
                stick.base.layer.borderWidth = 3
                sticks[ObjectIdentifier(touch)] = stick
                TouchGamepad.set(left ? .l3 : .r3, pressed: true)
            } else {
                pending[ObjectIdentifier(touch)] = p
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let id = ObjectIdentifier(touch), p = touch.location(in: self)
            if id == mouseTouch {
                TouchGamepad.mouse(.moved, at: p, clicks: 0)
            } else if let stick = sticks[id] {
                move(stick, to: p)
            } else if let start = pending[id], hypot(p.x - start.x, p.y - start.y) > Self.startDistance {
                pending[id] = nil
                let left = start.x < gameRect.midX
                // Этот стик уже держит другой палец (или стиков нет) — касание ни во что не превращается.
                guard showsButtons, !sticks.values.contains(where: { $0.left == left }) else { continue }
                let stick = makeStick(left: left, at: start)
                sticks[id] = stick
                move(stick, to: p)
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        finish(touches, tap: true)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        finish(touches, tap: false)
    }

    private func finish(_ touches: Set<UITouch>, tap: Bool) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
            if id == mouseTouch {
                // Отпустить кнопку мыши, даже если режим уже сменили: палец был мышью до конца.
                mouseTouch = nil
                TouchGamepad.mouse(.up, at: touch.location(in: self), clicks: max(touch.tapCount, 1))
            } else if let stick = sticks.removeValue(forKey: id) {
                stick.base.removeFromSuperview()
                TouchGamepad.setStick(left: stick.left, x: 0, y: 0)
                if stick.thumb { TouchGamepad.set(stick.left ? .l3 : .r3, pressed: false) }
            } else if let start = pending.removeValue(forKey: id), tap {
                if mouseRect.contains(start) {
                    TouchGamepad.tap(at: start, clicks: max(touch.tapCount, 1))
                    showClick(at: start)
                    if showsButtons { mouseMode = true }  // как BG3 после щелчка: дальше вся картинка — мышь
                } else if showsButtons {
                    lastTap = (touch.timestamp, start)
                }
            }
        }
    }

    // Отметка щелчка: кольцо, которое расходится и гаснет.
    private func showClick(at point: CGPoint) {
        let ring = UIView(frame: CGRect(x: point.x - 14, y: point.y - 14, width: 28, height: 28))
        ring.layer.cornerRadius = 14
        ring.layer.borderColor = UIColor(red: 0.94, green: 0.62, blue: 0.15, alpha: 1).cgColor
        ring.layer.borderWidth = 2
        ring.isUserInteractionEnabled = false
        addSubview(ring)
        UIView.animate(withDuration: 0.4, animations: {
            ring.transform = CGAffineTransform(scaleX: 1.8, y: 1.8)
            ring.alpha = 0
        }, completion: { _ in ring.removeFromSuperview() })
    }

    private func makeStick(left: Bool, at origin: CGPoint) -> Stick {
        let stick = Stick(left: left, origin: origin)
        let r = stickRadius, kr = r * 0.42
        stick.base.frame = CGRect(x: origin.x - r, y: origin.y - r, width: 2 * r, height: 2 * r)
        stick.base.layer.cornerRadius = r
        stick.base.backgroundColor = UIColor(white: 1, alpha: 0.08)
        stick.base.layer.borderColor = UIColor(white: 1, alpha: 0.45).cgColor
        stick.base.layer.borderWidth = 1.5
        stick.base.isUserInteractionEnabled = false
        stick.knob.frame = CGRect(x: r - kr, y: r - kr, width: 2 * kr, height: 2 * kr)
        stick.knob.layer.cornerRadius = kr
        stick.knob.backgroundColor = UIColor(white: 1, alpha: 0.55)
        stick.base.addSubview(stick.knob)
        addSubview(stick.base)
        return stick
    }

    private func move(_ stick: Stick, to p: CGPoint) {
        let r = stickRadius
        var dx = p.x - stick.origin.x, dy = p.y - stick.origin.y
        let d = hypot(dx, dy)
        if d > r {
            dx *= r / d
            dy *= r / d
        }
        stick.knob.transform = CGAffineTransform(translationX: dx, y: dy)
        TouchGamepad.setStick(left: stick.left, x: Float(dx / r), y: Float(-dy / r))  // вверх — плюс
    }
}

// Кнопка в боковой полосе: нажата, пока на ней палец.
private final class PadButton: UIView {
    enum Shape: Equatable {
        case round, bumper, key
        case corner(left: Bool)  // курок в верхнем углу: внешняя сторона — дуга вдоль скругления экрана
    }

    var onChange: ((Bool) -> Void)?
    private var pressed = false
    var isOn = false { didSet { if isOn != oldValue { paint() } } }  // включена (клавиатура на экране) — подсвечена
    var cornerRadius: CGFloat = 55 { didSet { setNeedsLayout() } }
    var scale: CGFloat = 1 { didSet { if scale != oldValue { applyScale() } } }  // подписи — вместе с кнопками
    private var symbol: String?
    private let shape: Shape
    private let label = UILabel()
    private let image = UIImageView()
    private let outline = CAShapeLayer()
    private static let idle = UIColor(white: 0.24, alpha: 1)
    private static let active = UIColor(red: 0.11, green: 0.62, blue: 0.46, alpha: 1)

    init(text: String, color: UIColor = .white, shape: Shape = .round) {
        self.shape = shape
        super.init(frame: .zero)
        label.text = text
        label.textColor = color
        label.textAlignment = .center
        addSubview(label)
        setUp()
    }

    init(symbol: String, shape: Shape = .round) {
        self.shape = shape
        super.init(frame: .zero)
        self.symbol = symbol
        image.tintColor = .white
        image.contentMode = .center
        addSubview(image)
        setUp()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setUp() {
        isMultipleTouchEnabled = false
        applyScale()
        if case .corner = shape {
            outline.fillColor = Self.idle.cgColor
            layer.insertSublayer(outline, at: 0)
        } else {
            backgroundColor = Self.idle
        }
    }

    private func applyScale() {
        label.font = .systemFont(ofSize: (shape == .round ? 17 : 13) * scale, weight: .bold)
        if let symbol {
            image.image = UIImage(systemName: symbol,
                                  withConfiguration: UIImage.SymbolConfiguration(pointSize: 13 * scale, weight: .bold))
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds
        image.frame = bounds
        switch shape {
        case .round: layer.cornerRadius = bounds.height / 2
        case .bumper: layer.cornerRadius = min(6, bounds.height / 3)
        case .key: layer.cornerRadius = min(10, bounds.height / 4)  // на Duo кнопки бывают вдвое меньше
        case .corner(let left):
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            outline.frame = bounds
            outline.path = cornerPath(left: left)
            CATransaction.commit()
            // Подпись — ближе к внутреннему углу, где у фигуры больше места.
            if cornerRadius > 0 {  // на Duo курки не в углу экрана (cornerRadius 0) — подпись по центру
                label.frame = bounds.offsetBy(dx: left ? bounds.width * 0.12 : -bounds.width * 0.12,
                                              dy: bounds.height * 0.12)
            }
        }
    }

    // Пересечение прямоугольника кнопки (скругления 8) с экраном у угла: круг радиуса cornerRadius с центром
    // в (R, R) от угла плюс всё, что дальше R по любой оси.
    private func cornerPath(left: Bool) -> CGPath {
        let r = cornerRadius, w = bounds.width, h = bounds.height
        let cx = left ? r : w - r
        let screen = CGMutablePath()
        screen.addEllipse(in: CGRect(x: cx - r, y: 0, width: 2 * r, height: 2 * r))
        let inner = CGPath(rect: left ? CGRect(x: r, y: 0, width: 2000, height: 1000)
                                      : CGRect(x: -1000, y: 0, width: 1000 + w - r, height: 1000), transform: nil)
        let below = CGPath(rect: CGRect(x: -1000, y: r, width: 2000, height: 1000), transform: nil)
        let area = screen.union(inner).union(below)
        let round = min(8, h / 4)
        let box = CGPath(roundedRect: bounds, cornerWidth: round, cornerHeight: round, transform: nil)
        return box.intersection(area)
    }

    // Кнопку спрятали под пальцем — отпустить: касание до неё может уже не дойти.
    func release() {
        if pressed { setPressed(false) }
    }

    private func setPressed(_ pressed: Bool) {
        self.pressed = pressed
        paint()
        onChange?(pressed)
    }

    private func paint() {
        let color = pressed || isOn ? Self.active : Self.idle
        if case .corner = shape {
            CATransaction.begin()
            CATransaction.setDisableActions(true)  // без плавной смены цвета, как у остальных кнопок
            outline.fillColor = color.cgColor
            CATransaction.commit()
        } else {
            backgroundColor = color
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { setPressed(true) }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { setPressed(false) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { setPressed(false) }
}

// Клавиатура iPhone для полей ввода игры (вход в учётную запись Larian, имя героя, название сохранения): невидимый
// UIKeyInput, каждый набранный символ сразу уходит в игру клавишей Mac (TouchGamepad.key → mp_appkit_key в MPAppKit),
// и игра печатает его в поле, на котором фокус. Текст идёт кодом 0x0a (§ на ISO-клавиатуре Mac): в таблице клавиш BG3
// (CocoaInputTranslator) к нему не привязано ни одно действие, поэтому буквы попадают в поле, но не жмут горячих
// клавиш; Backspace, Return и Tab — своими настоящими кодами (их поле понимает как клавиши). Над клавиатурой — полоса:
// Tab (следующее поле: почта → пароль), вставка из буфера (UIPasteControl — без запроса разрешения) и «спрятать».
private final class KeyboardInput: UIView, UIKeyInput {
    // Виртуальные коды клавиш Mac (kVK_… из Carbon).
    private enum Key {
        static let text: UInt16 = 0x0a    // kVK_ISO_Section: у BG3 без действия, символы — в очередь текста
        static let enter: UInt16 = 0x24   // kVK_Return
        static let tab: UInt16 = 0x30     // kVK_Tab
        static let delete: UInt16 = 0x33  // kVK_Delete — Backspace
    }
    // Очередь текста BG3 берёт из одного нажатия не больше 31 байта UTF-8.
    private static let maxBytes = 31

    var onShow: ((Bool) -> Void)?
    private weak var previousKey: UIWindow?  // ключевое окно до клавиатуры (окно игры): вернуть, когда спрячем

    override init(frame: CGRect) {
        super.init(frame: frame)
        pasteConfiguration = UIPasteConfiguration(forAccepting: NSString.self)
    }

    required init?(coder: NSCoder) { fatalError() }

    func toggle() {
        if isFirstResponder { hide() } else { show() }
    }

    func show() {
        guard let window, !isFirstResponder else { return }
        previousKey = window.windowScene?.keyWindow
        window.makeKey()  // клавиатура — у первого ответчика ключевого окна, а ключевое — окно игры
        _ = becomeFirstResponder()
    }

    func hide() {
        if isFirstResponder { _ = resignFirstResponder() }
    }

    override var canBecomeFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onShow?(true) }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            onShow?(false)
            if let previous = previousKey, previous !== window {
                DispatchQueue.main.async { previous.makeKey() }
            }
            previousKey = nil
        }
        return resigned
    }

    // UIKeyInput. В поле игры может быть текст — Backspace не гаснет.
    var hasText: Bool { true }

    func insertText(_ text: String) {
        for character in text {
            switch character {
            case "\n", "\r", "\r\n": TouchGamepad.key(Key.enter, "\r")
            case "\t": TouchGamepad.key(Key.tab, "\t")
            default:
                let typed = String(character)
                if typed.utf8.count <= Self.maxBytes { TouchGamepad.key(Key.text, typed) }
            }
        }
    }

    func deleteBackward() {
        TouchGamepad.key(Key.delete, "\u{7f}")
    }

    // UITextInputTraits: почта и пароль уходят как набраны — без автоисправления, заглавной первой буквы, подсказок
    // и «умных» кавычек и тире.
    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var inlinePredictionType: UITextInlinePredictionType = .no
    var keyboardAppearance: UIKeyboardAppearance = .dark

    // Вставка кнопкой полосы (пароль из менеджера паролей): как набор, без переводов строки по краям.
    override func paste(itemProviders: [NSItemProvider]) {
        guard let provider = itemProviders.first(where: { $0.canLoadObject(ofClass: NSString.self) }) else { return }
        _ = provider.loadObject(ofClass: NSString.self) { [weak self] object, _ in
            guard let text = (object as? String)?.trimmingCharacters(in: .newlines), !text.isEmpty else { return }
            DispatchQueue.main.async { self?.insertText(text) }
        }
    }

    override var inputAccessoryView: UIView? { bar }

    private lazy var bar: UIView = {
        let bar = UIInputView(frame: CGRect(x: 0, y: 0, width: 0, height: 46), inputViewStyle: .keyboard)
        bar.allowsSelfSizing = true
        let tab = UIButton(configuration: Self.style(title: "Tab", symbol: "arrow.right.to.line"),
                           primaryAction: UIAction { _ in TouchGamepad.key(Key.tab, "\t") })
        var pasteStyle = UIPasteControl.Configuration()
        pasteStyle.displayMode = .iconAndLabel
        pasteStyle.cornerStyle = .capsule
        let paste = UIPasteControl(configuration: pasteStyle)
        paste.target = self
        let done = UIButton(configuration: Self.style(title: nil, symbol: "keyboard.chevron.compact.down"),
                            primaryAction: UIAction { [weak self] _ in self?.hide() })
        done.accessibilityLabel = "Hide Keyboard"
        let stack = UIStackView(arrangedSubviews: [tab, UIView(), paste, done])
        stack.alignment = .center
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: bar.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: bar.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: bar.topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -6),
            tab.heightAnchor.constraint(equalToConstant: 34),
            paste.heightAnchor.constraint(equalToConstant: 34),
            done.heightAnchor.constraint(equalToConstant: 34),
        ])
        return bar
    }()

    private static func style(title: String?, symbol: String) -> UIButton.Configuration {
        var style = UIButton.Configuration.gray()
        style.title = title
        style.image = UIImage(systemName: symbol)
        style.imagePadding = 6
        style.cornerStyle = .capsule
        return style
    }
}
