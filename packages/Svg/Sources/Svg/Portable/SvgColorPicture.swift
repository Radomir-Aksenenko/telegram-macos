import Foundation

public struct SvgColorPicture {
    private static let mostBytes = 1 << 23

    public let size: CGSize
    private let tree: SvgTree, frame: SvgFrame?

    public init?(_ data: Data) {
        guard data.count <= Self.mostBytes, let tree = SvgTree([UInt8](data)), let canvas = SvgCanvas(size: CGSize(width: 1, height: 1), scale: 1) else { return nil }
        let root = tree.elements[0]
        func side(_ name: String) -> Float? {
            guard let value = root[name], value.startsNumber(at: value.startIndex), value.last != UInt8(ascii: "%") else { return nil }
            return value.pixels(fontSize: 16, from: 0, of: 0)
        }
        var frame = SvgFrame(root["viewBox"]), size = SIMD2(side("width") ?? 0, side("height") ?? 0)
        if frame == nil, size.x <= 0 || size.y <= 0 {
            guard let bounds = SvgPainter(tree, canvas).bounds(size), canvas.image() != nil else { return nil }
            frame = SvgFrame(bounds, size)
        }
        if let frame {
            let ratio = frame.size.x / frame.size.y
            if size.x <= 0, size.y <= 0 { size = frame.size }
            if size.x <= 0 { size.x = size.y * ratio }
            if size.y <= 0 { size.y = size.x / ratio }
        }
        guard size.x > 0, size.y > 0, size.x.isFinite, size.y.isFinite else { return nil }
        (self.tree, self.frame, self.size) = (tree, frame, CGSize(width: CGFloat(size.x), height: CGFloat(size.y)))
    }

    public func image(scale: CGFloat) -> SvgImage? { SvgCanvas(size: size, scale: scale).flatMap { image(on: $0, scale: scale) } }

    func image(on canvas: SvgCanvas, scale: CGFloat) -> SvgImage? {
        SvgPainter(tree, canvas).paint(SIMD2(Float(size.width), Float(size.height)), frame, scale: scale)
        return canvas.image()
    }
}

private extension AffineTransform {
    init(_ matrix: SvgMatrix) { self.init(m11: CGFloat(matrix.a), m12: CGFloat(matrix.b), m21: CGFloat(matrix.c), m22: CGFloat(matrix.d), tX: CGFloat(matrix.x), tY: CGFloat(matrix.y)) }

    var scale: Double { ((Double(m11) * Double(m11) + Double(m12) * Double(m12) + Double(m21) * Double(m21) + Double(m22) * Double(m22)) / 2).squareRoot() }

    func moved(_ point: SvgPoint) -> SvgPoint {
        SvgPoint(Double(m11) * point.x + Double(m21) * point.y + Double(tX), Double(m12) * point.x + Double(m22) * point.y + Double(tY))
    }
}

private struct SvgFrame {
    let origin: SIMD2<Float>, size: SIMD2<Float>

    init?(_ text: SvgText?) {
        let values = (text?.numbers ?? []).map { Float($0.value) }
        guard values.count == 4, values.allSatisfy(\.isFinite), values[2] > 0, values[3] > 0 else { return nil }
        (origin, size) = (SIMD2(values[0], values[1]), SIMD2(values[2], values[3]))
    }

    init(_ bounds: SvgBounds, _ size: SIMD2<Float>) {
        origin = SIMD2(size.x > 0 ? 0 : bounds.left, size.y > 0 ? 0 : bounds.top)
        self.size = SIMD2(size.x > 0 ? size.x : bounds.right - bounds.left, size.y > 0 ? size.y : bounds.bottom - bounds.top)
    }

    func matrix(into room: SIMD2<Float>, _ aspect: SvgText?) -> SvgMatrix {
        var scale = room / size, gap = SIMD2<Float>.zero
        let aspect = aspect ?? []
        if !aspect.contains("none") {
            scale = SIMD2(repeating: aspect.contains("slice") ? scale.max() : scale.min())
            gap = room - size * scale
            gap.x *= aspect.contains("xMin") ? 0 : aspect.contains("xMax") ? 1 : 0.5
            gap.y *= aspect.contains("YMin") ? 0 : aspect.contains("YMax") ? 1 : 0.5
        }
        return SvgMatrix(a: scale.x, b: 0, c: 0, d: scale.y, x: gap.x - origin.x * scale.x, y: gap.y - origin.y * scale.y)
    }
}

