import AchirdCore
import AppKit
import MediaAccessibility
import SwiftUI

/// 날씨 카드 배경의 움직이는 하늘. 움직임은 Core Animation 이 돌리고, 앱은 비·눈일 때 입자 시각만 60Hz 로 민다.
/// `running` 이 꺼지면(접힘·다른 페이지) 그 자리에서 멈추고, 동작 줄이기에서는 `still` 로 멈춘 하늘만 그린다.
struct WeatherSkyView: NSViewRepresentable {
    let scene: WeatherScene
    let running: Bool
    let still: Bool

    func makeNSView(context: Context) -> WeatherSkyNSView { WeatherSkyNSView() }
    func updateNSView(_ view: WeatherSkyNSView, context: Context) { view.apply(scene, running: running, still: still) }
}

final class WeatherSkyNSView: NSView {
    private var scene: WeatherScene?
    private var running = false
    private var still = false
    /// 지금 하늘. 날씨가 바뀌면 새 하늘을 위에 띄우고 이전 것을 걷는다.
    private var sky = CALayer()
    private var storm: Task<Void, Never>?
    /// 비·눈 입자의 시계. 입자층은 그냥 두면 화면 주사율(120Hz)로 창 전체를 다시 합성시켜 WindowServer 가 두 배 가까이 일한다.
    private var particleLink: CADisplayLink?
    private var particleTime: CFTimeInterval = 0
    private var lastFrame: CFTimeInterval?
    private var builtSize = CGSize.zero

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError(String(localized: "init(coder:) 는 쓰지 않는다")) }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func apply(_ scene: WeatherScene, running: Bool, still: Bool) {
        let changed = scene != self.scene || still != self.still
        (self.scene, self.still) = (scene, still)
        // 멈춘 하늘에서는 스며드는 움직임도 멈춰 빈 배경으로 남는다.
        if changed { rebuild(fading: running && builtSize != .zero) }
        if running != self.running {
            self.running = running
            syncClock()
        }
    }

    override func layout() {
        super.layout()
        if bounds.size != builtSize { rebuild(fading: false) }
    }

    /// 창에서 떨어지면 Core Animation 이 움직임을 지우므로 다시 붙을 때 새로 만든다.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { rebuild(fading: false) } else { storm?.cancel(); stopParticles() }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        rebuild(fading: false)
    }

    private func rebuild(fading: Bool) {
        guard let scene, window != nil, bounds.width > 1, bounds.height > 1 else { return }
        builtSize = bounds.size
        let old = sky
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sky = SkyPainter(scene: scene, size: bounds.size, scale: window?.backingScaleFactor ?? 2, still: still, particleTime: particleTime).paint()
        layer?.addSublayer(sky)
        CATransaction.commit()
        if fading {
            sky.add(fade(from: 0, to: 1, 0.8), forKey: "in")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { old.removeFromSuperlayer() }
        } else {
            old.removeFromSuperlayer()
        }
        syncClock()
    }

    private func syncClock() {
        storm?.cancel()
        runParticles()
        if running || still {
            guard sky.speed == 0 else { return startStorm() }
            let paused = sky.timeOffset
            (sky.speed, sky.timeOffset, sky.beginTime) = (1, 0, 0)
            sky.beginTime = sky.convertTime(CACurrentMediaTime(), from: nil) - paused
        } else if sky.speed != 0 {
            sky.timeOffset = sky.convertTime(CACurrentMediaTime(), from: nil)
            sky.speed = 0
        }
        startStorm()
    }

    private func runParticles() {
        guard running, !still, window != nil, sky.sublayers?.contains(where: { $0.name == SkyPainter.particles }) == true else { return stopParticles() }
        guard particleLink == nil else { return }
        let link = displayLink(target: self, selector: #selector(moveParticles))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        particleLink = link
    }

    private func stopParticles() {
        particleLink?.invalidate() // 링크가 이 뷰를 붙들고 있다.
        (particleLink, lastFrame) = (nil, nil)
    }

    @objc private func moveParticles(_ link: CADisplayLink) {
        // 멈췄다 이어질 때 비가 건너뛰지 않게 한 번에 0.05초까지만 민다.
        particleTime += min(link.targetTimestamp - (lastFrame ?? link.targetTimestamp), 0.05)
        lastFrame = link.targetTimestamp
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // 하늘이 바뀌는 동안에는 걷히는 비도 함께 움직인다.
        for sky in layer?.sublayers ?? [] {
            sky.sublayers?.first { $0.name == SkyPainter.particles }?.timeOffset = particleTime
        }
        CATransaction.commit()
    }

    /// 가끔 지나가는 것들. 정해진 박자로 오지 않고, 카드가 보이는 동안에만 예약한다.
    private func startStorm() {
        guard running, !still, let scene, let first = SkyEvent.gap(scene, first: true) else { return }
        storm = Task { [weak self] in
            var wait = first
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled, let self else { return }
                SkyEvent.happen(scene, in: self.sky, size: self.bounds.size)
                wait = SkyEvent.gap(scene, first: false) ?? 60
            }
        }
    }
}

private func fade(from: Double, to: Double, _ duration: Double) -> CABasicAnimation {
    let a = CABasicAnimation(keyPath: "opacity")
    (a.fromValue, a.toValue, a.duration) = (from, to, duration)
    return a
}

private func gray(_ white: CGFloat, _ alpha: CGFloat) -> CGColor { CGColor(srgbRed: white, green: white, blue: white, alpha: alpha) }
private func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }

// MARK: - 하늘 짓기

/// 하늘 한 장을 레이어로 짓는다. 좌표는 왼쪽 위가 원점이다.
@MainActor
private struct SkyPainter {
    let scene: WeatherScene
    let size: CGSize
    let scale: CGFloat
    let still: Bool
    let particleTime: CFTimeInterval
    static let particles = "particles"
    /// 느린 움직임은 화면 주사율을 다 쓰지 않는다.
    private static let calm = CAFrameRateRange(minimum: 15, maximum: 60, preferred: 30)
    private var w: CGFloat { size.width }
    private var h: CGFloat { size.height }

    func paint() -> CALayer {
        let root = CALayer()
        root.frame = CGRect(origin: .zero, size: size)
        root.isGeometryFlipped = true
        root.masksToBounds = true
        root.addSublayer(backdrop())
        if highSun > 0, scene.cloud < 0.8 { addSun(to: root) }
        if dusk > 0 { addAfterglow(to: root) }
        if starlight > 0, scene.cloud < 0.8 { addNight(to: root) }
        if scene.fog { addFog(to: root) } else if scene.cloud > 0.05 || daylight > 0.3 { addClouds(to: root) }
        if starlight > 0, scene.cloud < 0.8 { root.addSublayer(moonGlow()) } // 구름도 달빛을 받는다.
        if !still {
            if scene.rain > 0 || scene.snow > 0 {
                let box = CALayer()
                box.name = Self.particles
                box.frame = root.bounds
                box.speed = 0 // `moveParticles` 가 시각을 민다.
                box.timeOffset = particleTime
                if scene.rain > 0 { addRain(to: box) }
                if scene.snow > 0 { addSnow(to: box) }
                root.addSublayer(box)
            }
        }
        root.addSublayer(scrim())
        return root
    }

    /// 하늘이 밝은 정도(0 밤 … 1 낮). 해가 진 뒤 40분쯤에 걸쳐 어두워진다.
    private var daylight: Double { ramp(scene.sun, from: -40, to: 12) }
    /// 노을의 세기. 지평선에 닿을 때 가장 짙고 구름이 많으면 옅다.
    private var dusk: Double {
        guard !scene.fog, scene.cloud < 0.8 else { return 0 }
        return ramp(scene.sun, from: -45, to: -5) * (1 - ramp(scene.sun, from: 5, to: 75)) * (1 - 0.45 * scene.cloud)
    }
    /// 높이 뜬 해의 빛. 질 무렵에는 노을빛이 대신한다.
    private var highSun: Double { ramp(scene.sun, from: 25, to: 85) }

