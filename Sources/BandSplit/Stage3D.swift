// BandSplit · Created by Omer Aviad
// © 2026 Omer Aviad. All rights reserved.

import AppKit
import BandSplitDSP
import SceneKit
import SwiftUI

/// Owns the SceneKit scene and keeps it in step with the engine.
final class Stage3DScene {
    let view = StageSCNView(frame: .zero, options: nil)
    weak var engine: SplitEngine?

    private let scene = SCNScene()
    private let cameraNode = SCNNode()
    private let listenerNode = SCNNode()
    private let listenerStem = SCNNode()
    private let listenerPulse = SCNNode()
    private let micNode = SCNNode()
    private let orbNode = SCNNode()
    private var speakerNodes: [String: SpeakerNode3D] = [:]
    private let target = SCNVector3(0, 0.55, -0.2)
    private var azimuth = 0.3, elevation = 0.8, distance = 5.6

    private static let gold = NSColor(red: 0.86, green: 0.71, blue: 0.42, alpha: 1)
    private static let goldLight = NSColor(red: 0.99, green: 0.89, blue: 0.64, alpha: 1)

    init() {
        view.scene = scene
        view.backgroundColor = NSColor(red: 0.035, green: 0.034, blue: 0.04, alpha: 1)
        view.antialiasingMode = .multisampling4X
        view.allowsCameraControl = false
        view.owner = self
        buildRoom()
        buildListener()
        buildCamera()
    }

    // MARK: Build

    private func buildCamera() {
        let cam = SCNCamera()
        cam.fieldOfView = 38
        cam.zNear = 0.05
        cam.zFar = 60
        cam.wantsHDR = true
        cam.bloomIntensity = 0.7
        cam.bloomThreshold = 0.92
        cam.bloomBlurRadius = 6
        cam.vignettingIntensity = 0.6
        cam.vignettingPower = 0.9
        cameraNode.camera = cam
        scene.rootNode.addChildNode(cameraNode)
        view.pointOfView = cameraNode
        updateCamera()
    }

    func updateCamera() {
        let x = target.x + CGFloat(distance * cos(elevation) * sin(azimuth))
        let y = target.y + CGFloat(distance * sin(elevation))
        let z = target.z + CGFloat(distance * cos(elevation) * cos(azimuth))
        cameraNode.position = SCNVector3(x, y, z)
        cameraNode.look(at: target)
    }

    func orbit(dx: CGFloat, dy: CGFloat) {
        azimuth -= Double(dx) * 0.008
        elevation = min(max(elevation - Double(dy) * 0.006, 0.12), 1.45)
        updateCamera()
    }

    func zoom(_ delta: CGFloat) {
        distance = min(max(distance * (1 - Double(delta) * 0.02), 2.5), 16)
        updateCamera()
    }

    func resetView() {
        azimuth = 0.3; elevation = 0.8; distance = 5.6
        SCNTransaction.begin(); SCNTransaction.animationDuration = 0.5
        updateCamera()
        SCNTransaction.commit()
    }

