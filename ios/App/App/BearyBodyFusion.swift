import UIKit

/// One controller per body text view. All edits, including undo and redo, belong to UIKit.
@MainActor final class BearyBodyFusion: NSObject {
    typealias Run = BearyFusionRun
    private weak var view: UITextView?
    private weak var layout: BearyFusionLayout?
    var permitted: () -> Bool = { true }
    var didReflow: () -> Void = {}
    private var pending: Task<Void, Never>?
    private var editGroups: [Run]?
    private var generation = 0
    private var expectedCaret: Int?
    private var font = BearyDynamicType.diaryBodyFont()
    private var active: Run?
    private var savedCell: NSTextAttachment?
    private var link: CADisplayLink?
    private var previous = 1
    private var began: CFTimeInterval = 0
    private var second: KeepsakeLayers?
    private var snow: SnowLayers?
    private var pizza: PizzaLayers?
    private var root: CALayer? { second?.root ?? snow?.root ?? pizza?.root }
    private var dark: Bool { view?.traitCollection.userInterfaceStyle == .dark }
    private var canRun: Bool {
        guard let view, view.isEditable, view.window != nil, view.isFirstResponder,
              view.markedTextRange == nil, view.selectedRange.length == 0,
              view.selectedRange.location == expectedCaret,
              UIApplication.shared.applicationState == .active else { return false }
        return permitted()
    }

