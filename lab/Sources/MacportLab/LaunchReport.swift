// Экран ошибки запуска игры: вместо чёрного экрана — причина, версия BG3iOS, модель iPhone, версия iOS и конец
// Documents/mac.log. Игрок присылает снимок экрана или весь журнал (кнопки Copy Report и Share Log), и не нужно
// гадать, что случилось.
//
// Когда показывается:
// - MacRunner не смог загрузить игру (dlopen, бандл, LC_MAIN) или main вернулся, а игра не показала ни кадра;
// - через 90 с после вызова main нет ни одного кадра (игра зависла при загрузке);
// - прошлый запуск оборвался до первого кадра (iOS убила процесс по памяти, падение): метка Documents/launch-state,
//   отчёт — при следующем открытии BG3iOS, журнал к тому времени ещё прежний.
// Тексты на экране — по-английски, как весь интерфейс приложения.

import UIKit

@MainActor
enum LaunchReport {
    private static var window: UIWindow?
    // Шапка отчёта: снимается в MacRunner.run до подмены главного бандла (потом Bundle.main — бандл игры).
    private static var header = ""

    private static var documents: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    private static var stateURL: URL { documents.appendingPathComponent("launch-state") }
    static var logURL: URL { documents.appendingPathComponent("mac.log") }

    static func deviceLine() -> String {
        let info = Bundle.main.infoDictionary
        let version = "\(info?["CFBundleShortVersionString"] ?? "?") (\(info?["CFBundleVersion"] ?? "?"))"
        var system = utsname()
        uname(&system)
        let model = withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return "BG3iOS \(version) · \(model) · iOS \(UIDevice.current.systemVersion)"
    }

    // Начало запуска (до подмены бандла): шапка отчёта; mark — метка «запуск игры идёт».
    static func gameStarting(mark: Bool) {
        header = deviceLine()
        guard mark else { return }
        try? Data((header + "\n" + Date().formatted(date: .numeric, time: .standard)).utf8).write(to: stateURL)
    }

    // Игра показала первый кадр: запуск удался, метка больше не нужна.
    static func gameShowedFrame() {
        try? FileManager.default.removeItem(at: stateURL)
    }

    // При открытии BG3iOS: прошлый запуск игры не дошёл до первого кадра — показать отчёт с его журналом.
    static func checkPreviousLaunch() {
        guard let state = try? String(contentsOf: stateURL, encoding: .utf8) else { return }
        try? FileManager.default.removeItem(at: stateURL)
        header = state.components(separatedBy: "\n").first ?? deviceLine()
        show(title: "The last game launch ended before Baldur's Gate 3 appeared",
             reason: "BG3iOS was closed while the game was loading: iOS stopped it (often for lack of memory), it "
                + "crashed, or it was closed by hand. Started: "
                + (state.components(separatedBy: "\n").dropFirst().first ?? "?") + ".")
    }

    // Окно поверх всего (и игры): причина, подробности, журнал, кнопки.
    static func show(title: String, reason: String) {
        let summary = summary(title: title, reason: reason), tail = logTail()
        fputs("MacRunner: ОШИБКА ЗАПУСКА на экране: \(title) — \(reason)\n", stderr)
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        let overlay = UIWindow(windowScene: scene)
        // Выше игры, геймпада (+50) и счётчика FPS (+100). Ключевым окно не делается: экранный геймпад и счётчик
        // ищут окно игры по UIWindow.didBecomeKeyNotification.
        overlay.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.normal.rawValue + 200)
        overlay.rootViewController = ReportController(summary: summary, log: tail) {
            window?.isHidden = true
            window = nil
        }
        // Тёмное оформление всегда: фон экрана тёмный, а светлая тема делала подсказку и кнопки нечитаемыми.
        overlay.overrideUserInterfaceStyle = .dark
        overlay.isHidden = false
        window = overlay
    }

    // Шапка, что случилось и почему — вверху экрана, на снимке видна всегда.
    static func summary(title: String, reason: String) -> String {
        "\(header.isEmpty ? deviceLine() : header)\n\(title)\n\(reason)"
    }

    // Конец журнала без перечня заглушек MPMetal («-[… ] — пустой»): причины в них нет, а места много.
    static func logTail() -> String {
        let log = (try? String(contentsOf: logURL, encoding: .utf8)) ?? "(no mac.log)"
        return log.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.hasPrefix("MPMetal: -[") }.suffix(80).joined(separator: "\n")
    }
}

// Экран отчёта: заголовок, что случилось (шапка, причина), конец журнала с прокруткой, кнопки.
private final class ReportController: UIViewController {
    private let summary: String
    private let log: String
    private let hide: () -> Void
    private var report: String { summary + "\n\nLast lines of mac.log:\n" + log }

    init(summary: String, log: String, hide: @escaping () -> Void) {
        self.summary = summary
        self.log = log
        self.hide = hide
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(white: 0.08, alpha: 1)

        let title = UILabel()
        title.text = "⚠️ Baldur's Gate 3 could not start"
        title.font = .boldSystemFont(ofSize: 20)
        title.textColor = .systemRed
        let details = UILabel()
        details.text = summary
        details.font = .systemFont(ofSize: 14, weight: .medium)
        details.textColor = .white
        details.numberOfLines = 0
        let hint = UILabel()
        hint.text = "Take a screenshot of this screen or share the log, and attach it to a bug report."
        hint.font = .systemFont(ofSize: 13)
        hint.textColor = .secondaryLabel
        hint.numberOfLines = 0

        let text = UITextView()
        text.isEditable = false
        text.backgroundColor = .black
        text.textColor = .white
        text.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        text.text = log
        text.layer.cornerRadius = 8

        var copied = UIButton.Configuration.borderedProminent()
        copied.title = "Copy Report"
        let copy = UIButton(configuration: copied, primaryAction: UIAction { [weak self] _ in
            UIPasteboard.general.string = self?.report
        })
        var shared = UIButton.Configuration.bordered()
        shared.title = "Share Log"
        let share = UIButton(configuration: shared, primaryAction: UIAction { [weak self] action in
            guard let self else { return }
            let items: [Any] = FileManager.default.fileExists(atPath: LaunchReport.logURL.path)
                ? [LaunchReport.logURL] : [self.report]
            let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
            sheet.popoverPresentationController?.sourceView = action.sender as? UIView
            self.present(sheet, animated: true)
        })
        var closed = UIButton.Configuration.bordered()
        closed.title = "Hide"
        let close = UIButton(configuration: closed, primaryAction: UIAction { [hide] _ in hide() })

        let buttons = UIStackView(arrangedSubviews: [copy, share, close])
        buttons.spacing = 12
        buttons.distribution = .fillEqually
        let stack = UIStackView(arrangedSubviews: [title, details, hint, text, buttons])
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: guide.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -12),
        ])
        // Самое свежее в конце журнала — сразу видно.
        DispatchQueue.main.async { text.scrollRangeToVisible(NSRange(location: (self.log as NSString).length, length: 0)) }
    }
}