    private func buildRoom() {
        // Soft warm lighting.
        let ambient = SCNNode(); ambient.light = SCNLight(); ambient.light!.type = .ambient
        ambient.light!.color = NSColor(white: 0.18, alpha: 1)
        scene.rootNode.addChildNode(ambient)
        let key = SCNNode(); key.light = SCNLight(); key.light!.type = .omni
        key.light!.color = NSColor(red: 1, green: 0.9, blue: 0.75, alpha: 1); key.light!.intensity = 550
        key.position = SCNVector3(2.5, 4.5, 3)
        scene.rootNode.addChildNode(key)
        let rim = SCNNode(); rim.light = SCNLight(); rim.light!.type = .omni
        rim.light!.color = Self.gold; rim.light!.intensity = 90
        rim.position = SCNVector3(-3, 2.5, -3.5)
        scene.rootNode.addChildNode(rim)

        // Glossy dark floor.
        let floor = SCNFloor()
        floor.reflectivity = 0.18
        floor.reflectionFalloffEnd = 2.5
        let fm = SCNMaterial()
        fm.diffuse.contents = NSColor(red: 0.05, green: 0.048, blue: 0.055, alpha: 1)
        fm.lightingModel = .physicallyBased
        fm.roughness.contents = 0.8
        fm.metalness.contents = 0.0
        floor.materials = [fm]
        scene.rootNode.addChildNode(SCNNode(geometry: floor))

        // Gold half-metre grid, brighter every metre, and the room edge (8 × 8 m).
        var minor: [SCNVector3] = [], major: [SCNVector3] = []
        for i in -8...8 {
            let v = CGFloat(i) * 0.5
            let list = i % 2 == 0 ? (abs(i) == 8 ? nil : 1) : 0
            let seg = [SCNVector3(v, 0.002, -4), SCNVector3(v, 0.002, 4), SCNVector3(-4, 0.002, v), SCNVector3(4, 0.002, v)]
            if list == 1 { major += seg } else if list == 0 { minor += seg }
        }
        scene.rootNode.addChildNode(lines(minor, color: Self.gold.withAlphaComponent(0.06)))
        scene.rootNode.addChildNode(lines(major, color: Self.gold.withAlphaComponent(0.14)))
        let e: CGFloat = 4
        let edge = [SCNVector3(-e, 0.003, -e), SCNVector3(e, 0.003, -e), SCNVector3(e, 0.003, -e), SCNVector3(e, 0.003, e),
                    SCNVector3(e, 0.003, e), SCNVector3(-e, 0.003, e), SCNVector3(-e, 0.003, e), SCNVector3(-e, 0.003, -e)]
        scene.rootNode.addChildNode(lines(edge, color: Self.gold.withAlphaComponent(0.4)))
        let front = textNode("FRONT", size: 11, color: Self.gold.withAlphaComponent(0.55), billboard: false)
        front.eulerAngles.x = -.pi / 2
        front.position = SCNVector3(0, 0.004, -4.35)
        scene.rootNode.addChildNode(front)

        // Where the mic was at calibration.
        let laptop = SCNBox(width: 0.32, height: 0.02, length: 0.22, chamferRadius: 0.01)
        laptop.materials = [metal(NSColor(white: 0.55, alpha: 1), roughness: 0.3)]
        micNode.geometry = laptop
        let micLabel = textNode("calibrated here", size: 8, color: NSColor(white: 0.7, alpha: 0.8), billboard: true)
        micLabel.position = SCNVector3(0, 0.12, 0)
        micNode.addChildNode(micLabel)
        micNode.isHidden = true
        scene.rootNode.addChildNode(micNode)

        // 8D source orb.
        let orb = SCNSphere(radius: 0.06)
        let om = SCNMaterial(); om.lightingModel = .constant
        om.diffuse.contents = Self.goldLight; om.emission.contents = Self.goldLight; om.emission.intensity = 3
        orb.materials = [om]
        orbNode.geometry = orb
        orbNode.isHidden = true
        scene.rootNode.addChildNode(orbNode)
    }

    private func buildListener() {
        listenerNode.name = "listener"
        let head = SCNSphere(radius: 0.13)
        head.materials = [metal(Self.gold, roughness: 0.5)]
        let headNode = SCNNode(geometry: head)
        headNode.name = "listener"
        listenerNode.addChildNode(headNode)
        let shoulders = SCNCapsule(capRadius: 0.11, height: 0.42)
        shoulders.materials = [metal(NSColor(white: 0.12, alpha: 1), roughness: 0.4)]
        let body = SCNNode(geometry: shoulders)
        body.eulerAngles.z = .pi / 2
        body.position = SCNVector3(0, -0.28, 0)
        body.name = "listener"
        listenerNode.addChildNode(body)

        let stem = SCNCylinder(radius: 0.012, height: 1)
        stem.materials = [glow(Self.gold, 0.6)]
        listenerStem.geometry = stem
        listenerStem.name = "listener"
        listenerNode.addChildNode(listenerStem)

        let ring = SCNTorus(ringRadius: 0.34, pipeRadius: 0.008)
        ring.materials = [glow(Self.gold, 1.2)]
        listenerPulse.geometry = ring
        listenerNode.addChildNode(listenerPulse)

        let label = textNode("YOU", size: 9, color: Self.goldLight, billboard: true)
        label.position = SCNVector3(0, 0.3, 0)
        listenerNode.addChildNode(label)
        scene.rootNode.addChildNode(listenerNode)
    }

    // MARK: Sync with engine