private struct SvgPainter {
    private struct Spot {
        var look = SvgLook()
        var matrix: AffineTransform
        var view: SIMD2<Float>
        var room: (width: SvgText?, height: SvgText?) = (nil, nil), window: [SvgPoint] = []
        var opacity: Float = 1, isMasked = false, isClip = false
        var mask: SvgSheet?, sheets: [SvgSheet] = []
        var path: [Int] = []
    }

    private static let depth = 64, tolerance = 0.04, mostMemory = 1 << 27
    private static let geometry: Set = ["d", "x", "y", "width", "height", "rx", "ry", "cx", "cy", "r", "x1", "y1", "x2", "y2", "points"]
    private static let white = SvgPaint(SvgTint(repeating: 1))

    private let tree: SvgTree, canvas: SvgCanvas

    init(_ tree: SvgTree, _ canvas: SvgCanvas) { (self.tree, self.canvas) = (tree, canvas) }

    func bounds(_ size: SIMD2<Float>) -> SvgBounds? { enter(0, Spot(matrix: .identity, view: size)).flatMap(bounds) }

    func paint(_ size: SIMD2<Float>, _ frame: SvgFrame?, scale: CGFloat) {
        var spot = Spot(matrix: AffineTransform(scale: scale), view: size)
        if let frame {
            spot.matrix.prepend(AffineTransform(frame.matrix(into: size, tree.elements[0]["preserveAspectRatio"])))
            spot.view = frame.size
        }
        paint(0, spot)
    }

    private enum Frame {
        case paint(PaintFrame)
        case mask(MaskFrame)
    }

    private enum PaintStage {
        case clip
        case afterClip
        case mask
        case afterMask
        case draw
        case children
    }

    private struct PaintFrame {
        var spot: Spot
        let children: [Int]
        let inks: [(paint: SvgPaint, opacity: Float, isStroke: Bool)]
        var stage: PaintStage = .clip
        var next = 0
        var isLayer = false
        var savedOpacity: Float = 1
        var savedMask: SvgSheet?
    }

    private struct MaskFrame {
        var spot: Spot
        let userMask: SvgSheet?
        let isClip: Bool
        var children: [Int] = []
        var next = 0
        var awaitingClip = false
    }

