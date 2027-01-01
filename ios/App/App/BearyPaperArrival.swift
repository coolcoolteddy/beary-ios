import UIKit

@MainActor final class PaperArrival {
    private unowned let tableView: UITableView
    init(_ table: UITableView) { tableView = table }
    private let arrivalKey = "beary.paper.arrival"
    private var waiting = Set<ObjectIdentifier>()
    private var rushing = false
    private var previousY: CGFloat = 0
    private var lastTick: CFTimeInterval = 0

    private var enabled: Bool {
        tableView.window != nil && !BearyBatchSelectController.isAnyActive &&
        !UIAccessibility.isReduceMotionEnabled && !UIAccessibility.isVoiceOverRunning
    }

    private func visibleEdges() -> (top: CGFloat, bottom: CGFloat) {
        (tableView.bounds.minY + tableView.adjustedContentInset.top,
         tableView.bounds.maxY - BearyPhoneDock.button - BearySpace.xxxl)
    }

    private func reveal(_ cell: UITableViewCell, top: CGFloat, bottom: CGFloat) -> CGFloat {
        max(0, min(bottom, cell.frame.maxY) - max(top, cell.frame.minY))
    }

    private func threshold(_ cell: UITableViewCell) -> CGFloat {
        min(72, cell.bounds.height * 0.15)
    }

    // willDisplay alone misses papers just peeking out of the viewport before
    // the user's finger moves. Seed only those edge papers, once per gesture.
    func beginDrag() {
        endDrag()
        guard enabled else { return }
        previousY = tableView.contentOffset.y
        lastTick = CACurrentMediaTime()
        let edges = visibleEdges()
        for case let cell as BearyTimelineCell in tableView.visibleCells
        where !cell.isHidden && cell.layer.animation(forKey: arrivalKey) == nil {
            guard cell.frame.minY < edges.top || cell.frame.maxY > edges.bottom,
                  reveal(cell, top: edges.top, bottom: edges.bottom) < threshold(cell) else { continue }
            waiting.insert(ObjectIdentifier(cell))
        }
    }

    // Completed in-flight rises are allowed to settle at their model position;
    // only pending arrivals are discarded on lift or the end of deceleration.
    func endDrag() {
        waiting.removeAll()
        lastTick = 0
        rushing = false
    }

    func stop() {
        endDrag()
        for cell in tableView.visibleCells {
            (cell as? BearyTimelineCell)?.releasePaper()
            cell.layer.removeAnimation(forKey: arrivalKey)
        }
    }

    func begin(_ cell: UITableViewCell) {
        cell.layer.removeAnimation(forKey: arrivalKey)
        guard enabled, cell is BearyTimelineCell,
              tableView.isDragging || tableView.isDecelerating else { return }
        if lastTick == 0 { previousY = tableView.contentOffset.y; lastTick = CACurrentMediaTime() }
        waiting.insert(ObjectIdentifier(cell))
    }

    func end(_ cell: UITableViewCell) {
        (cell as? BearyTimelineCell)?.releasePaper()
        waiting.remove(ObjectIdentifier(cell))
        cell.layer.removeAnimation(forKey: arrivalKey)
    }

    func scroll(_ scrollView: UIScrollView) {
        guard enabled, scrollView.isDragging || scrollView.isDecelerating else {
            endDrag()
            return
        }
        let now = CACurrentMediaTime()
        let y = scrollView.contentOffset.y
        let delta = y - previousY
        let elapsed = now - lastTick
        previousY = y
        lastTick = now
        guard delta != 0 else { return }
        let panSpeed = scrollView.isDragging ? abs(scrollView.panGestureRecognizer.velocity(in: scrollView).y) : 0
        let speed = max(panSpeed, abs(delta) / CGFloat(max(0.008, elapsed)))
        rushing = speed > (rushing ? 620 : 1050)
        // Do not queue a missed animation during a fast swipe and replay it
        // after deceleration slows. Future newly visible papers can enter normally.
        if rushing || elapsed >= 0.15 { waiting.removeAll(); return }
        guard !waiting.isEmpty else { return }
        let edges = visibleEdges()
        var batch = 0
        for cell in tableView.visibleCells where waiting.contains(ObjectIdentifier(cell)) {
            guard reveal(cell, top: edges.top, bottom: edges.bottom) >= threshold(cell) else { continue }
            waiting.remove(ObjectIdentifier(cell))
            guard !cell.isHidden, cell.layer.animation(forKey: arrivalKey) == nil else { continue }
            let rise = CABasicAnimation(keyPath: "transform.translation.y")
            rise.isAdditive = true
            rise.fromValue = delta > 0 ? 22 : -22
            rise.toValue = 0
            rise.duration = 0.34
            rise.timingFunction = CAMediaTimingFunction(controlPoints: 0.18, 0.72, 0.22, 1)
            rise.beginTime = cell.layer.convertTime(now, from: nil) + Double(min(batch, 2)) * 0.038
            rise.fillMode = .backwards
            cell.layer.add(rise, forKey: arrivalKey)
            #if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-BearyArrivalProbe") {
                NSLog("[PaperArrival] direction=%d", delta > 0 ? 1 : -1)
            }
            #endif
            batch += 1
        }
    }
}
