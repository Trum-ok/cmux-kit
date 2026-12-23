import AppKit
import SwiftUI

let bundle = "com.cmuxterm.app.nightly"
let cli = "/Applications/cmux NIGHTLY.app/Contents/Resources/bin/cmux"
typealias JSON = [String: Any]

func run(_ args: [String]) -> JSON? {
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: cli)
    p.arguments = args + ["--json"]
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return nil }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard p.terminationStatus == 0 else { return nil }
    return try? JSONSerialization.jsonObject(with: data) as? JSON
}

struct Project: Decodable {
    let key, name, path, repo: String
    let pinned: Bool
    let count, limit: Int
    var label: String { (path as NSString).abbreviatingWithTildeInPath }
}

func projects(_ action: String, key: String? = nil) -> [Project] {
    var args = ["macmeters","project-card","--action",action]
    if let key { args += ["--key",key] }
    guard let value = run(args)?["value"] as? JSON, let raw = value["projects"] as? String else { return [] }
    return (try? JSONDecoder().decode([Project].self, from: Data(raw.utf8))) ?? []
}

struct Card: View {
    let project: Project
    let perform: (String) -> Void
    @State var settings = false
    @State var hover = ""
    func line(_ symbol: String, _ label: String) -> some View {
        HStack(spacing: 9) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 16)
            Text(label).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
        }.frame(height: 26).padding(.horizontal, 7)
    }
    func control<V: View>(_ id: String, action: @escaping () -> Void, @ViewBuilder content: () -> V) -> some View {
        Button(action: action) {
            content().contentShape(Rectangle())
                .background(RoundedRectangle(cornerRadius: 6).fill(.white.opacity(hover == id ? 0.095 : 0)))
        }.buttonStyle(.plain).onHover { inside in
            if inside { hover = id } else if hover == id { hover = "" }
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "folder").foregroundStyle(.blue).frame(width: 16)
                Text(project.name).font(.system(size: 14, weight: .medium)).lineLimit(1)
                Spacer()
                control("pin", action: {perform(project.pinned ? "unpin" : "pin")}) {
                    Image(systemName: project.pinned ? "pin.fill" : "pin")
                        .foregroundStyle(project.pinned ? Color.blue : Color.secondary).frame(width: 26,height: 26)
                }.help(project.pinned ? "Unpin" : "Pin")
            }.padding(.leading,7).frame(height: 30)
            if settings {
                Divider().padding(.vertical,4)
                if project.count > 5 {
                    control("limit", action: {perform(project.limit >= project.count ? "five" : "all")}) {
                        line("list.bullet",project.limit >= project.count ? "Show first 5 chats" : "Show all chats")
                    }
                } else {
                    line("bubble.left","All chats visible")
                }
                control("back", action: {settings = false}) { line("chevron.left","Back to project") }
            } else {
                line("bubble.left","\(project.count) " + (project.count == 1 ? "chat" : "chats"))
                Divider().padding(.vertical,2.5)
                if !project.repo.isEmpty { line("folder.badge.gearshape",project.repo) }
                line("folder",project.label).help(project.label)
                Divider().padding(.vertical,2.5)
                control("settings", action: {settings = true}) { line("gearshape","Project settings") }
            }
        }.padding(7).font(.system(size:13)).frame(width:336,height:project.repo.isEmpty ? 132 : 160, alignment:.top)
            .background(Color(white:0.176)).clipShape(RoundedRectangle(cornerRadius:13))
            .overlay(RoundedRectangle(cornerRadius:13).strokeBorder(.white.opacity(0.10)))
            .environment(\.colorScheme,.dark)
    }
}

struct Anchor {
    let name: String
    let frame: CGRect
}

func rect(_ element: JSON) -> CGRect? {
    guard let f = element["frame"] as? [String:Double],let x=f["x"],let y=f["y"],
          let w=f["width"],let h=f["height"] else { return nil }
    return CGRect(x:x,y:y,width:w,height:h)
}