    private func ramp(_ x: Double, from: Double, to: Double) -> Double {
        let t = min(max((x - from) / (to - from), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// 위·가운데·아래 색. 밤과 낮 사이를 섞고 그 위에 노을을 얹는다.
    private func backdrop() -> CALayer {
        typealias Tone = SIMD3<Double>
        let day: (Tone, Tone) = switch scene.cloud {
        case _ where scene.thunder: ([0.13, 0.16, 0.23], [0.25, 0.29, 0.37])
        case _ where scene.fog: ([0.35, 0.39, 0.44], [0.43, 0.47, 0.51])
        case _ where scene.snow > 0: ([0.33, 0.41, 0.51], [0.45, 0.52, 0.61])
        case 0.8... where scene.rain > 0: ([0.20, 0.26, 0.34], [0.32, 0.39, 0.47])
        case 0.8...: ([0.25, 0.31, 0.39], [0.35, 0.41, 0.49])
        case 0.4...: ([0.14, 0.36, 0.64], [0.25, 0.47, 0.72])
        default: ([0.09, 0.33, 0.68], [0.20, 0.47, 0.78])
        }
        let night: (Tone, Tone) = switch scene.cloud {
        case _ where scene.thunder: ([0.05, 0.06, 0.12], [0.13, 0.15, 0.24])
        case _ where scene.fog || scene.snow > 0: ([0.12, 0.14, 0.19], [0.21, 0.24, 0.30])
        case 0.8...: ([0.07, 0.09, 0.14], [0.14, 0.17, 0.23])
        default: ([0.02, 0.04, 0.13], [0.10, 0.15, 0.31])
        }
        let glow: [Tone] = [[0.17, 0.22, 0.46], [0.52, 0.34, 0.50], [0.95, 0.52, 0.30]]
        // 해가 내려갈수록 노을은 어두워지고 주황에서 자줏빛으로 식는다.
        let ember: Tone = [0.45, 0.42, 0.85] + [0.55, 0.58, 0.15] * daylight
        let g = CAGradientLayer()
        g.frame = CGRect(origin: .zero, size: size)
        g.colors = glow.enumerated().map { i, warm in
            let y = Double(i) / 2
            let top = night.0 + (day.0 - night.0) * daylight, bottom = night.1 + (day.1 - night.1) * daylight
            let base = top + (bottom - top) * y
            let c = base + (warm * ember - base) * dusk
            return rgb(c.x, c.y, c.z)
        }
        g.locations = [0, 0.55, 1]
        return g
    }

    /// 아래 시간별 예보가 밝은 하늘 위에서도 읽히게 눌러 준다.
    private func scrim() -> CALayer {
        let g = CAGradientLayer()
        g.frame = CGRect(origin: .zero, size: size)
        g.colors = [gray(0, 0.06 + 0.18 * daylight), gray(0, 0.10 + 0.11 * daylight), gray(0, 0.30)]
        g.locations = [0, 0.3, 1]
        return g
    }

    private func radial(at c: CGPoint, radius: CGFloat, _ colors: [CGColor], _ locations: [NSNumber]) -> CAGradientLayer {
        let g = CAGradientLayer()
        g.type = .radial
        g.frame = CGRect(x: c.x - radius, y: c.y - radius, width: 2 * radius, height: 2 * radius)
        (g.startPoint, g.endPoint) = (CGPoint(x: 0.5, y: 0.5), CGPoint(x: 1, y: 1))
        (g.colors, g.locations) = (colors, locations)
        return g
    }

    private func sprite(_ image: CGImage?, _ frame: CGRect) -> CALayer {
        let l = CALayer()
        l.contents = image
        l.contentsScale = scale
        l.frame = frame
        return l
    }

    /// 두 값 사이를 고르지 않은 박자와 폭으로 오간다. 같은 흔들림이 되풀이되는 것이 눈에 띄지 않게 열두 번을 한 바퀴로 잇는다.
    private func swing(_ layer: CALayer, _ key: String, _ from: Double, _ to: Double, _ duration: Double) {
        guard !still else { return }
        let a = CAKeyframeAnimation(keyPath: key)
        var values = (0 ..< 12).map { i in
            let depth = Double.random(in: 0 ... 0.45)
            return i.isMultiple(of: 2) ? from + (to - from) * depth : to + (from - to) * depth
        }
        values.append(values[0])
        var times = [0.0]
        for _ in 0 ..< 12 { times.append(times.last! + .random(in: 0.6 ... 1.4)) }
        a.values = values
        a.keyTimes = times.map { NSNumber(value: $0 / times.last!) }
        a.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 12)
        (a.duration, a.repeatCount) = (duration * 12, .infinity)
        // 여러 움직임이 한꺼번에 시작하면 박자가 보인다.
        a.timeOffset = .random(in: 0 ... a.duration)
        a.preferredFrameRateRange = Self.calm
        layer.add(a, forKey: key)
    }

    // MARK: 해

    private func addSun(to root: CALayer) {
        let strength = (1 - scene.cloud * 0.7) * highSun

        // 빛줄기: 밝기가 고르지 않은 부채꼴 둘이 서로 엇갈려 돌며 구름 사이로 새는 빛처럼 일렁인다.
        for (i, seed) in [UInt64(7), 23].enumerated() {
            let r: CGFloat = 270
            let beams = CAGradientLayer()
            beams.type = .conic
            beams.frame = CGRect(x: 0, y: 0, width: 2 * r, height: 2 * r)
            beams.startPoint = CGPoint(x: 0.5, y: 0.5)
            beams.endPoint = CGPoint(x: 0.5, y: 0)
            var dice = SeededDice(seed: seed)
            var stops = (0 ..< 40).map { _ in pow(dice.next(), 2.4) * 0.24 * strength }
            stops.append(stops[0])
            beams.colors = stops.map { rgb(1, 0.96, 0.84, $0) }
            let holder = CALayer()
            holder.frame = CGRect(x: sun.x - r, y: sun.y - r, width: 2 * r, height: 2 * r)
            holder.mask = radial(at: CGPoint(x: r, y: r), radius: r, [gray(1, 1), gray(1, 0.55), gray(1, 0)], [0, 0.35, 1])
            holder.addSublayer(beams)
            root.addSublayer(holder)
            swing(beams, "transform.rotation.z", i == 0 ? -0.10 : 0.12, i == 0 ? 0.10 : -0.12, i == 0 ? 11 : 15)
            swing(holder, "opacity", 1, 0.55, i == 0 ? 5 : 7)
        }

        let bloom = radial(at: sun, radius: 150, [rgb(1, 0.95, 0.80, 0.62 * strength), rgb(1, 0.92, 0.72, 0.22 * strength), rgb(1, 0.9, 0.7, 0)], [0, 0.36, 1])
        root.addSublayer(bloom)
        swing(bloom, "transform.scale", 1, 1.08, 6)
    }

    /// 카드 위 가장자리 바깥, 양쪽 글자 사이. 해 자체는 상태 아이콘이 보여 주므로 여기서는 빛만 든다.
    private var sun: CGPoint { CGPoint(x: w * 0.56, y: -34) }

    /// 지평선 아래로 내려가는 해가 남긴 빛. 아래에 납작하게 퍼진다.
    private func addAfterglow(to root: CALayer) {
        let light = radial(at: CGPoint(x: w * 0.62, y: h + 6), radius: 120,
                           [rgb(1, 0.72, 0.40, 0.60 * dusk * daylight), rgb(1, 0.58, 0.36, 0.26 * dusk * daylight), rgb(1, 0.5, 0.4, 0)], [0, 0.4, 1])
        light.setAffineTransform(CGAffineTransform(scaleX: 1.5, y: 0.62))
        root.addSublayer(light)
        swing(light, "opacity", 1, 0.72, 6)
    }

    // MARK: 밤

    /// 별과 달은 노을이 걷히면서 나온다.
    private var starlight: Double { 1 - ramp(scene.sun, from: -45, to: -12) }

    private func addNight(to sky: CALayer) {
        let root = CALayer()
        root.frame = CGRect(origin: .zero, size: size)
        root.opacity = Float(starlight)
        sky.addSublayer(root)
        let clear = 1 - scene.cloud
        let stars = sprite(SkyImages.stars(size: size, scale: scale, count: Int(26 + 64 * clear)), CGRect(origin: .zero, size: size))
        stars.mask = awayFromText()
        root.addSublayer(stars)
        var dice = SeededDice(seed: 91)
        for _ in 0 ..< Int(4 + 5 * clear) {
            let r = 1.6 + 1.2 * dice.next()
            let star = sprite(SkyImages.dot, CGRect(x: w * (0.5 + 0.2 * dice.next()), y: h * 0.52 * dice.next(), width: r, height: r))
            root.addSublayer(star)
            swing(star, "opacity", 1, 0.15, 1.1 + 2.4 * dice.next())
        }
        let r = Self.moonRadius
        root.addSublayer(sprite(SkyImages.moon(phase: WeatherScene.moonPhase(at: Date()), radius: r, scale: scale),
                                CGRect(x: moon.x - r - 1, y: moon.y - r - 1, width: 2 * r + 2, height: 2 * r + 2)))
    }

    private static let moonRadius: CGFloat = 9
    /// 기온과 상태 문구 사이의 빈자리.
    private var moon: CGPoint { CGPoint(x: w * 0.5, y: 25) }

    private func moonGlow() -> CALayer {
        let lit = starlight * (1 - cos(2 * .pi * WeatherScene.moonPhase(at: Date()))) / 2
        let veil = 1 + 0.8 * scene.cloud
        return radial(at: moon, radius: 52, [rgb(0.86, 0.91, 1, 0.34 * lit * veil), rgb(0.78, 0.85, 1, 0.24 * lit * veil), rgb(0.72, 0.80, 1, 0.07 * lit * veil), rgb(0.7, 0.8, 1, 0)],
                      [0, 0.17, 0.42, 1])
    }

    // MARK: 구름·안개

    /// 끝없이 흐르는 띠. 시계에 맞춰 흐르므로 카드를 다시 열거나 하늘을 다시 지어도 처음으로 돌아가지 않는다.
    private func belt(length: CGFloat, speed: Double, to root: CALayer) -> CALayer {
        let belt = CALayer()
        belt.frame = CGRect(x: 0, y: 0, width: length + w, height: h)
        root.addSublayer(belt)
        let a = CABasicAnimation(keyPath: "transform.translation.x")
        a.fromValue = speed > 0 ? -length : 0
        a.toValue = speed > 0 ? 0 : -length
        a.duration = length / abs(speed)
        a.repeatCount = .infinity
        a.timeOffset = Date().timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: a.duration)
        a.preferredFrameRateRange = Self.calm
        if still {
            belt.setAffineTransform(CGAffineTransform(translationX: -length * a.timeOffset / a.duration, y: 0))
        } else {
            belt.add(a, forKey: "drift")
        }
        return belt
    }

    /// 구름 한 장을 그리는 데 0.1초쯤 걸려 카드가 열리는 움직임을 끊는다. 다 그려지면 스며들게 한다.
    private func fill(_ layers: [CALayer], with picture: SkyImages.Cloud) {
        if let ready = SkyImages.cached(picture) { return layers.forEach { $0.contents = ready } }
        Task {
            guard let image = await SkyImages.cloud(picture) else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for layer in layers {
                layer.contents = image
                layer.add(fade(from: 0, to: 1, 0.5), forKey: "appear")
            }
            CATransaction.commit()
        }
    }

    /// 좌우가 이어지는 긴 무늬. 짙고 옅은 곳이 지나가고 전체도 천천히 짙어졌다 옅어진다.
    private func sheet(_ cover: Double, _ tone: SkyImages.CloudTone, seed: UInt32, length: CGFloat, y: CGFloat, height: CGFloat,
                       speed: Double, opacity: Double, to root: CALayer) {
        let belt = belt(length: length, speed: speed, to: root)
        belt.opacity = Float(opacity)
        let tiles = [0, length].map { x in
            let tile = sprite(nil, CGRect(x: x, y: y, width: length, height: height))
            tile.edgeAntialiasingMask = [] // 맞닿은 끝을 부드럽게 하면 이음매가 세로줄로 보인다.
            belt.addSublayer(tile)
            return tile
        }
        fill(tiles, with: .init(cover: cover, tone: tone, seed: seed, kind: tone == .fog ? .fog : .sheet, width: Int(length)))
        swing(belt, "opacity", opacity, opacity * 0.6, 19 + Double(seed))
    }

    /// 모양이 다른 구름을 긴 띠에 흩어 놓는다. 크기·높이·짙기가 저마다 다르고, 떠가는 동안 부풀거나 옅어진다. 배치는 날마다 바뀐다.
    private func scatter(_ count: Int, shapes: ClosedRange<UInt32>, _ tone: SkyImages.CloudTone, length: CGFloat, speed: Double,
                         widths: ClosedRange<Double>, tops: ClosedRange<Double>, opacity: Double, to root: CALayer) {
        guard count > 0 else { return }
        let belt = belt(length: length, speed: speed, to: root)
        var dice = SeededDice(seed: UInt64(Date().timeIntervalSinceReferenceDate / 86400) &* 31 &+ UInt64(length))
        func pick(_ r: ClosedRange<Double>) -> Double { r.lowerBound + (r.upperBound - r.lowerBound) * dice.next() }
        var layers: [UInt32: [CALayer]] = [:]
        for i in 0 ..< count {
            let shape = shapes.lowerBound + UInt32(dice.next() * Double(shapes.count))
            let width = pick(widths), height = width * 0.5 * pick(0.8 ... 1.15)
            let x = (Double(i) + pick(0 ... 0.9)) * length / Double(count), y = pick(tops)
            let alpha = opacity * pick(0.7 ... 1), pace = pick(14 ... 34)
            // 띠의 끝에 걸친 구름은 반대쪽 끝에도 놓아 이어 붙인다.
            for shift in [-length, 0, length] where x + shift + width > 0 && x + shift < length + w {
                let cloud = sprite(nil, CGRect(x: x + shift, y: y, width: width, height: height))
                cloud.opacity = Float(alpha)
                belt.addSublayer(cloud)
                layers[shape, default: []].append(cloud)
                guard shift == 0, x > w, x + width < length else { continue } // 두 벌인 구름은 서로 달라지지 않게 그대로 둔다.
                swing(cloud, "opacity", alpha, alpha * 0.65, pace)
                swing(cloud, "transform.scale", 0.94, 1.08, pace * 1.3)
            }
        }
        for (shape, clouds) in layers { fill(clouds, with: .init(cover: 0, tone: tone, seed: shape, kind: .one, width: 260)) }
    }

    private func addClouds(to root: CALayer) {
        let tone: SkyImages.CloudTone = scene.thunder ? .storm : daylight < 0.3 ? .night : dusk > 0.35 ? .dusk : scene.rain > 0 ? .rain : scene.cloud > 0.8 ? .overcast : .fair
        let push = scene.wind == 0 ? 1 : (scene.wind > 0 ? 1 : -1) * (1 + 2.5 * abs(scene.wind))
        let cover = scene.cloud
        let band = CALayer()
        band.frame = CGRect(origin: .zero, size: size)
        root.addSublayer(band)
        if cover > 0.8 {
            sheet(cover, tone, seed: 3, length: 900, y: -10, height: h * 0.95, speed: 2.4 * push, opacity: 0.75, to: band)
            sheet(cover * 0.92, tone, seed: 11, length: 1400, y: -26, height: h, speed: 5.2 * push, opacity: tone == .night ? 1 : 0.92, to: band)
            return
        }
        if tone == .fair || tone == .dusk {
            // 햇빛 받은 구름은 흰 글자를 묻는다. 글자가 없는 가운데에서 가장 짙고 양옆 글자 뒤에서는 옅다.
            band.mask = awayFromText()
        }
        // 높은 새털구름, 먼 조각구름, 가운데 뭉게구름, 머리 위 큰 구름. 가까울수록 크고 빠르다. 한 바퀴 도는 시간이 서로 달라 같은 하늘이 다시 오지 않는다.
        if tone != .night { scatter(cover < 0.05 ? 9 : 7, shapes: SkyImages.wisps, tone, length: 1300, speed: 1.1 * push, widths: 110 ... 230, tops: -14 ... 34, opacity: 0.6, to: band) }
        guard cover > 0.05 else { return }
        scatter(Int(6 + 28 * cover), shapes: SkyImages.heaps, tone, length: 1500, speed: 1.7 * push, widths: 44 ... 92, tops: 6 ... 42, opacity: 0.7, to: band)
        scatter(Int(3 + 26 * cover), shapes: SkyImages.heaps, tone, length: 2100, speed: 3.1 * push, widths: 96 ... 170, tops: -26 ... 4, opacity: 0.9, to: band)
        scatter(Int(16 * cover), shapes: SkyImages.heaps, tone, length: 2700, speed: 5.4 * push, widths: 190 ... 280, tops: -74 ... -44, opacity: 1, to: band)
    }

    /// 온도와 최고·최저 사이의 빈 가운데는 그대로, 양옆 글자 뒤는 옅게.
    private func awayFromText() -> CALayer {
        let mask = CAGradientLayer()
        mask.frame = CGRect(origin: .zero, size: size)
        (mask.startPoint, mask.endPoint) = (CGPoint(x: 0, y: 0.5), CGPoint(x: 1, y: 0.5))
        mask.colors = [0.50, 0.55, 1, 1, 0.55, 0.50].map { gray(0, $0) }
        mask.locations = [0, 0.30, 0.42, 0.54, 0.68, 1]
        return mask
    }

    private func addFog(to root: CALayer) {
        let push = scene.wind < 0 ? -1.0 : 1.0
        sheet(0.9, .fog, seed: 5, length: 1000, y: -h * 0.2, height: h * 1.1, speed: 5 * push, opacity: 0.7, to: root)
        sheet(0.8, .fog, seed: 17, length: 1300, y: h * 0.25, height: h * 0.9, speed: -8 * push, opacity: 0.8, to: root)
    }

    // MARK: 비

    private func emitter(_ cells: [CAEmitterCell], line y: CGFloat, width: CGFloat) -> CAEmitterLayer {
        // 선에서 나오는 입자의 각도는 선에 수직인 위쪽이 0, 아래쪽이 π 다.
        let e = CAEmitterLayer()
        e.frame = CGRect(origin: .zero, size: size)
        e.emitterShape = .line
        e.emitterPosition = CGPoint(x: w / 2, y: y)
        e.emitterSize = CGSize(width: width, height: 0)
        e.emitterCells = cells
        e.seed = 42
        return e
    }

    private func addRain(to root: CALayer) {
        let heavy = scene.rain
        // 빗줄기는 층째 기울인다. 줄기 그림과 떨어지는 방향이 늘 같다.
        let slant = CALayer()
        slant.frame = CGRect(origin: .zero, size: size)
        slant.setAffineTransform(CGAffineTransform(rotationAngle: -CGFloat(scene.wind) * 0.38))
        slant.addSublayer(emitter([drop(speed: 250 + 60 * heavy, length: 9 + 5 * heavy, width: 0.6, alpha: 0.36, rate: 16 + 90 * heavy),
                                   drop(speed: 390 + 90 * heavy, length: 15 + 9 * heavy, width: 0.9, alpha: 0.56, rate: 5 + 34 * heavy)],
                                  line: -44, width: w + 150))
        root.addSublayer(slant)
        // 빗줄기는 몰려왔다 잦아들고, 바람에 기우는 정도도 달라진다.
        if let drops = slant.sublayers?.first { swing(drops, "birthRate", 1.15, 0.5, 9) }
        swing(slant, "transform.rotation.z", -scene.wind * 0.30, -scene.wind * 0.46, 7)

        // 젖은 바닥.
        let wet = CAGradientLayer()
        wet.frame = CGRect(x: 0, y: h - 9, width: w, height: 9)
        wet.colors = [rgb(0.75, 0.85, 1, 0), rgb(0.75, 0.85, 1, 0.05 + 0.10 * heavy)]
        root.addSublayer(wet)
        // 물결은 따로 낸다. 낙하 지점의 두 번째 자식으로 넣으면 하나도 나오지 않는다(macOS 27.3 확인).
        let hits = 9 + 26 * heavy
        // 많거나 짙으면 물이 아니라 겹쳐 그린 동그라미로 보인다. 한 번에 두셋만 옅게.
        let puddle = emitter([ripple(rate: 3 + 4 * heavy)], line: h - 4, width: w)
        (puddle.emitterShape, puddle.emitterSize.height) = (.rectangle, 4) // 앞뒤로 흩어져 바닥이 넓어 보인다.
        root.addSublayer(puddle)
        root.addSublayer(emitter([splash(rate: hits, power: 44 + 10 * heavy)], line: h - 3, width: w))
        if scene.hail { root.addSublayer(hail()) }
    }

    private func drop(speed: Double, length: Double, width: Double, alpha: Double, rate: Double) -> CAEmitterCell {
        let c = CAEmitterCell()
        c.contents = SkyImages.streak(length: length, width: width, scale: scale)
        c.contentsScale = scale
        c.color = rgb(0.84, 0.91, 1, alpha)
        c.alphaRange = Float(alpha * 0.4)
        c.birthRate = Float(rate)
        c.emissionLongitude = .pi
        (c.velocity, c.velocityRange) = (speed, speed * 0.16)
        c.lifetime = Float((h + 70) / speed)
        c.scaleRange = 0.2
        return c
    }

    /// 보이지 않는 낙하 지점이 잠깐 살아 있는 동안 물방울 몇 개를 뱉는다. 그래서 방울이 한 점에서 함께 튄다.
    private func splash(rate: Double, power: Double) -> CAEmitterCell {
        let bead = CAEmitterCell()
        bead.contents = SkyImages.dot
        bead.contentsScale = SkyImages.dotScale(points: 1.7)
        bead.color = rgb(0.9, 0.95, 1, 0.85)
        bead.birthRate = 60
        bead.lifetime = 0.42
        bead.lifetimeRange = 0.12
        bead.emissionLongitude = -.pi / 2 // 입자에서 나오는 입자는 선이 아니라 화면 좌표를 따른다.
        bead.emissionRange = 1.3
        (bead.velocity, bead.velocityRange) = (power, power * 0.35)
        bead.yAcceleration = 330
        bead.alphaSpeed = -1.7
        (bead.scale, bead.scaleRange) = (1, 0.45)

        let impact = CAEmitterCell()
        impact.birthRate = Float(rate)
        impact.lifetime = 0.08
        impact.emitterCells = [bead]
        return impact
    }

    private func ripple(rate: Double) -> CAEmitterCell {
        let ring = CAEmitterCell()
        ring.contents = SkyImages.ripple(scale: scale)
        ring.contentsScale = scale
        ring.color = rgb(0.85, 0.92, 1, 0.26)
        ring.birthRate = Float(rate)
        ring.lifetime = 0.42
        ring.alphaSpeed = -0.6
        (ring.scale, ring.scaleSpeed) = (0.15, 1.3)
        return ring
    }

    private func hail() -> CALayer {
        let stone = CAEmitterCell()
        stone.contents = SkyImages.dot
        stone.contentsScale = SkyImages.dotScale(points: 2.6)
        stone.color = gray(1, 0.7)
        stone.birthRate = 9
        stone.emissionLongitude = .pi
        (stone.velocity, stone.velocityRange) = (460, 60)
        stone.lifetime = Float((h + 10) / 460)
        (stone.scale, stone.scaleRange) = (0.9, 0.3)
        let bounce = CAEmitterCell()
        bounce.contents = SkyImages.dot
        bounce.contentsScale = SkyImages.dotScale(points: 2.2)
        bounce.color = gray(1, 0.7)
        bounce.birthRate = 9
        bounce.lifetime = 0.36
        bounce.emissionLongitude = 0
        bounce.emissionRange = 0.7
        (bounce.velocity, bounce.velocityRange) = (92, 34)
        bounce.yAcceleration = 520
        let both = CALayer()
        both.frame = CGRect(origin: .zero, size: size)
        both.addSublayer(emitter([stone], line: -10, width: w + 30))
        both.addSublayer(emitter([bounce], line: h - 3, width: w))
        return both
    }

    // MARK: 눈

    private func addSnow(to root: CALayer) {
        // 먼 눈은 작고 느리고 옅다. 가까운 눈은 크고 빠르며 초점이 흐리다.
        let layers: [(name: String, points: Double, speed: Double, alpha: Double, rate: Double, sway: Double)] = [
            ("far", 1.5, 13, 0.7, 2.2 + 7 * scene.snow, 1.5),
            ("mid", 2.5, 21, 0.9, 1.4 + 4.5 * scene.snow, 3.5),
            ("near", 4.6, 33, 0.55, 0.5 + 1.8 * scene.snow, 7),
        ]
        let cells = layers.map { l in
            let c = CAEmitterCell()
            c.name = l.name
            c.contents = SkyImages.dot
            c.contentsScale = SkyImages.dotScale(points: l.points)
            c.color = gray(1, l.alpha)
            c.alphaRange = 0.15
            c.birthRate = Float(l.rate)
            c.emissionLongitude = .pi - scene.wind * 0.8
            c.emissionRange = 0.35
            (c.velocity, c.velocityRange) = (l.speed, l.speed * 0.3)
            c.lifetime = Float((h + 24) / l.speed * 1.3)
            c.scaleRange = 0.35
            return c
        }
        let e = emitter(cells, line: -8, width: w + 160)
        root.addSublayer(e)
        swing(e, "birthRate", 1.3, 0.55, 12)
        for (i, l) in layers.enumerated() { swing(e, "emitterCells.\(l.name).xAcceleration", -l.sway, l.sway, 3.2 + 0.9 * Double(i)) }
    }
}

// MARK: - 가끔 지나가는 것들

/// 뇌우에는 번개, 맑은 낮에는 비행기나 새 떼, 노을에는 새 떼, 별이 뜬 밤에는 별똥별.
@MainActor
private enum SkyEvent {
    /// 다음 일까지 기다릴 초. 아무 일도 없는 하늘이면 nil.
    static func gap(_ scene: WeatherScene, first: Bool) -> Double? {
        if scene.thunder { return MADimFlashingLightsEnabled() ? nil : first ? 0.9 : .random(in: 4 ... 9.5) }
        guard !scene.fog, scene.cloud < 0.8, scene.rain == 0, scene.snow == 0, scene.sun > -20 || scene.sun < -40 else { return nil }
        return first ? .random(in: 5 ... 14) : .random(in: 22 ... 55)
    }

