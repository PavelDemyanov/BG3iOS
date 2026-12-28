// SPDX-License-Identifier: GPL-3.0-or-later
// Меню BG3iOS на iPhone Duo — на весь экран, как ни держи телефон.
//
// В Info.plist у BG3iOS одно положение, горизонтальное: под него сделана игра. Такую программу iOS на вертикальном Duo не
// поворачивает, а уменьшает и ставит полосой посередине экрана. Игре так и надо, меню — нет. Добавить вертикальное в
// Info.plist нельзя: тогда iOS и игру не уменьшает, а кладёт на бок (список, который отдаёт SceneDelegate, на это не
// влияет). Поэтому меню просит iOS повернуть сцену само: при открытии, на каждый поворот телефона и при возврате в
// программу. Какое положение подходит, решает iOS.

import UIKit

@MainActor
final class MenuRotation {
    private let scene: UIWindowScene
    private var observers: [NSObjectProtocol] = []
    private var position = UIDeviceOrientation.unknown  // как держат телефон (кроме «лежит на столе»)
    private var leftUpright: CGFloat?  // программу свернули с вертикальным меню: высота экрана (внутреннего или внешнего)

    // nil — не Duo: на остальных iPhone меню в одном положении.
    init?(scene: UIWindowScene) {
        guard TouchGamepad.isDuo(scene.screen) else { return nil }
        self.scene = scene
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        observe(UIDevice.orientationDidChangeNotification) { $0.phoneTurned() }
        observe(UIScene.willDeactivateNotification) { $0.leftUpright = $0.scene.isLandscape ? nil : $0.scene.longSide }
        observe(UIScene.didActivateNotification) { $0.returned() }
        follow()
    }

    // Дальше — игра: она всегда горизонтальная.
    func stop() {
        guard !observers.isEmpty else { return }
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        UIDevice.current.endGeneratingDeviceOrientationNotifications()
    }

    private func observe(_ name: Notification.Name, _ action: @escaping @MainActor (MenuRotation) -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { action(self) } }
        })
    }

    private func phoneTurned() {
        let now = UIDevice.current.orientation
        guard now.isPortrait || now.isLandscape, now != position else { return }
        position = now
        leftUpright = nil  // повернули, пока программа не на виду (открыт Пункт управления): прежнее уже не годится
        let before = scene.effectiveGeometry.interfaceOrientation
        follow()
        // Раскрытый телефон держат вертикально, но «вверх ногами»: такого положения у программ на iPhone нет, и iOS
        // оставляет прежнее, горизонтальное. Просим вертикальное прямо — показывает она его как надо. Положение
        // телефона iOS считает по внешнему экрану, он повёрнут к внутреннему боком: landscape — внутренний вертикально.
        guard now.isLandscape else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, !self.observers.isEmpty, self.position == now, self.scene.isLandscape,
                  self.scene.longSide > 800, self.scene.effectiveGeometry.interfaceOrientation == before else { return }
            self.standUp()
        }
    }

    // Свёрнутую программу iOS снова открывает горизонтальной, хотя телефон не поворачивали. Лежит на столе — тоже не
    // поворачивали: возьмут его так же, как держали, и весть о повороте не придёт.
    private func returned() {
        let now = UIDevice.current.orientation
        let turned = (now.isPortrait || now.isLandscape) && now != position
        if let leftUpright, leftUpright == scene.longSide, !turned {
            standUp()
        } else {
            follow()
        }
        leftUpright = nil
    }

    // Любое положение — какое подходит к тому, как держат телефон.
    private func follow() { ask(.allButUpsideDown) }

    // Вертикально, что бы ни считала iOS, — до следующего поворота телефона.
    private func standUp() { ask(.portrait) }

    // Порядок важен: сначала новая просьба, потом пересчёт — наоборот iOS считает по прежней просьбе, и после standUp
    // меню осталось бы вертикальным навсегда.
    private func ask(_ orientations: UIInterfaceOrientationMask) {
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: orientations))
        scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
    }
}

extension UIWindowScene {
    var isLandscape: Bool {
        let size = effectiveGeometry.coordinateSpace.bounds.size
        return size.width > size.height
    }

    fileprivate var longSide: CGFloat {
        let size = effectiveGeometry.coordinateSpace.bounds.size
        return max(size.width, size.height)
    }
}