// The accessibility tree uses screenshot pixels, while AppKit uses points from the bottom left.
func anchors(_ window: CGWindowID, _ frame: CGRect) -> [Anchor] {
    let args = "{\"window_id\":\"\(window)\",\"format\":\"json\"}"
    guard let tree = run(["computer-use","call","get_ui_tree","--args",args]),
          let root = tree["root"] as? JSON,let bounds = rect(root),bounds.width > 0,bounds.height > 0,
          let children = root["children"] as? [JSON] else { return [] }
    let sx = frame.width/bounds.width, sy = frame.height/bounds.height
    var result = [Anchor]()
    for area in children where area["role"] as? String == "scroll_area" {
        guard let clip = rect(area),clip.minX < 2,let rows = area["children"] as? [JSON] else { continue }
        for row in rows where row["role"] as? String == "button" {
            guard let name = row["name"] as? String,let r = rect(row),
                  let icons = row["children"] as? [JSON],icons.first?["role"] as? String == "image",
                  !r.intersection(clip).isEmpty else { continue }
            let visible = r.intersection(clip)
            result.append(Anchor(name:name,frame:CGRect(x:frame.minX + visible.minX*sx,
                y:frame.maxY - visible.maxY*sy,width:visible.width*sx,height:visible.height*sy)))
        }
    }
    return result
}

func windowAt(_ point: CGPoint) -> (CGWindowID, CGRect)? {
    guard let app = NSWorkspace.shared.frontmostApplication,app.bundleIdentifier == bundle,
          let top = NSScreen.screens.first?.frame.maxY,
          let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],0) as? [JSON] else {return nil}
    for w in windows where w[kCGWindowLayer as String] as? Int == 0 {
        guard let b = w[kCGWindowBounds as String] as? JSON,
              var f = CGRect(dictionaryRepresentation:b as CFDictionary) else {continue}
        f.origin.y = top - f.maxY
        guard f.contains(point) else {continue}
        guard w[kCGWindowOwnerPID as String] as? Int32 == app.processIdentifier,
              let id = w[kCGWindowNumber as String] as? CGWindowID else {return nil}
        return (id,f)
    }
    return nil
}

final class Preview {
    let panel = NSPanel(contentRect:.zero,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
    let worker = DispatchQueue(label:"project-card")
    var row: CGRect?
    var last: CGPoint?
    var next = Date()
    var leave: Date?
    var busy = false
    var timer: Timer?
    var simulatedPoint: CGPoint?
    var point: CGPoint { simulatedPoint ?? NSEvent.mouseLocation }
    // Keep only the current window's project rows, never the full tree.
    struct Snapshot {
        let id: CGWindowID
        let frame: CGRect
        let rows: [Anchor]
        let models: [Project]
        let started: TimeInterval
    }
    var cache: Snapshot?

    init() {
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.transient,.ignoresCycle]
        panel.isReleasedWhenClosed = false
    }

    func show(_ project: Project, at anchor: CGRect) {
        guard let screen = NSScreen.screens.first(where:{$0.frame.contains(CGPoint(x:anchor.midX,y:anchor.midY))}) else {return}
        let safe = screen.visibleFrame.insetBy(dx:6,dy:6)
        let height: CGFloat = project.repo.isEmpty ? 132 : 160
        let x = min(safe.maxX-336,max(safe.minX,anchor.maxX-2))
        let y = min(safe.maxY-height,max(safe.minY,anchor.midY+21-height))
        let view = Card(project:project) { [weak self] action in
            guard let self else {return}
            self.cache = nil
            self.close()
            self.worker.async { _ = projects(action,key:project.key) }
        }
        panel.contentView = NSHostingView(rootView:view)
        panel.setFrame(CGRect(x:x,y:y,width:336,height:height),display:true)
        panel.orderFrontRegardless()
        row = anchor
        leave = nil
    }

    func close() {
        panel.orderOut(nil)
        row = nil
        leave = nil
        next = .distantFuture
    }