    static func happen(_ scene: WeatherScene, in sky: CALayer, size: CGSize) {
        if scene.thunder { return Lightning.strike(in: sky, size: size) }
        let (layer, seconds) = scene.sun < 0 && scene.sun < -40 ? shootingStar(size) : scene.sun > 60 && Bool.random() ? plane(size) : birds(size, dusk: scene.sun < 45)
        sky.insertSublayer(layer, below: sky.sublayers?.last) // 글자를 누르는 가림막 아래.
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { layer.removeFromSuperlayer() }
    }

    private static func fly(_ layer: CALayer, from a: CGPoint, to b: CGPoint, _ seconds: Double) {
        layer.position = b
        let move = CABasicAnimation(keyPath: "position")
        (move.fromValue, move.toValue, move.duration) = (NSValue(point: a), NSValue(point: b), seconds)
        move.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        layer.add(move, forKey: "fly")
    }

    private static func streak(_ length: CGFloat, _ thick: CGFloat, _ colors: [CGColor]) -> CAGradientLayer {
        let g = CAGradientLayer()
        g.bounds = CGRect(x: 0, y: 0, width: length, height: thick)
        g.anchorPoint = CGPoint(x: 1, y: 0.5) // 머리가 앞이다.
        (g.startPoint, g.endPoint) = (CGPoint(x: 0, y: 0.5), CGPoint(x: 1, y: 0.5))
        g.colors = colors
        g.cornerRadius = thick / 2
        return g
    }

