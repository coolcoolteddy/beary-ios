import UIKit

/// Decorations belong to the sheet, never to the media stack or a separate tap target.
@MainActor
final class PaperMarks {
    static let inset: CGFloat = 18
    private let pin = UIImageView(image: UIImage(named: "PaperInkPin"))
    private let shadow = UIImageView(image: UIImage(named: "PaperInkShadow"))
    private let bookmark = BearyBookmarkMarkerView(frame: .zero)
    private var edges: [NSLayoutConstraint] = []
    private var owner: BearyBookmarkProjection.Owner?

    init(page: UIView) {
        for image in [pin, shadow] {
            image.translatesAutoresizingMaskIntoConstraints = false
            page.insertSubview(image, at: 0)
            edges.append(image.trailingAnchor.constraint(equalTo: page.trailingAnchor))
            NSLayoutConstraint.activate([
                image.widthAnchor.constraint(equalToConstant: 29.44),
                image.heightAnchor.constraint(equalTo: image.widthAnchor),
                image.topAnchor.constraint(equalTo: page.topAnchor, constant: -5)
            ])
        }
        // Clip only the ribbon at the rotated paper edge. The pin must still overhang.
        let edge = UIView()
        edge.isUserInteractionEnabled = false
        edge.translatesAutoresizingMaskIntoConstraints = false
        edge.clipsToBounds = true
        page.addSubview(edge)
        edge.addSubview(bookmark)
        edges.append(edge.trailingAnchor.constraint(equalTo: page.trailingAnchor))
        NSLayoutConstraint.activate([
            edge.topAnchor.constraint(equalTo: page.topAnchor),
            edge.widthAnchor.constraint(equalTo: bookmark.widthAnchor),
            edge.heightAnchor.constraint(equalTo: bookmark.heightAnchor),
            bookmark.centerXAnchor.constraint(equalTo: edge.centerXAnchor),
            bookmark.centerYAnchor.constraint(equalTo: edge.centerYAnchor, constant: -2)
        ])
        // Carry the transparent padding and rounded cap behind the top of the sheet.
        bookmark.transform = CGAffineTransform(scaleX: 1, y: 17.0 / 13.0)
        NSLayoutConstraint.activate(edges)
        reset()
    }

    func bind(_ entry: Entry, today: Bool, projection: BearyBookmarkProjection, label: String?) {
        reset()
        guard let id = entry.id, !id.isEmpty, projection.owner == BearyBookmarkStore.currentOwner() else { return }
        owner = projection.owner
        edges[0].constant = today ? -26 : -50
        edges[1].constant = edges[0].constant
        edges[2].constant = today ? -13 : -33
        bookmark.bind(entryId: id, projection: projection)
        boundPinned = entry.isPinned
        pin.isHidden = !entry.isPinned
        shadow.isHidden = pin.isHidden
        pin.isAccessibilityElement = entry.isPinned
        pin.accessibilityLabel = entry.isPinned ? label : nil
    }

    func refresh(_ projection: BearyBookmarkProjection) {
        guard owner == projection.owner else { reset(); return }
        bookmark.refresh(projection)
    }

    private var boundPinned = false
    private var motionID = 0

    func stopMotion() {
        motionID += 1
        for image in [pin, shadow] {
            image.layer.removeAnimation(forKey: "paperLand")
            image.isHidden = !boundPinned
        }
    }

    func reset() {
        motionID += 1
        boundPinned = false
        owner = nil
        bookmark.clearBinding()
        for image in [pin, shadow] {
            image.layer.removeAnimation(forKey: "paperLand")
            image.isHidden = true
        }
        pin.isAccessibilityElement = false
        pin.accessibilityLabel = nil
    }

    func land(pinned: Bool) {
        guard owner == BearyBookmarkStore.currentOwner(), boundPinned == pinned else { return }
        stopMotion()
        let token = motionID
        CATransaction.begin()
        if !pinned {
            CATransaction.setCompletionBlock { [weak self] in
                DispatchQueue.main.async {
                    guard let self, self.motionID == token else { return }
                    self.stopMotion()
                }
            }
        }
        for image in [pin, shadow] {
            let move = CABasicAnimation(keyPath: "transform")
            let offset = image === pin ? CGPoint(x: 5, y: -8) : CGPoint(x: 4, y: 1)
            image.isHidden = false
            let lifted = CATransform3DMakeTranslation(offset.x, offset.y, 0)
            move.fromValue = NSValue(caTransform3D: pinned ? lifted : CATransform3DIdentity)
            move.toValue = NSValue(caTransform3D: pinned ? CATransform3DIdentity : lifted)
            if !pinned {
                move.fillMode = .forwards
                move.isRemovedOnCompletion = false
            }
            move.duration = 0.2
            move.timingFunction = CAMediaTimingFunction(name: .easeOut)
            image.layer.add(move, forKey: "paperLand")
        }
        CATransaction.commit()
    }
}


@MainActor
enum BearyPaperFace {
    static func style(_ sheet: UIView, id: String?) {
        let variant = (id ?? "").utf8.reduce(0) { ($0 * 31 + Int($1)) % 3 }
        sheet.layer.cornerRadius = CGFloat(4 + variant * 2)
        sheet.layer.maskedCorners = variant == 0 ? [.layerMinXMinYCorner, .layerMaxXMaxYCorner] :
            [.layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        sheet.transform = CGAffineTransform(rotationAngle: CGFloat(variant - 1) * 0.004)
    }

    @discardableResult
    static func install(in host: UIView, id: String?) -> UIView {
        let sheet = UIView()
        sheet.isUserInteractionEnabled = false
        sheet.accessibilityElementsHidden = true
        sheet.backgroundColor = BearyColors.surface1Warm
        sheet.layer.cornerCurve = .continuous
        sheet.translatesAutoresizingMaskIntoConstraints = false
        host.insertSubview(sheet, at: 0)
        NSLayoutConstraint.activate([
            sheet.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 3),
            sheet.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -3),
            sheet.topAnchor.constraint(equalTo: host.topAnchor, constant: 3),
            sheet.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: -3)
        ])
        style(sheet, id: id)
        return sheet
    }
}