    private func paint(_ index: Int, _ parent: Spot) {
        var frames: [Frame] = []
        var maskResult: SvgSheet?

        func pushPaint(_ child: Int, _ parentSpot: Spot) {
            guard var spot = enter(child, parentSpot) else { return }
            let look = spot.look, list = children(spot)
            var inks: [(paint: SvgPaint, opacity: Float, isStroke: Bool)] = []
            if list.isEmpty, look.isVisible, tree.elements[child].isShape {
                if spot.isClip || !look.fill.isNone { inks.append(spot.isClip ? (Self.white, 1, false) : (look.fill, look.fillOpacity, false)) }
                if !spot.isClip, let stroke = look.stroke, !stroke.isNone, look.width > 0 { inks.append((stroke, look.strokeOpacity, true)) }
            }
            let count = max(list.count, inks.count)
            if !spot.isClip { spot.opacity *= look.own.opacity }
            guard count > 0, spot.opacity > 0 else {
                spot.sheets.forEach(canvas.release)
                return
            }
            if !spot.window.isEmpty {
                canvas.begin()
                canvas.paint([spot.window], isEvenOdd: false, .solid(SIMD4(repeating: 1)))
                guard cover(&spot, canvas.endAsMask(isAlpha: true, inside: spot.mask)) else {
                    spot.sheets.forEach(canvas.release)
                    return
                }
            }
            frames.append(.paint(PaintFrame(spot: spot, children: list, inks: inks)))
        }

        func pushMask(_ initialTarget: Int, _ initialUser: Spot, isClip: Bool) -> Bool {
            var target = initialTarget, user = initialUser, added = 0
            while true {
                guard !user.path.contains(target) else {
                    while added > 0 {
                        added -= 1
                        if case let .mask(failed) = frames.popLast() { failed.spot.sheets.forEach(canvas.release) }
                    }
                    return false
                }
                var spot = Spot(look: inherited(target), matrix: user.matrix, view: user.view, isClip: isClip, path: user.path)
                guard let entered = enter(target, spot) else {
                    while added > 0 {
                        added -= 1
                        if case let .mask(failed) = frames.popLast() { failed.spot.sheets.forEach(canvas.release) }
                    }
                    return false
                }
                spot = entered
                if tree.elements[target][isClip ? "clipPathUnits" : "maskContentUnits"]?.isWord("objectboundingbox") == true {
                    var local = user
                    local.matrix = .identity
                    guard let bounds = bounds(local) else {
                        spot.sheets.forEach(canvas.release)
                        while added > 0 {
                            added -= 1
                            if case let .mask(failed) = frames.popLast() { failed.spot.sheets.forEach(canvas.release) }
                        }
                        return false
                    }
                    spot.matrix.prepend(bounds.matrix)
                }
                if isClip, let clip = tree.element(spot.look.own.clip, named: "clipPath") {
                    frames.append(.mask(MaskFrame(spot: spot, userMask: user.mask, isClip: isClip, awaitingClip: true)))
                    added += 1
                    user = spot
                    target = clip
                    continue
                }
                canvas.begin()
                frames.append(.mask(MaskFrame(spot: spot, userMask: user.mask, isClip: isClip, children: children(spot))))
                return true
            }
        }

        pushPaint(index, parent)
        while !frames.isEmpty {
            let last = frames.count - 1
            switch frames[last] {
            case var .paint(frame):
                switch frame.stage {
                case .clip:
                    if let clip = tree.element(frame.spot.look.own.clip, named: "clipPath") {
                        frame.stage = .afterClip
                        frames[last] = .paint(frame)
                        if !pushMask(clip, frame.spot, isClip: true) {
                            frame.spot.sheets.forEach(canvas.release)
                            frames.removeLast()
                        }
                    } else {
                        frame.stage = .mask
                        frames[last] = .paint(frame)
                    }
                case .afterClip:
                    guard cover(&frame.spot, maskResult) else {
                        maskResult = nil
                        frame.spot.sheets.forEach(canvas.release)
                        frames.removeLast()
                        continue
                    }
                    maskResult = nil
                    frame.stage = .mask
                    frames[last] = .paint(frame)
                case .mask:
                    if !frame.spot.isClip, let mask = tree.element(frame.spot.look.own.mask, named: "mask") {
                        frame.stage = .afterMask
                        frames[last] = .paint(frame)
                        if !pushMask(mask, frame.spot, isClip: false) {
                            frame.spot.sheets.forEach(canvas.release)
                            frames.removeLast()
                        }
                    } else {
                        frame.stage = .draw
                        frames[last] = .paint(frame)
                    }
                case .afterMask:
                    guard cover(&frame.spot, maskResult) else {
                        maskResult = nil
                        frame.spot.sheets.forEach(canvas.release)
                        frames.removeLast()
                        continue
                    }
                    maskResult = nil
                    frame.spot.isMasked = true
                    frame.stage = .draw
                    frames[last] = .paint(frame)
                case .draw:
                    let count = max(frame.children.count, frame.inks.count)
                    frame.isLayer = count > 1 && (frame.spot.opacity < 1 || frame.spot.isMasked)
                    frame.savedOpacity = frame.spot.opacity
                    frame.savedMask = frame.spot.mask
                    if frame.isLayer {
                        canvas.begin()
                        (frame.spot.opacity, frame.spot.mask, frame.spot.isMasked) = (1, nil, false)
                    }
                    frame.stage = .children
                    frames[last] = .paint(frame)
                case .children:
                    if frame.next < frame.children.count {
                        let child = frame.children[frame.next]
                        frame.next += 1
                        frames[last] = .paint(frame)
                        pushPaint(child, frame.spot)
                    } else {
                        if !frame.inks.isEmpty {
                            let paths = paths(frame.spot), lines = lines(paths, tolerance: Self.tolerance / frame.spot.matrix.scale)
                            for ink in frame.inks {
                                guard let shade = shade(ink.paint, opacity: ink.opacity * frame.spot.opacity, frame.spot, paths) else { continue }
                                var polygons = ink.isStroke ? strokes(lines, frame.spot.look, tolerance: Self.tolerance / frame.spot.matrix.scale) : lines.map(\.points)
                                for i in polygons.indices { for corner in polygons[i].indices { polygons[i][corner] = frame.spot.matrix.moved(polygons[i][corner]) } }
                                canvas.paint(polygons, isEvenOdd: !ink.isStroke && (frame.spot.isClip ? frame.spot.look.clipsEvenOdd : frame.spot.look.isEvenOdd), shade, inside: frame.spot.mask)
                            }
                        }
                        if frame.isLayer { canvas.end(opacity: frame.savedOpacity, inside: frame.savedMask) }
                        frame.spot.sheets.forEach(canvas.release)
                        frames.removeLast()
                    }
                }
            case var .mask(frame):
                if frame.awaitingClip {
                    frame.awaitingClip = false
                    guard cover(&frame.spot, maskResult) else {
                        maskResult = nil
                        frame.spot.sheets.forEach(canvas.release)
                        frames.removeLast()
                        continue
                    }
                    maskResult = nil
                    frame.children = children(frame.spot)
                    canvas.begin()
                    frames[last] = .mask(frame)
                } else if frame.next < frame.children.count {
                    let child = frame.children[frame.next]
                    frame.next += 1
                    frames[last] = .mask(frame)
                    pushPaint(child, frame.spot)
                } else {
                    maskResult = canvas.endAsMask(isAlpha: frame.isClip || frame.spot.look.own.isAlphaMask, inside: frame.userMask)
                    frame.spot.sheets.forEach(canvas.release)
                    frames.removeLast()
                }
            }
        }
    }