    private static func shootingStar(_ size: CGSize) -> (CALayer, Double) {
        let star = streak(.random(in: 34 ... 62), 1.3, [rgb(0.7, 0.8, 1, 0), rgb(0.85, 0.92, 1, 0.5), gray(1, 1)])
        let angle = CGFloat.random(in: 0.30 ... 0.62), left = Bool.random(), reach = CGFloat.random(in: 80 ... 130)
        let heading = left ? .pi - angle : angle
        let from = CGPoint(x: size.width * .random(in: 0.35 ... 0.65), y: .random(in: 2 ... 26))
        star.setAffineTransform(CGAffineTransform(rotationAngle: heading))
        star.opacity = 0
        let seconds = Double.random(in: 0.55 ... 0.9)
        fly(star, from: from, to: CGPoint(x: from.x + reach * cos(heading), y: from.y + reach * sin(heading)), seconds)
        let glow = CAKeyframeAnimation(keyPath: "opacity")
        (glow.values, glow.keyTimes, glow.duration) = ([0, 1, 0.8, 0], [0, 0.2, 0.6, 1], seconds)
        star.add(glow, forKey: "glow")
        return (star, seconds + 0.1)
    }

    /// 높이 나는 비행기와 뒤로 남는 비행운.
    private static func plane(_ size: CGSize) -> (CALayer, Double) {
        let left = Bool.random(), length: CGFloat = 120
        // 비행운은 엔진 두 줄로 시작해 뒤로 갈수록 퍼지며 옅어진다. 비행기와는 조금 떨어져 생긴다.
        let trail = CALayer(), smoke = streak(length, 3, [gray(1, 0), gray(1, 0.14), gray(1, 0.5)]), middle: CGFloat = 1.5
        trail.bounds = smoke.bounds
        trail.anchorPoint = smoke.anchorPoint
        smoke.cornerRadius = 0
        smoke.position = CGPoint(x: length - 2.5, y: middle)
        // 위에서 본 비행기: 몸통, 뒤로 젖힌 날개, 꼬리날개.
        let lines = CGMutablePath(), jet = CGMutablePath()
        jet.addRoundedRect(in: CGRect(x: -2.2, y: -0.35, width: 4.4, height: 0.7), cornerWidth: 0.35, cornerHeight: 0.35)
        for side in [-1, 1] as [CGFloat] {
            lines.addLines(between: [CGPoint(x: length, y: middle + side * 0.35), CGPoint(x: length, y: middle + side * 0.75),
                                     CGPoint(x: 0, y: middle + side * 1.5), CGPoint(x: 0, y: middle)])
            lines.closeSubpath()
            for (x, reach, chord) in [(0.7, 1.9, 1.1), (-1.5, 0.8, 0.6)] as [(CGFloat, CGFloat, CGFloat)] {
                let tip = x - reach * 0.75
                jet.addLines(between: [CGPoint(x: x, y: 0), CGPoint(x: tip, y: side * reach),
                                       CGPoint(x: tip - chord * 0.5, y: side * reach), CGPoint(x: x - chord, y: 0)])
                jet.closeSubpath()
            }
        }
        let shape = CAShapeLayer(), body = CAShapeLayer()
        shape.path = lines
        smoke.mask = shape
        (body.path, body.fillColor, body.position) = (jet, gray(1, 0.95), CGPoint(x: length, y: middle))
        [smoke, body].forEach(trail.addSublayer)
        let y = CGFloat.random(in: 8 ... 34), rise = CGFloat.random(in: -16 ... 10)
        let a = CGPoint(x: left ? size.width + 4 : -4, y: y), b = CGPoint(x: left ? -length - 4 : size.width + length + 4, y: y + rise)
        trail.setAffineTransform(CGAffineTransform(rotationAngle: atan2(b.y - a.y, b.x - a.x)))
        let seconds = Double.random(in: 20 ... 28)
        fly(trail, from: a, to: b, seconds)
        return (trail, seconds)
    }