    init(view: UITextView) {
        self.view = view
        layout = view.layoutManager as? BearyFusionLayout
        super.init()
        for name in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification,
                     UIAccessibility.reduceMotionStatusDidChangeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(cancelFromNotification(_:)), name: name, object: nil)
        }
    }

    @objc nonisolated func cancelFromNotification(_ notification: Notification) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { cancel() }
        } else {
            DispatchQueue.main.async { [weak self] in self?.cancel() }
        }
    }

    /// During storage processing do not reenter layout. The delegate's didChange normally
    /// consumes this edit synchronously. A programmatic edit may have no such callback.
    func edited(range: NSRange, delta: Int) {
        guard let layout else { return }
        editGroups = Run.afterEdit(editGroups ?? layout.runs, range: range, delta: delta)
        generation &+= 1
        let ticket = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == ticket, self.editGroups != nil else { return }
            guard let view = self.view, view.markedTextRange == nil else { return }
            self.restore(font: self.font)
        }
    }

    func restore(font: UIFont) {
        cancel()
        editGroups = nil
        self.font = font
        guard let view, view.markedTextRange == nil else { return }
        let units = Run.units(view.textStorage.string)
        layout?.display(Run.resolved(units), font: font, dark: dark)
    }

    func restyle(font: UIFont) {
        if active != nil { cancel() }
        self.font = font
        guard let layout, let view, view.markedTextRange == nil else { return }
        layout.display(layout.runs, font: font, dark: dark)
    }

    func changed(font: UIFont, composing: Bool) {
        cancel()
        self.font = font
        guard let view, let layout else { return }
        if composing {
            editGroups = nil
            layout.display([], font: font, dark: dark)
            return
        }
        if let marked = view.markedTextRange {
            let start = view.offset(from: view.beginningOfDocument, to: marked.start)
            let span = NSRange(location: start, length: view.offset(from: marked.start, to: marked.end))
            // Preserve unaffected groups while leaving the entire marked span to the IME.
            let retained = Run.validated((editGroups ?? layout.runs).filter { $0.count > 1 }.map(\.range),
                                         in: view.textStorage.string)
            editGroups = nil
            layout.display(retained.filter { NSIntersectionRange(span, $0.range).length == 0 },
                           font: font, dark: dark)
            return
        }
        if view.undoManager?.isUndoing == true || view.undoManager?.isRedoing == true {
            restore(font: font)
            return
        }
        let text = view.textStorage.string
        let groups = Run.validated((editGroups ?? layout.runs).filter { $0.count > 1 }.map(\.range), in: text)
        editGroups = nil
        let units = Run.units(text, preserving: groups)
        layout.display(units, font: font, dark: dark)
        let caret = view.selectedRange.location
        guard view.selectedRange.length == 0, units.contains(where: {
            $0.count == 1 && NSMaxRange($0.range) == caret
        }) else { return }
        expectedCaret = caret
        let ticket = generation
        pending = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 420_000_000) } catch { return }
            guard let self, self.generation == ticket, self.canRun else { return }
            self.settle(before: caret)
        }
    }

    func selectionChanged() {
        guard let view, let layout, editGroups == nil, view.markedTextRange == nil else { return }
        let selection = view.selectedRange
        if expectedCaret != nil && (selection.length != 0 || selection.location != expectedCaret) { cancel() }
        let expanded = Run.expanded(selection, in: layout.runs)
        if expanded != selection { view.selectedRange = expanded }
    }

    func deletion(at caret: Int) -> NSRange? {
        guard permitted(), editGroups == nil, let view, view.isEditable, view.markedTextRange == nil,
              let run = layout?.runs.last(where: { $0.count > 1 && NSMaxRange($0.range) == caret }),
              NSMaxRange(run.range) <= view.textStorage.length else { return nil }
        return run.range
    }

    private static let pasteType = "com.beary.body-fusion.v1"

    func copySelection(to pasteboard: UIPasteboard? = nil) -> Bool {
        guard let view, let layout, view.markedTextRange == nil else { return false }
        let range = view.selectedRange
        guard range.length > 0, range.location != NSNotFound, NSMaxRange(range) <= view.textStorage.length,
              layout.runs.contains(where: { NSIntersectionRange(range, $0.range).length > 0 }) else { return false }
        let plain = (view.textStorage.string as NSString).substring(with: range)
        // Keep the existing rich pasteboard path for real mood and GIF attachments.
        var hasAttachment = false
        view.textStorage.enumerateAttribute(.attachment, in: range) { value, _, stop in
            if value != nil {
                hasAttachment = true
                stop.pointee = true
            }
        }
        guard !hasAttachment else { return false }
        let offsets = layout.runs.compactMap { run -> [Int]? in
            guard run.count > 1, NSIntersectionRange(run.range, range) == run.range else { return nil }
            return [run.range.location - range.location, run.range.length]
        }
        guard let data = try? JSONEncoder().encode(offsets) else { return false }
        let board = pasteboard ?? UIPasteboard.general
        board.items = [["public.utf8-plain-text": plain, Self.pasteType: data]]
        return true
    }

    func pasteSelection(from pasteboard: UIPasteboard? = nil) -> Bool {
        let board = pasteboard ?? UIPasteboard.general
        guard let view, let layout, view.isEditable, view.markedTextRange == nil, permitted(),
              board.numberOfItems == 1, board.types.contains(Self.pasteType), !board.hasImages,
              let data = board.data(forPasteboardType: Self.pasteType), data.count <= 262144,
              let plain = board.string, !plain.isEmpty,
              let offsets = try? JSONDecoder().decode([[Int]].self, from: data) else { return false }
        let ranges = offsets.compactMap { $0.count == 2 ? NSRange(location: $0[0], length: $0[1]) : nil }
        let copied = Run.validated(ranges, in: plain)
        guard copied.count == offsets.count else { return false }
        let start = view.selectedRange.location
        guard start != NSNotFound else { return false }
        view.insertText(plain)
        let inserted = NSRange(location: start, length: plain.utf16.count)
        let text = view.textStorage.string
        guard NSMaxRange(inserted) <= view.textStorage.length,
              (text as NSString).substring(with: inserted).utf16.elementsEqual(plain.utf16) else { return true }
        cancel()
        let existing = (editGroups ?? layout.runs).filter {
            $0.count > 1 && NSIntersectionRange($0.range, inserted).length == 0
        }.map(\.range)
        editGroups = nil
        let shifted = copied.map { NSRange(location: start + $0.range.location, length: $0.range.length) }
        let groups = Run.validated((existing + shifted).sorted { $0.location < $1.location }, in: text)
        layout.display(Run.units(text, preserving: groups), font: font, dark: dark)
        didReflow()
        return true
    }

    private func settle(before caret: Int) {
        guard let layout, let view else { return }
        // Motion may have finished loading during the idle interval. Re-read
        // the current storage only after the session and edit ticket checks.
        let old = Run.units(view.textStorage.string, preserving: layout.runs.filter { $0.count > 1 })
        let result = Run.settled(old, before: caret)
        guard old != result else { return }
        let prior = Dictionary(uniqueKeysWithValues: old.map { ($0.range.location, $0) })
        let merged = result.filter { $0.count > 1 && prior[$0.range.location] != $0 }
        var animated: Run?
        if merged.count == 1, let run = merged.first, NSMaxRange(run.range) == caret,
           !UIAccessibility.isReduceMotionEnabled {
            layout.ensureLayout(forCharacterRange: run.range)
            let glyphs = layout.glyphRange(forCharacterRange: run.range, actualCharacterRange: nil)
            if glyphs.length > 0 {
                var line = NSRange()
                _ = layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: &line)
                if NSMaxRange(glyphs) <= NSMaxRange(line) { animated = run }
            }
        }
        layout.display(result, font: font, dark: dark)
        guard let run = animated, layout.runs.contains(run), let art = layout.art, let cell = layout.cell(at: run.range.location)
        else { didReflow(); return }
        previous = prior[run.range.location]?.count ?? 1
        if let code = run.pair {
            second = art.pairLayers(code)
        } else if let k = run.kind.secondIndex {
            second = art.makeSecond(k, from: previous, to: run.count)
        } else if run.kind == .snow {
            snow = art.makeSnow(count: run.count)
        } else if run.kind == .pizza {
            pizza = PizzaLayers(count: run.count)
        }
        if let root { view.layer.addSublayer(root) }
        else if run.kind != .rose && run.kind != .heart { didReflow(); return }
        active = run
        savedCell = cell
        // Reserve the original slots once. Only the artwork moves until
        // completion, when the final single slot replaces this footprint.
        layout.reserveSlots(for: run, previous: previous, cell: cell)
        began = CACurrentMediaTime()
        let driver = CADisplayLink(target: self, selector: #selector(step))
        link = driver
        driver.add(to: .main, forMode: .common)
        step()
        if active != nil { didReflow() }
    }

    @objc private func step() {
        guard canRun, editGroups == nil, !UIAccessibility.isReduceMotionEnabled,
              let view, let run = active, let layout, let art = layout.art,
              let frame = layout.cell(at: run.range.location), frame !== savedCell else { cancel(); return }
        let t = CGFloat((CACurrentMediaTime() - began) / run.duration)
        guard t < 1 else { cancel(); return }
        let index = run.range.location
        if let second {
            _ = art.updateSecond(second, t: t)
        } else if let snow {
            _ = art.updateSnow(snow, from: previous, to: run.count, t: t)
        } else if let pizza {
            _ = art.updatePizza(pizza, from: previous, to: run.count, t: t)
        } else {
            frame.image = art.image(run.kind, from: previous, to: run.count, progress: t, inline: true)
            guard frame.image?.cgImage != nil else { cancel(); return }
        }
        layout.invalidateDisplay(forCharacterRange: run.range)
        if let root {
            let glyph = layout.glyphIndexForCharacter(at: index)
            let inset = view.textContainerInset
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            root.position = layout.origin(at: glyph, item: frame, offset: CGPoint(x: inset.left, y: inset.top))
            CATransaction.commit()
        }
    }

    @objc func cancel() {
        pending?.cancel()
        pending = nil
        expectedCaret = nil
        link?.invalidate()
        link = nil
        root?.removeFromSuperlayer()
        second = nil
        snow = nil
        pizza = nil
        if let active, let savedCell {
            self.active = nil
            self.savedCell = nil
            layout?.setCell(savedCell, at: active.range.location)
            if editGroups == nil { didReflow() }
        }
    }
}