    private func enter(_ index: Int, _ parent: Spot) -> Spot? {
        let element = tree.elements[index]
        guard parent.path.count < Self.depth else {
            canvas.refuse()
            return nil
        }
        guard canvas.allows(16), let declarations = tree.declarations(of: index, canvas.allows(_:)) else { return nil }
        var spot = parent
        spot.path.append(index)
        (spot.sheets, spot.window, spot.room) = ([], [], (nil, nil))
        spot.look.read(declarations, view: parent.view)
        guard spot.look.own.isShown || element.isNamed("clipPath", "mask") else { return nil }
        if let matrix = spot.look.own.matrix, !element.isNamed("mask") { spot.matrix.prepend(AffineTransform(matrix)) }
        func length(_ value: SvgText?, of whole: Float) -> Float? {
            value.flatMap { $0.startsNumber(at: $0.startIndex) ? $0.pixels(fontSize: spot.look.fontSize, from: 0, of: whole) : nil }
        }
        func place() -> SvgMatrix { .moved(length(element["x"], of: parent.view.x) ?? 0, length(element["y"], of: parent.view.y) ?? 0) }
        if element.isNamed("use") {
            spot.matrix.prepend(AffineTransform(place()))
            spot.room = (element["width"], element["height"])
        } else if index != 0, element.isNamed("svg", "symbol") {
            let room = SIMD2(length(parent.room.width ?? element["width"], of: parent.view.x) ?? parent.view.x, length(parent.room.height ?? element["height"], of: parent.view.y) ?? parent.view.y)
            guard room.x > 0, room.y > 0 else { return nil }
            spot.matrix.prepend(AffineTransform(place()))
            if !spot.look.own.overflows {
                spot.window = [(0, 0), (1, 0), (1, 1), (0, 1)].map { spot.matrix.moved(SvgPoint($0.0 * Double(room.x), $0.1 * Double(room.y))) }
            }
            spot.view = room
            if let frame = SvgFrame(element["viewBox"]) {
                spot.matrix.prepend(AffineTransform(frame.matrix(into: room, element["preserveAspectRatio"])))
                spot.view = frame.size
            }
        }
        return spot
    }

    private func children(_ spot: Spot) -> [Int] {
        let element = tree.elements[spot.path[spot.path.count - 1]]
        if element.isNamed("use") {
            return tree.element(element.link).flatMap { !spot.path.contains($0) && (tree.elements[$0].isDrawn || tree.elements[$0].isNamed("symbol")) ? [$0] : nil } ?? []
        }
        guard element.isNamed("g", "svg", "symbol", "a", "switch", "clipPath", "mask"), canvas.allows(element.children.count) else { return [] }
        let children = element.isNamed("switch") ? element.children.first { !tree.elements[$0].isConditional }.map { [$0] } ?? [] : element.children
        return children.filter { tree.elements[$0].isDrawn }
    }

    private func cover(_ spot: inout Spot, _ sheet: SvgSheet?) -> Bool {
        guard let sheet else { return false }
        spot.mask = sheet
        spot.sheets.append(sheet)
        return true
    }

    private func inherited(_ index: Int) -> SvgLook {
        var path: [Int] = [], look = SvgLook()
        while let parent = tree.elements[path.last ?? index].parent { path.append(parent) }
        for parent in path.reversed() { look.read(tree.declarations(of: parent, canvas.allows(_:)) ?? [], view: .zero) }
        return look
    }