    /// 느슨한 대형으로 멀리 지나가는 새 떼. 저마다 다른 박자로 날개를 친다.
    private static func birds(_ size: CGSize, dusk: Bool) -> (CALayer, Double) {
        let flock = CALayer(), left = Bool.random(), side: CGFloat = left ? -1 : 1
        func wings(_ span: CGFloat, _ lift: CGFloat) -> CGPath {
            let p = CGMutablePath()
            p.move(to: CGPoint(x: -span, y: -lift))
            p.addQuadCurve(to: .zero, control: CGPoint(x: -span * 0.45, y: -lift * 1.25))
            p.addQuadCurve(to: CGPoint(x: span, y: -lift), control: CGPoint(x: span * 0.45, y: -lift * 1.25))
            return p
        }
        for i in 0 ..< Int.random(in: 4 ... 8) {
            let bird = CAShapeLayer(), span = CGFloat.random(in: 1.9 ... 2.8), row = CGFloat((i + 1) / 2)
            bird.position = CGPoint(x: -side * row * .random(in: 6 ... 8.5), y: row * .random(in: 2.6 ... 4) * (i.isMultiple(of: 2) ? 1 : -1))
            bird.path = wings(span, span * 0.5)
            bird.fillColor = nil
            bird.strokeColor = dusk ? rgb(0.10, 0.08, 0.16, 0.85) : rgb(0.05, 0.10, 0.20, 0.7)
            (bird.lineWidth, bird.lineCap, bird.lineJoin) = (0.8, .round, .round)
            let flap = CAKeyframeAnimation(keyPath: "path")
            // 몇 번 치고 잠깐 활공한다.
            let up = wings(span, span * 0.75), down = wings(span, -span * 0.35), glide = wings(span, span * 0.22)
            (flap.values, flap.keyTimes) = ([up, down, up, down, up, down, glide, glide, up], [0, 0.09, 0.18, 0.27, 0.36, 0.45, 0.55, 0.86, 1])
            (flap.duration, flap.repeatCount, flap.timeOffset) = (.random(in: 2.2 ... 3), .infinity, .random(in: 0 ... 2))
            bird.add(flap, forKey: "flap")
            flock.addSublayer(bird)
        }
        let y = size.height * .random(in: 0.46 ... 0.56), margin: CGFloat = 44
        let seconds = Double.random(in: 15 ... 22)
        fly(flock, from: CGPoint(x: left ? size.width + margin : -margin, y: y), to: CGPoint(x: left ? -margin : size.width + margin, y: y - .random(in: 4 ... 20)), seconds)
        return (flock, seconds)
    }
}

// MARK: - 번개

@MainActor
private enum Lightning {
    /// 구름 속이 먼저 밝아지고, 가지 친 줄기가 한 번 치고, 꺼지기 전에 한 번 더 약하게 번쩍인다. 1초에 세 번을 넘지 않는다.
    static func strike(in sky: CALayer, size: CGSize) {
        let x = size.width * .random(in: 0.34 ... 0.9)
        let near = Double.random(in: 0 ... 1) > 0.35 // 셋 중 하나는 구름 뒤에서만 번쩍인다.

        let glow = CAGradientLayer()
        glow.type = .radial
        glow.frame = CGRect(x: x - 150, y: -110, width: 300, height: 240)
        (glow.startPoint, glow.endPoint) = (CGPoint(x: 0.5, y: 0.5), CGPoint(x: 1, y: 1))
        glow.colors = [rgb(0.86, 0.89, 1, near ? 0.62 : 0.5), rgb(0.62, 0.68, 1, 0.22), rgb(0.5, 0.55, 1, 0)]
        glow.locations = [0, 0.4, 1]
        let bolt = CALayer()
        bolt.frame = CGRect(origin: .zero, size: size)
        bolt.addSublayer(glow)

        if near {
            var paths: [(CGPath, CGFloat)] = []
            let end = CGPoint(x: x + .random(in: -34 ... 34), y: size.height * .random(in: 0.66 ... 0.98))
            let trunk = jag(from: CGPoint(x: x, y: -6), to: end, spread: 15)
            paths.append((line(trunk), 1.4))
            for _ in 0 ..< Int.random(in: 2 ... 3) {
                let from = trunk[Int.random(in: trunk.count / 5 ... trunk.count * 3 / 5)]
                let to = CGPoint(x: from.x + .random(in: 14 ... 38) * (Bool.random() ? 1 : -1), y: from.y + .random(in: 16 ... 40))
                paths.append((line(jag(from: from, to: to, spread: 7)), 0.7))
            }
            for (path, width) in paths {
                for (extra, color) in [(7.0, rgb(0.55, 0.62, 1, 0.16)), (2.6, rgb(0.72, 0.78, 1, 0.42)), (0, rgb(0.97, 0.98, 1, 1))] {
                    let s = CAShapeLayer()
                    s.path = path
                    s.fillColor = nil
                    s.strokeColor = color
                    s.lineWidth = width + extra * (width > 1 ? 1 : 0.5)
                    (s.lineJoin, s.lineCap) = (.round, .round)
                    bolt.addSublayer(s)
                }
            }
        }
        bolt.opacity = 0
        // 비와 가림막 사이: 글자를 누르는 가림막은 번개도 눌러야 한다.
        sky.insertSublayer(bolt, below: sky.sublayers?.last)
        let flicker = CAKeyframeAnimation(keyPath: "opacity")
        flicker.values = near ? [0, 1, 0.22, 0.8, 0.3, 0] : [0, 0.8, 0.3, 0.55, 0.2, 0]
        flicker.keyTimes = [0, 0.05, 0.17, 0.27, 0.46, 1]
        flicker.duration = 0.85
        bolt.add(flicker, forKey: "strike")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { bolt.removeFromSuperlayer() }
    }