    func tick() {
        let p = point, now = Date()
        let scrolling = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .scrollWheel) < 0.12
        let pressed = NSEvent.pressedMouseButtons != 0
        if scrolling || pressed {
            cache = nil
            if scrolling || !panel.frame.contains(p) {
                if row != nil { close() }
                next = .distantFuture
                last = nil
            }
            return
        }
        if let row {
            guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundle else {
                close()
                return
            }
            if panel.frame.insetBy(dx:-3,dy:-3).contains(p) || row.contains(p) {
                leave = nil
                return
            }
            if leave == nil { leave = now }
            guard now.timeIntervalSince(leave!) >= 0.12 else { return }
            close()
        }
        if last.map({ abs(p.x-$0.x)+abs(p.y-$0.y) > 4 }) ?? true {
            last = p
            next = now.addingTimeInterval(0.075)
            return
        }
        guard !busy, now >= next else { return }
        next = .distantFuture
        guard let (id,f) = windowAt(p), p.x-f.minX < 480 else { return }
        if let cache, cache.id == id, cache.frame == f,
           ProcessInfo.processInfo.systemUptime - cache.started < 30, unchanged(since:cache.started) {
            // A miss also counts: hovering a chat must not re-read the UI tree.
            present(cache, at:p)
            return
        }

        busy = true
        let started = ProcessInfo.processInfo.systemUptime
        worker.async {
            let rows = anchors(id,f)
            let models = rows.isEmpty ? [] : projects("show")
            DispatchQueue.main.async {
                self.busy = false
                guard !models.isEmpty, self.unchanged(since:started),
                      let (current,frame) = windowAt(self.point),current == id,frame == f else { return }
                let snapshot = Snapshot(id:id,frame:f,rows:rows,models:models,started:started)
                self.cache = snapshot
                if self.next == .distantFuture && self.last != nil && abs(p.x-self.point.x)+abs(p.y-self.point.y) <= 4 {
                    self.present(snapshot,at:self.point)
                }
            }
        }
    }

    // Discard a slow tree read if the layout may have changed while it ran.
    func unchanged(since start: TimeInterval) -> Bool {
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        return [CGEventType.scrollWheel,.leftMouseDown,.rightMouseDown].allSatisfy {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState,eventType:$0) > elapsed
        }
    }

    func present(_ snapshot: Snapshot, at p: CGPoint) {
        guard let hit = snapshot.rows.first(where:{$0.frame.contains(p)}) else { return }
        let matches = snapshot.models.filter{$0.name == hit.name}
        if matches.count == 1 { show(matches[0],at:hit.frame) }
    }

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval:0.04,repeats:true) { [weak self] _ in self?.tick() }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let preview = Preview()
if CommandLine.arguments.contains("--demo") {
    guard let list = run(["computer-use","call","list_windows","--args","{\"app_id\":\"\(bundle)\"}"])?["windows"] as? [JSON],
          let w = list.first(where:{$0["on_screen"] as? Bool == true}),
          let id = UInt32(w["window_id"] as? String ?? ""),var frame = rect(w) else {fatalError("Window unavailable")}
    frame.origin.y = NSScreen.screens[0].frame.maxY - frame.maxY
    let rows = anchors(id,frame)
    let models = projects("show")
    guard let project = models.first(where: { item in rows.contains(where:{$0.name == item.name}) && !item.pinned }),
          let hit = rows.first(where:{$0.name == project.name}) else {fatalError("No project row")}
    preview.simulatedPoint = CGPoint(x:hit.frame.midX,y:hit.frame.midY)
    preview.start()
    DispatchQueue.main.asyncAfter(deadline:.now()+3) {
        guard preview.panel.isVisible else { print("Hover failed"); exit(1) }
        print("Hover passed")
        preview.simulatedPoint = CGPoint(x:preview.panel.frame.midX,y:preview.panel.frame.midY)
    }
    DispatchQueue.main.asyncAfter(deadline:.now()+9) {
        guard preview.panel.isVisible else { print("Crossing failed"); exit(1) }
        print("Crossing passed")
        preview.simulatedPoint = CGPoint(x:frame.midX,y:frame.midY)
    }
    DispatchQueue.main.asyncAfter(deadline:.now()+11) {
        guard !preview.panel.isVisible else { print("Dismiss failed"); exit(1) }
        print("Dismiss passed")
    }
    DispatchQueue.main.asyncAfter(deadline:.now()+12){app.terminate(nil)}
} else {
    preview.start()
}
app.run()