    func sync(engine: SplitEngine, meters: MeterStore) {
        let L = engine.layout.listener
        listenerNode.position = SCNVector3(L.x, L.y, L.z)
        (listenerStem.geometry as? SCNCylinder)?.height = CGFloat(max(L.y - 0.4, 0.01))
        listenerStem.position = SCNVector3(0, -0.4 - CGFloat(max(L.y - 0.4, 0.01)) / 2, 0)
        listenerPulse.position = SCNVector3(0, -CGFloat(L.y) + 0.005, 0)
        let pulse = CGFloat(min(max((20 * log10(max(Double(meters.input), 1e-6)) + 48) / 48, 0), 1))
        listenerPulse.scale = SCNVector3(1 + pulse * 0.9, 1, 1 + pulse * 0.9)
        listenerPulse.opacity = 0.35 + pulse * 0.65

        if let m = engine.layout.mic, !engine.calibration.isEmpty, m.distance(to: L) > 0.3 {
            micNode.isHidden = false
            micNode.position = SCNVector3(m.x, max(m.y - 0.45, 0.02), m.z)
        } else {
            micNode.isHidden = true
        }

        let enabled = engine.enabledDevices
        let ids = Set(enabled.map(\.uid))
        for (uid, node) in speakerNodes where !ids.contains(uid) {
            node.root.removeFromParentNode(); node.line.removeFromParentNode(); node.distanceLabel.removeFromParentNode()
            speakerNodes[uid] = nil
        }
        for device in enabled {
            let node = speakerNodes[device.uid] ?? {
                let n = SpeakerNode3D(device: device, gold: Self.gold, goldLight: Self.goldLight, scene: self)
                scene.rootNode.addChildNode(n.root)
                scene.rootNode.addChildNode(n.line)
                scene.rootNode.addChildNode(n.distanceLabel)
                speakerNodes[device.uid] = n
                return n
            }()
            let p = engine.position(device.uid)
            let role = engine.config(device.uid).role
            node.place(at: p, listener: L, role: role, solved: engine.solved[device.uid])
            var g = Double(meters.speakers[device.uid] ?? 0)
            g = min(max((20 * log10(max(g, 1e-6)) + 48) / 48, 0), 1)
            if engine.mix.motion8D, role != .bass, let m = meters.motion[device.uid] { g = min(Double(m) * 0.7, 1) * max(g, 0.3) }
            node.setGlow(meters.measuringUID == device.uid ? 1 : g)
        }

        let showOrb = engine.mix.motion8D && engine.isRunning && !engine.mix.syncTest
        orbNode.isHidden = !showOrb
        if showOrb {
            let a = meters.phase * 2 * Double.pi
            orbNode.position = SCNVector3(L.x + 0.95 * sin(a), L.y, L.z - 0.95 * cos(a))
        }
    }

    // MARK: Hit testing for drags

    enum DragTarget { case listener, speaker(String) }

    func dragTarget(at point: CGPoint) -> (DragTarget, Point3)? {
        let hits = view.hitTest(point, options: [.searchMode: SCNHitTestSearchMode.all.rawValue, .ignoreHiddenNodes: true])
        for hit in hits {
            var n: SCNNode? = hit.node
            while let node = n {
                if node.name == "listener", let e = engine { return (.listener, e.layout.listener) }
                if let name = node.name, name.hasPrefix("spk:"), let e = engine {
                    let uid = String(name.dropFirst(4))
                    return (.speaker(uid), e.position(uid))
                }
                n = node.parent
            }
        }
        return nil
    }

    /// Where the mouse ray meets the horizontal plane at `height`.
    func floorPoint(at point: CGPoint, height: Double) -> Point3? {
        let near = view.unprojectPoint(SCNVector3(point.x, point.y, 0))
        let far = view.unprojectPoint(SCNVector3(point.x, point.y, 1))
        let dy = Double(far.y - near.y)
        guard abs(dy) > 1e-6 else { return nil }
        let t = (height - Double(near.y)) / dy
        guard t > 0 else { return nil }
        return Point3(x: Double(near.x) + t * Double(far.x - near.x), y: height, z: Double(near.z) + t * Double(far.z - near.z))
    }

    private var pending: (DragTarget, Point3)?
    private var lastCommit = Date.distantPast
    private var commitScheduled = false