    private func bounds(_ root: Spot) -> SvgBounds? {
        var stack: [(spot: Spot, children: [Int], next: Int)] = [], known: SvgBounds?
        func visit(_ spot: Spot) {
            if tree.elements[spot.path[spot.path.count - 1]].isShape {
                let paths = paths(spot)
                guard !paths.isEmpty, canvas.allows(paths.reduce(0) { $0 + $1.points.count }) else { return }
                let box = SvgBounds(paths: paths.map { $0.mapped { let point = spot.matrix.moved(SvgPoint(Double($0), Double($1))); return (Float(point.x), Float(point.y)) } })
                known = known?.union(box) ?? box
            } else {
                let list = children(spot)
                if !list.isEmpty { stack.append((spot, list, 0)) }
            }
        }
        visit(root)
        while !stack.isEmpty {
            let top = stack.count - 1
            let child = stack[top].children[stack[top].next]
            stack[top].next += 1
            let spot = stack[top].spot
            if stack[top].next == stack[top].children.count { stack.removeLast() }
            if let next = enter(child, spot) { visit(next) }
        }
        return known
    }

    private func paths(_ spot: Spot) -> [SvgPath] {
        let element = tree.elements[spot.path[spot.path.count - 1]]
        guard canvas.allows(element.cost) else { return [] }
        let attributes = element.attributes.map { (name: String(decoding: $0.name.prefix(8), as: UTF8.self), value: $0.value) }.filter { Self.geometry.contains($0.name) }
        if let paths = SvgDocument.paths(of: String(decoding: element.name, as: UTF8.self), attributes, view: spot.view, fontSize: spot.look.fontSize, limit: Self.mostMemory) { return paths }
        canvas.refuse()
        return []
    }

    private func lines(_ paths: [SvgPath], tolerance: Double) -> [SvgSubpath] {
        guard tolerance.isFinite else { return [] }
        return paths.compactMap { path in
            func point(_ index: Int) -> SvgPoint { SvgPoint(Double(path.points[index]), Double(path.points[index + 1])) }
            guard canvas.allows(points: 1) else { return nil }
            var line = SvgSubpath(point(0))
            for index in stride(from: 2, to: path.points.count, by: 6) {
                let bend = SvgBend(line.points[line.points.count - 1], point(index), point(index + 2), point(index + 4), tolerance: tolerance)
                guard canvas.allows(points: bend.parts) else { return nil }
                line.add(bend)
            }
            line.isClosed = path.isClosed
            return line
        }
    }

    private func strokes(_ lines: [SvgSubpath], _ look: SvgLook, tolerance: Double) -> [[SvgPoint]] {
        let outline = SvgOutline(width: Double(look.width), miterLimit: Double(look.miterLimit), cap: look.cap, join: look.join)
        return canvas.pieces(of: look.dashes.isEmpty ? lines : dashes(lines, look), outline, tolerance: tolerance) ?? []
    }

    private func dashes(_ lines: [SvgSubpath], _ look: SvgLook) -> [SvgSubpath] {
        let sizes = look.dashes, sum = sizes.reduce(0, +)
        var result: [SvgSubpath] = []
        for line in lines {
            var part = 0, left = Double(look.dashOffset).truncatingRemainder(dividingBy: sum)
            if left < 0 { left += sum }
            while left > 0, left >= sizes[part] {
                guard canvas.allows(1) else { return [] }
                left -= sizes[part]
                part = (part + 1) % sizes.count
            }
            left = sizes[part] - left
            var dash = part % 2 == 0 ? SvgSubpath(line.points[0]) : nil
            for index in 1 ..< line.points.count + (line.isClosed ? 1 : 0) {
                let end = line.points[index % line.points.count]
                var start = line.points[index - 1], rest = ((end - start) * (end - start)).sum().squareRoot()
                while left < rest {
                    guard canvas.allows(points: 1) else { return [] }
                    start += (end - start) * (left / rest)
                    rest -= left
                    if var full = dash {
                        full.add(start)
                        result.append(full)
                        dash = nil
                    } else {
                        dash = SvgSubpath(start)
                    }
                    part = (part + 1) % sizes.count
                    left = sizes[part]
                }
                left -= rest
                dash?.add(end, isInsideCurve: index < line.points.count && line.isInsideCurve[index])
            }
            if let dash { result.append(dash) }
        }
        return result
    }