    /// 가운데를 옆으로 밀며 반씩 쪼갠 꺾은선.
    private static func jag(from a: CGPoint, to b: CGPoint, spread: CGFloat) -> [CGPoint] {
        var points = [a, b]
        var spread = spread
        while points.count < 33 {
            var next = [points[0]]
            for (p, q) in zip(points, points.dropFirst()) {
                let push = CGFloat.random(in: -spread ... spread)
                let d = max(hypot(q.x - p.x, q.y - p.y), 0.01)
                next.append(CGPoint(x: (p.x + q.x) / 2 - (q.y - p.y) / d * push, y: (p.y + q.y) / 2 + (q.x - p.x) / d * push))
                next.append(q)
            }
            points = next
            spread *= 0.54
        }
        return points
    }

    private static func line(_ points: [CGPoint]) -> CGPath {
        let p = CGMutablePath()
        p.addLines(between: points)
        return p
    }
}

// MARK: - 그림 재료

/// 같은 씨앗이면 늘 같은 수를 준다. 카드를 다시 열 때마다 별과 빛줄기 자리가 바뀌지 않게 한다.
private struct SeededDice {
    private var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 }

    mutating func next() -> Double {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Double(state >> 33) / Double(1 << 31)
    }
}

@MainActor
private enum SkyImages {
    enum CloudTone: Int { case fair, dusk, overcast, rain, storm, night, fog

        /// 그늘진 쪽과 빛 받는 쪽.
        var colors: (dark: SIMD3<Float>, light: SIMD3<Float>) {
            switch self {
            case .fair: ([0.44, 0.56, 0.71], [0.90, 0.94, 0.98])
            case .dusk: ([0.33, 0.28, 0.42], [0.93, 0.62, 0.52])
            case .overcast: ([0.30, 0.35, 0.42], [0.60, 0.65, 0.71])
            case .rain: ([0.20, 0.25, 0.32], [0.52, 0.58, 0.66])
            case .storm: ([0.08, 0.09, 0.15], [0.34, 0.37, 0.47])
            case .night: ([0.08, 0.10, 0.16], [0.30, 0.35, 0.46])
            case .fog: ([0.46, 0.49, 0.53], [0.70, 0.73, 0.76])
            }
        }
    }

    struct Cloud: Hashable, Sendable {
        let cover: Double
        let tone: CloudTone
        let seed: UInt32
        let kind: CloudNoise.Kind
        let width: Int

        init(cover: Double, tone: CloudTone, seed: UInt32, kind: CloudNoise.Kind, width: Int) {
            self.cover = (cover * 10).rounded() / 10
            (self.tone, self.seed, self.kind, self.width) = (tone, seed, kind, width)
        }
    }

    /// 구름 하나짜리 그림의 번호.
    nonisolated static let heaps: ClosedRange<UInt32> = 0 ... 6
    nonisolated static let wisps: ClosedRange<UInt32> = 7 ... 9