    /// Drag updates are applied at most ~30 times a second, so the rest of the
    /// window doesn't redraw on every mouse step.
    func move(_ target: DragTarget, to p: Point3) {
        let snapped = Point3(x: (p.x * 20).rounded() / 20, y: (p.y * 20).rounded() / 20, z: (p.z * 20).rounded() / 20)
        pending = (target, snapped)
        let wait = 1.0 / 30 - Date().timeIntervalSince(lastCommit)
        if wait <= 0 { commit() }
        else if !commitScheduled {
            commitScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in self?.commitScheduled = false; self?.commit() }
        }
    }

    func commit() {
        guard let (target, p) = pending, let e = engine else { return }
        pending = nil
        lastCommit = Date()
        switch target {
        case .listener: e.moveListener(to: p)
        case .speaker(let uid): e.moveSpeaker(uid, to: p)
        }
    }

    /// Developer self-check: can the listener and a speaker be grabbed and moved?
    func selfTest() -> String {
        guard let e = engine else { return "no engine" }
        var report: [String] = []
        func probe(_ name: String, _ p: Point3, expect: (DragTarget) -> Bool) {
            let sp = view.projectPoint(SCNVector3(p.x, p.y, p.z))
            let pt = CGPoint(x: sp.x, y: sp.y)
            let hit = dragTarget(at: pt)
            let grabbed = hit.map { expect($0.0) } ?? false
            let back = floorPoint(at: pt, height: p.y)
            let err = back.map { $0.distance(to: p) } ?? -1
            report.append(String(format: "%@ grab=%@ floor-roundtrip=%.3f m", name, grabbed ? "ok" : "MISS", err))
        }
        probe("listener", e.layout.listener) { if case .listener = $0 { return true }; return false }
        if let d = e.enabledDevices.first {
            probe("speaker", e.position(d.uid)) { if case .speaker(let u) = $0 { return u == d.uid }; return false }
        }
        return report.joined(separator: " | ")
    }

    // MARK: Helpers

    func lines(_ points: [SCNVector3], color: NSColor) -> SCNNode {
        let source = SCNGeometrySource(vertices: points)
        let element = SCNGeometryElement(indices: (0..<Int32(points.count)).map { $0 }, primitiveType: .line)
        let g = SCNGeometry(sources: [source], elements: [element])
        let m = SCNMaterial(); m.lightingModel = .constant
        m.diffuse.contents = color; m.emission.contents = color
        g.materials = [m]
        return SCNNode(geometry: g)
    }

    func metal(_ color: NSColor, roughness: CGFloat) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = color
        m.metalness.contents = 0.9
        m.roughness.contents = roughness
        return m
    }

    func glow(_ color: NSColor, _ intensity: CGFloat) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = color
        m.emission.contents = color
        m.emission.intensity = intensity
        return m
    }

    func textNode(_ string: String, size: CGFloat, color: NSColor, billboard: Bool) -> SCNNode {
        let t = SCNText(string: string, extrusionDepth: 0)
        t.font = NSFont.systemFont(ofSize: size, weight: .semibold)
        t.flatness = 0.15
        let m = SCNMaterial(); m.lightingModel = .constant
        m.diffuse.contents = color; m.isDoubleSided = true
        t.materials = [m]
        let node = SCNNode(geometry: t)
        let (minB, maxB) = t.boundingBox
        node.pivot = SCNMatrix4MakeTranslation((minB.x + maxB.x) / 2, minB.y, 0)
        node.scale = SCNVector3(0.012, 0.012, 0.012)
        if billboard { node.constraints = [SCNBillboardConstraint()] }
        return node
    }
}

/// One speaker in the 3D room: cabinet, glowing gold driver ring, stand,
/// name, and a line to the listener with distance and delay.
final class SpeakerNode3D {
    let root = SCNNode()
    let line = SCNNode()
    let distanceLabel = SCNNode()
    private let cabinet = SCNNode()
    private let stand = SCNNode()
    private let ringMaterial: SCNMaterial
    private let lineMaterial: SCNMaterial
    private let roleLabel: SCNNode
    private var labelText = ""
    private var roleShown: SpeakerRole?
    private weak var scene: Stage3DScene?

    init(device: OutputDevice, gold: NSColor, goldLight: NSColor, scene: Stage3DScene) {
        self.scene = scene
        root.name = "spk:\(device.uid)"
        let box = SCNBox(width: 0.24, height: 0.34, length: 0.22, chamferRadius: 0.035)
        box.materials = [scene.metal(NSColor(white: 0.09, alpha: 1), roughness: 0.3)]
        cabinet.geometry = box
        cabinet.name = root.name
        root.addChildNode(cabinet)

        ringMaterial = scene.glow(gold, 0.4)
        let ring = SCNTorus(ringRadius: 0.07, pipeRadius: 0.012)
        ring.materials = [ringMaterial]
        let ringNode = SCNNode(geometry: ring)
        ringNode.eulerAngles.x = .pi / 2
        ringNode.position = SCNVector3(0, -0.02, 0.112)
        ringNode.name = root.name
        cabinet.addChildNode(ringNode)
        let tweeter = SCNSphere(radius: 0.022)
        tweeter.materials = [ringMaterial]
        let tw = SCNNode(geometry: tweeter); tw.position = SCNVector3(0, 0.1, 0.105); tw.name = root.name
        cabinet.addChildNode(tw)

        let standGeo = SCNCylinder(radius: 0.01, height: 1)
        standGeo.materials = [scene.glow(gold.withAlphaComponent(0.5), 0.5)]
        stand.geometry = standGeo
        stand.name = root.name
        root.addChildNode(stand)

        let name = scene.textNode(device.name, size: 9, color: NSColor(white: 0.92, alpha: 1), billboard: true)
        name.position = SCNVector3(0, 0.26, 0)
        root.addChildNode(name)
        roleLabel = scene.textNode(" ", size: 7, color: gold, billboard: true)
        roleLabel.position = SCNVector3(0, 0.4, 0)
        root.addChildNode(roleLabel)

        lineMaterial = scene.glow(gold.withAlphaComponent(0.45), 0.5)
        let cyl = SCNCylinder(radius: 0.005, height: 1)
        cyl.materials = [lineMaterial]
        line.geometry = cyl
    }