    private func shade(_ paint: SvgPaint, opacity: Float, _ spot: Spot, _ paths: [SvgPath]) -> SvgShade? {
        guard canvas.allows((paint.server?.count ?? 0) / 4) else { return nil }
        let plain = paint.tint(spot.look.color).map { SvgShade.tint($0, opacity: opacity) }
        guard let target = tree.element(paint.server, named: "linearGradient", "radialGradient") else { return plain }
        var chain = [target]
        while chain.count < Self.depth, let next = tree.element(tree.elements[chain[chain.count - 1]].link, named: "linearGradient", "radialGradient"), !chain.contains(next) { chain.append(next) }
        guard canvas.allows(chain.reduce(0) { $0 + tree.elements[$1].cost }) else { return nil }
        func value(_ name: String) -> SvgText? { chain.lazy.compactMap { tree.elements[$0][name] }.first }
        var stops = stops(chain)
        guard let last = stops.last else { return nil }
        let isBox = value("gradientUnits")?.isWord("userspaceonuse") != true, view = isBox ? SIMD2(1, 1) : spot.view, diagonal = ((view * view).sum() / 2).squareRoot()
        var matrix = value("gradientTransform").map { AffineTransform(SvgMatrix($0)) } ?? .identity
        if isBox {
            let bounds = SvgBounds(paths: paths)
            guard bounds.right > bounds.left, bounds.bottom > bounds.top else { return plain }
            matrix.append(bounds.matrix)
        }
        matrix.append(spot.matrix)
        func length(_ name: String, _ standard: Float, of whole: Float) -> Double {
            guard let value = value(name), value.startsNumber(at: value.startIndex) else { return Double(standard * whole) }
            return Double(value.pixels(fontSize: spot.look.fontSize, from: 0, of: whole))
        }
        let spread: SvgRamp.Spread = value("spreadMethod").map { $0.isWord("reflect") ? .reflect : $0.isWord("repeat") ? .again : .pad } ?? .pad
        let shape: SvgRamp.Shape, isFlat: Bool
        if tree.elements[target].isNamed("linearGradient") {
            let from = SvgPoint(length("x1", 0, of: view.x), length("y1", 0, of: view.y)), to = SvgPoint(length("x2", 1, of: view.x), length("y2", 0, of: view.y))
            (shape, isFlat) = (.linear(from: from, to: to), from == to)
        } else {
            let center = SvgPoint(length("cx", 0.5, of: view.x), length("cy", 0.5, of: view.y)), radius = length("r", 0.5, of: diagonal)
            let focus = SvgPoint(value("fx") == nil ? center.x : length("fx", 0, of: view.x), value("fy") == nil ? center.y : length("fy", 0, of: view.y))
            guard radius >= 0 else { return nil }
            let focusRadius = max(0, length("fr", 0, of: diagonal)), isEdge = focus == center && focusRadius == radius && spread == .pad
            if isEdge { stops = [(0, stops[0].tint), (1, stops[0].tint), (1, last.tint)] }
            (shape, isFlat) = (.radial(center: center, radius: radius, focus: focus, focusRadius: isEdge ? 0 : focusRadius), radius == 0)
        }
        if isFlat || stops.count == 1 { return .tint(last.tint, opacity: opacity) }
        return SvgRamp(shape, stops, spread, opacity: opacity, matrix: matrix).map(SvgShade.ramp)
    }

    private func stops(_ chain: [Int]) -> [SvgRamp.Stop] {
        guard canvas.allows(chain.reduce(0) { $0 + tree.elements[$1].children.count }), let owner = chain.first(where: { tree.elements[$0].children.contains { tree.elements[$0].isNamed("stop") } }) else { return [] }
        var base = inherited(owner), result: [SvgRamp.Stop] = []
        base.read(tree.declarations(of: owner, canvas.allows(_:)) ?? [], view: .zero)
        for child in tree.elements[owner].children where tree.elements[child].isNamed("stop") {
            guard canvas.allows(16), let declarations = tree.declarations(of: child, canvas.allows(_:)) else { return [] }
            var look = base
            look.read(declarations, view: .zero)
            let tint = look.own.stopColor.tint(look.color) ?? .zero
            result.append((max(result.last?.offset ?? 0, Double(tree.elements[child]["offset"]?.fraction ?? 0)), SvgTint(tint.x, tint.y, tint.z, tint.w * look.own.stopOpacity)))
        }
        return result
    }
}

private extension SvgBounds {
    var matrix: AffineTransform { AffineTransform(m11: CGFloat(right - left), m12: 0, m21: 0, m22: CGFloat(bottom - top), tX: CGFloat(left), tY: CGFloat(top)) }
}