    private static var clouds: [Cloud: CGImage] = [:]
    /// 카드가 열릴 때 하늘을 두세 번 다시 짜도 같은 구름은 한 번만 그린다.
    private static var drawing: [Cloud: Task<CGImage?, Never>] = [:]

    /// 결이 있는 구름 한 장(좌우가 이어진다). 해가 있는 오른쪽 위에서 빛을 받아 가장자리가 밝다.
    static func cloud(_ cloud: Cloud) async -> CGImage? {
        let task = drawing[cloud] ?? Task.detached(priority: .userInitiated) {
            CloudNoise(seed: cloud.seed, width: cloud.width).render(cover: Float(cloud.cover), colors: cloud.tone.colors, kind: cloud.kind)
        }
        drawing[cloud] = task
        let image = await task.value
        drawing[cloud] = nil
        if clouds.count >= 24 { clouds = [:] } // 날씨가 여러 번 바뀌어도 쌓이지 않게.
        clouds[cloud] = image
        return image
    }

    static func cached(_ cloud: Cloud) -> CGImage? { clouds[cloud] }

    private static func draw(_ width: CGFloat, _ height: CGFloat, _ scale: CGFloat, _ body: (CGContext) -> Void) -> CGImage? {
        guard let c = CGContext(data: nil, width: Int((width * scale).rounded(.up)), height: Int((height * scale).rounded(.up)), bitsPerComponent: 8,
                                bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.scaleBy(x: scale, y: scale)
        body(c)
        return c.makeImage()
    }

    private static func gradient(_ colors: [CGColor], _ locations: [CGFloat]) -> CGGradient {
        CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: colors as CFArray, locations: locations)!
    }

    /// 가장자리가 부드러운 흰 점(32화소). 눈·물방울·별이 크기만 바꿔 함께 쓴다.
    static let dot = draw(32, 32, 1) { c in
        c.drawRadialGradient(gradient([gray(1, 1), gray(1, 0.9), gray(1, 0)], [0, 0.45, 1]), startCenter: CGPoint(x: 16, y: 16), startRadius: 0,
                             endCenter: CGPoint(x: 16, y: 16), endRadius: 16, options: [])
    }

    static func dotScale(points: Double) -> CGFloat { 32 / points }

    /// 양 끝이 흐린 빗줄기. 아래쪽이 가장 밝다. 기울여도 계단이 지지 않게 양옆도 한 점씩 흐린다.
    static func streak(length: Double, width: Double, scale: CGFloat) -> CGImage? {
        draw(width + 1, length, scale) { c in
            c.drawLinearGradient(gradient([gray(1, 0), gray(1, 0.55), gray(1, 1), gray(1, 0)], [0, 0.55, 0.86, 1]), start: CGPoint(x: 0, y: length), end: .zero, options: [])
            c.setBlendMode(.destinationIn)
            c.drawLinearGradient(gradient([gray(1, 0), gray(1, 1), gray(1, 0)], [0, 0.5, 1]), start: .zero, end: CGPoint(x: width + 1, y: 0), options: .drawsAfterEndLocation)
        }
    }

    static func ripple(scale: CGFloat) -> CGImage? {
        draw(20, 6, scale) { c in
            c.setStrokeColor(gray(1, 1))
            c.setLineWidth(1)
            c.strokeEllipse(in: CGRect(x: 0.5, y: 0.5, width: 19, height: 5))
        }
    }

    static func stars(size: CGSize, scale: CGFloat, count: Int) -> CGImage? {
        draw(size.width, size.height, scale) { c in
            var dice = SeededDice(seed: 5)
            for _ in 0 ..< count {
                // 밝은 별은 드물다. 아래쪽은 지평선 공기에 묻힌다.
                let bright = pow(dice.next(), 3), depth = dice.next()
                let r = 0.35 + 0.55 * bright
                let warm = dice.next()
                c.setFillColor(rgb(0.86 + 0.14 * warm, 0.9, 1 - 0.12 * warm, (0.25 + 0.7 * bright) * (1 - 0.75 * depth)))
                c.fillEllipse(in: CGRect(x: size.width * dice.next() - r, y: size.height * (1 - depth) - r, width: 2 * r, height: 2 * r))
            }
        }
    }

    /// 실제 위상의 달. 북반구에서 보는 대로 차오를 때 오른쪽이 밝다.
    static func moon(phase: Double, radius r: CGFloat, scale: CGFloat) -> CGImage? {
        draw(2 * r + 2, 2 * r + 2, scale) { c in
            let center = CGPoint(x: r + 1, y: r + 1)
            let disc = CGRect(x: 1, y: 1, width: 2 * r, height: 2 * r)
            // 그늘진 쪽은 하늘과 거의 같다. 조금 밝히기만 해도 회색 원판으로 보인다.
            c.setFillColor(rgb(0.55, 0.62, 0.78, 0.05))
            c.fillEllipse(in: disc)
            // 밝은 반원 + 반대쪽으로 부풀거나 파인 타원 경계.
            let waxing = phase < 0.5, side: CGFloat = waxing ? 1 : -1
            let edge = cos(2 * .pi * phase) * side // 1 이면 오른쪽 끝, -1 이면 왼쪽 끝
            func lit(_ edge: CGFloat) -> CGPath {
                let path = CGMutablePath(), steps = 48
                for i in 0 ... steps {
                    let t = .pi / 2 - .pi * CGFloat(i) / CGFloat(steps)
                    let p = CGPoint(x: center.x + side * r * cos(t), y: center.y + r * sin(t))
                    i == 0 ? path.move(to: p) : path.addLine(to: p)
                }
                for i in 0 ... steps {
                    let t = -.pi / 2 + .pi * CGFloat(i) / CGFloat(steps)
                    path.addLine(to: CGPoint(x: center.x + edge * r * cos(t), y: center.y + r * sin(t)))
                }
                path.closeSubpath()
                return path
            }
            let stain = gradient([rgb(0.42, 0.42, 0.5, 0.26), rgb(0.42, 0.42, 0.5, 0)], [0, 1])
            // 명암 경계는 칼로 자른 듯하지 않다. 넓은 것부터 옅게 겹쳐 번지게 한다.
            for (spread, alpha) in [(0.16, 0.25), (0.10, 0.35), (0.04, 0.5), (-0.03, 1)] as [(CGFloat, CGFloat)] {
                c.saveGState()
                c.addPath(lit(min(max(CGFloat(edge) - side * spread, -1), 1)))
                c.clip()
                c.drawRadialGradient(gradient([rgb(1, 0.99, 0.95, alpha), rgb(0.93, 0.93, 0.90, alpha), rgb(0.76, 0.78, 0.80, alpha)], [0, 0.7, 1]),
                                     startCenter: CGPoint(x: center.x + r * 0.2, y: center.y + r * 0.2), startRadius: 0, endCenter: center, endRadius: r * 1.1, options: .drawsAfterEndLocation)
                c.restoreGState()
            }
            // 달의 바다. 가장자리가 없는 얼룩이다.
            c.addPath(lit(CGFloat(edge)))
            c.clip()
            for (x, y, s) in [(-0.35, 0.35, 0.34), (0.12, 0.42, 0.24), (0.38, 0.10, 0.20), (-0.42, -0.12, 0.26), (-0.05, -0.48, 0.15)] as [(CGFloat, CGFloat, CGFloat)] {
                let at = CGPoint(x: center.x + x * r, y: center.y + y * r)
                c.drawRadialGradient(stain, startCenter: at, startRadius: 0, endCenter: at, endRadius: s * r * 1.35, options: [])
            }
        }
    }
}

/// 좌우로 이어지는 값 잡음을 여러 겹 더해 구름 결을 만든다.
private struct CloudNoise {
    /// 하나(투명한 바탕에 구름 하나), 덮은 구름, 안개.
    enum Kind { case one, sheet, fog }
    let seed: UInt32
    let width: Int
    private static let height = 130

    private func lattice(_ x: Int, _ y: Int, _ octave: Int) -> Float {
        var n = UInt32(truncatingIfNeeded: x) &* 374_761_393 &+ UInt32(truncatingIfNeeded: y) &* 668_265_263 &+ (seed &+ UInt32(octave)) &* 2_246_822_519
        n = (n ^ (n >> 13)) &* 1_274_126_177
        return Float((n ^ (n >> 16)) & 0xFFFF) / 65535
    }