    func place(at p: Point3, listener L: Point3, role: SpeakerRole, solved: RoomSolver.Result?) {
        root.position = SCNVector3(p.x, p.y, p.z)
        // Face the listener (horizontally).
        root.eulerAngles.y = CGFloat(atan2(L.x - p.x, L.z - p.z))
        let standHeight = max(p.y - 0.17, 0.01)
        (stand.geometry as? SCNCylinder)?.height = CGFloat(standHeight)
        stand.position = SCNVector3(0, -0.17 - CGFloat(standHeight) / 2, 0)

        // Line to the listener's head.
        let a = SCNVector3(p.x, p.y, p.z), b = SCNVector3(L.x, L.y, L.z)
        let d = p.distance(to: L)
        (line.geometry as? SCNCylinder)?.height = CGFloat(d)
        line.position = SCNVector3((a.x + b.x) / 2, (a.y + b.y) / 2, (a.z + b.z) / 2)
        line.look(at: b, up: SCNVector3(0, 1, 0), localFront: SCNVector3(0, 1, 0))

        let text = String(format: "%.2f m · %.1f ms", d, solved?.delayMs ?? 0)
        if text != labelText, let scene {
            labelText = text
            let fresh = scene.textNode(text, size: 8, color: NSColor(red: 0.99, green: 0.89, blue: 0.64, alpha: 0.9), billboard: true)
            distanceLabel.geometry = fresh.geometry
            distanceLabel.pivot = fresh.pivot
            distanceLabel.scale = fresh.scale
            distanceLabel.constraints = fresh.constraints
        }
        distanceLabel.position = SCNVector3((a.x + b.x) / 2, (a.y + b.y) / 2 + 0.06, (a.z + b.z) / 2)

        if role != roleShown, let scene {
            roleShown = role
            let fresh = scene.textNode(role == .full ? " " : (role == .bass ? "BASS" : "TREBLE"), size: 7,
                                       color: NSColor(red: 0.86, green: 0.71, blue: 0.42, alpha: 1), billboard: true)
            roleLabel.geometry = fresh.geometry
            roleLabel.pivot = fresh.pivot
        }
    }

    func setGlow(_ g: Double) {
        ringMaterial.emission.intensity = CGFloat(0.35 + 2.6 * g)
        lineMaterial.emission.intensity = CGFloat(0.3 + 1.2 * g)
    }
}

/// SCNView that turns mouse gestures into drags, orbit and zoom.
final class StageSCNView: SCNView {
    weak var owner: Stage3DScene?
    private enum Mode { case none, orbit, horizontal(Stage3DScene.DragTarget, Point3), vertical(Stage3DScene.DragTarget, Point3, CGFloat) }
    private var mode = Mode.none
    private var last = CGPoint.zero

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        last = p
        if let (target, pos) = owner?.dragTarget(at: p) {
            mode = event.modifierFlags.contains(.option) ? .vertical(target, pos, p.y) : .horizontal(target, pos)
            NSCursor.closedHand.push()
        } else {
            mode = .orbit
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        defer { last = p }
        guard let owner else { return }
        switch mode {
        case .orbit:
            owner.orbit(dx: p.x - last.x, dy: p.y - last.y)
        case .horizontal(let target, let start):
            if let hit = owner.floorPoint(at: p, height: start.y) { owner.move(target, to: Point3(x: hit.x, y: start.y, z: hit.z)) }
        case .vertical(let target, let start, let y0):
            owner.move(target, to: Point3(x: start.x, y: start.y + Double(p.y - y0) * 0.008, z: start.z))
        case .none:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        if case .orbit = mode {} else if case .none = mode {} else { NSCursor.pop(); owner?.commit() }
        mode = .none
    }

    override func scrollWheel(with event: NSEvent) {
        owner?.zoom(event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.5 : 3))
    }

    override func magnify(with event: NSEvent) {
        owner?.zoom(event.magnification * 40)
    }
}
