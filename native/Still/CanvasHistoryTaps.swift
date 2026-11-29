import UIKit

/// One simultaneous two-finger tap undoes; three fingers redo. Pen input and
/// ordinary one-finger drawing do not enter these recognizers.
@MainActor final class CanvasHistoryTaps: NSObject {
    var perform: ((Bool) -> Void)?
    private let undoTap = UITapGestureRecognizer()
    private let redoTap = UITapGestureRecognizer()

    init(in view: UIView) {
        super.init()
        view.isMultipleTouchEnabled = true
        for (recognizer,count) in [(undoTap,2),(redoTap,3)] {
            recognizer.numberOfTapsRequired = 1
            recognizer.numberOfTouchesRequired = count
            recognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            recognizer.cancelsTouchesInView = true
            recognizer.delaysTouchesBegan = false
            recognizer.delaysTouchesEnded = false
            recognizer.addTarget(self,action: #selector(recognized(_:)))
            view.addGestureRecognizer(recognizer)
        }
        undoTap.require(toFail: redoTap)
    }
    @objc private func recognized(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        let redo = recognizer === redoTap
        // Let the writing canvas receive cancellation before consulting its
        // existing history. A tap must never leave a draft or create a dot.
        DispatchQueue.main.async { [weak self] in self?.perform?(redo) }
    }
}