    private func value(_ x: Float, _ y: Float, period: Int, octave: Int) -> Float {
        let xi = Int(x.rounded(.down)), yi = Int(y.rounded(.down))
        let fx = x - Float(xi), fy = y - Float(yi)
        let sx = fx * fx * (3 - 2 * fx), sy = fy * fy * (3 - 2 * fy)
        let x0 = ((xi % period) + period) % period, x1 = (x0 + 1) % period
        let top = lattice(x0, yi, octave) * (1 - sx) + lattice(x1, yi, octave) * sx
        let bottom = lattice(x0, yi + 1, octave) * (1 - sx) + lattice(x1, yi + 1, octave) * sx
        return top * (1 - sy) + bottom * sy
    }

    /// 0…1. `cells` 는 폭을 나누는 칸 수, `flat` 은 세로로 눌린 정도.
    private func fbm(_ u: Float, _ v: Float, cells: Int, flat: Float) -> Float {
        var sum: Float = 0, amp: Float = 0.5, total: Float = 0, n = cells
        for octave in 0 ..< 6 {
            sum += amp * value(u * Float(n), v * Float(n) * flat, period: n, octave: octave)
            total += amp
            amp *= 0.52
            n *= 2
        }
        return sum / total
    }

    /// 구름 모양: 반폭과 키(점). 보통·납작하고 긴·높이 솟은·넓은·작은 조각·얇은 판·탑.
    private static let shapes: [(half: Float, tall: Float)] = [(96, 74), (118, 50), (74, 98), (110, 66), (62, 48), (120, 34), (90, 90)]

    /// 뭉게구름 하나. 봉우리 몇 개로 큰 윤곽을 잡고, 동글동글한 잡음으로 부풀린 뒤, 해 쪽(오른쪽 위)에 쌓인 두께만큼 그늘을 준다.
    private func puff(_ colors: (dark: SIMD3<Float>, light: SIMD3<Float>)) -> CGImage? {
        let w = width, h = Self.height
        var dice = SeededDice(seed: UInt64(seed) + 2)
        func pick(_ a: Float, _ b: Float) -> Float { a + (b - a) * Float(dice.next()) }
        let (half, tall) = Self.shapes[Int(seed) % Self.shapes.count]
        let base = Float(h) - 16
        let peaks = (0 ..< 4).map { i in (at: (Float(i) + pick(0, 1)) / 2 - 1, high: pick(0.5, 1), wide: pick(0.32, 0.58)) }
        var dense = [Float](repeating: 0, count: w * h), lumps = dense
        for x in 0 ..< w {
            let t = (Float(x) - Float(w) / 2) / half, rim = max(0, 1 - pow(abs(t), 3))
            let top = max(4, tall * rim * peaks.map { $0.high * exp(-pow((t - $0.at) / $0.wide, 2)) }.reduce(0.18, max))
            for y in 0 ..< h {
                let up = (base - Float(y)) / top // 0 바닥, 1 꼭대기
                let hull = up >= 0 ? 1 - up * up : 1 + up * top / 12
                let u = Float(x) / Float(w), v = Float(y) / Float(h)
                let lump = billow(u, v) - 0.55
                lumps[y * w + x] = lump
                dense[y * w + x] = hull * 0.95 + lump * (1.5 + 0.4 * max(0, up)) - (1 - rim) * 1.4 - 0.12
            }
        }
        func at(_ x: Int, _ y: Int) -> Float { x < w && y >= 0 ? max(0, min(1, dense[y * w + x])) : 0 }
        return image { x, y in
            let a = max(0, min(1, (dense[y * w + x] - 0.02) / 0.34))
            var shade: Float = 0
            for step in 1 ... 6 { shade += at(x + step * 3, y - step * 4) }
            let lit = max(0, min(1, 0.16 + 0.95 * exp(-shade * 0.42) + 0.14 * (base - Float(y)) / tall + 0.7 * lumps[y * w + x]))
            return (colors.dark + (colors.light - colors.dark) * lit, a * a * (3 - 2 * a))
        }
    }

    /// 골이 날카롭고 등이 둥근 잡음(0…1).
    private func billow(_ u: Float, _ v: Float) -> Float {
        var sum: Float = 0, amp: Float = 0.5, total: Float = 0, n = 6
        for octave in 0 ..< 5 {
            sum += amp * (1 - abs(2 * value(u * Float(n), v * Float(n) * 0.55, period: n, octave: octave + 20) - 1))
            total += amp
            amp *= 0.5
            n *= 2
        }
        return sum / total
    }

    /// 바람에 길게 빗긴 새털구름. 가장자리로 갈수록 풀린다.
    private func wisp(_ colors: (dark: SIMD3<Float>, light: SIMD3<Float>)) -> CGImage? {
        image { x, y in
            let u = Float(x) / Float(width), v = Float(y) / Float(Self.height)
            let bend = v + 0.22 * sin(u * 3 + Float(seed)) * 0.5 + 0.30 * (u - 0.5)
            let fine = fbm(u, bend, cells: 3, flat: 3.4), broad = fbm(u, v, cells: 4, flat: 0.5)
            let edge = max(0, 1 - pow(2 * u - 1, 2)) * max(0, 1 - pow(2.3 * (v - 0.5), 2))
            let a = max(0, min(1, (fine * 0.65 + broad * 0.35 - 0.42) / 0.30)) * edge
            return (colors.light, a * a * (3 - 2 * a) * 0.85)
        }
    }

    func render(cover: Float, colors: (dark: SIMD3<Float>, light: SIMD3<Float>), kind: Kind) -> CGImage? {
        if kind == .one { return SkyImages.wisps.contains(seed) ? wisp(colors) : puff(colors) }
        let w = width, h = Self.height
        let (cells, stretch, soft): (Int, Float, Float) = kind == .fog ? (max(2, w / 210), 2.4, 0.40) : (max(4, w / 105), 1.7, 0.16)
        let flat = stretch * Float(h) / Float(w)
        // 잡음 값은 가운데로 몰려 있어 덮는 정도를 그 폭에 맞춘다.
        let threshold = 0.66 - 0.34 * cover
        var field = [Float](repeating: 0, count: w * h)
        for y in 0 ..< h { for x in 0 ..< w { field[y * w + x] = fbm(Float(x) / Float(w), Float(y) / Float(h), cells: cells, flat: flat) } }
        // 넓은 얼룩을 얹어 짙은 곳과 트인 곳이 번갈아 지나가게 한다.
        let wide = max(2, w / 260)
        for y in 0 ..< h { for x in 0 ..< w { field[y * w + x] += (value(Float(x) / Float(w) * Float(wide), Float(y) / Float(h), period: wide, octave: 9) - 0.5) * 0.22 } }
        return image { x, y in
            let v = Float(y) / Float(h)
            // 아래로 갈수록 옅어져 카드 중간에 구름 바닥이 칼로 자른 듯 보이지 않는다.
            let fall: Float = kind == .fog ? sin(.pi * v) : 1 - max(0, min(1, (v - 0.45) / 0.55))
            let d = field[y * w + x]
            let a = max(0, min(1, (d - threshold) / soft))
            // 해 쪽(오른쪽 위)이 더 트여 있으면 빛을 받은 면이다.
            let toward = field[max(0, y - 6) * w + (x + 6) % w]
            let lit = max(0, min(1, 0.5 + (d - toward) * 5 - (d - threshold) * 0.9))
            return (colors.dark + (colors.light - colors.dark) * lit, a * a * (3 - 2 * a) * fall)
        }
    }

    private func image(_ pixel: (Int, Int) -> (color: SIMD3<Float>, alpha: Float)) -> CGImage? {
        let w = width, h = Self.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0 ..< h {
            for x in 0 ..< w {
                let (c, a) = pixel(x, y), i = (y * w + x) * 4
                pixels[i] = UInt8(c.x * a * 255); pixels[i + 1] = UInt8(c.y * a * 255); pixels[i + 2] = UInt8(c.z * a * 255); pixels[i + 3] = UInt8(a * 255)
            }
        }
        guard let data = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
