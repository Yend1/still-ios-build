import CoreGraphics
import Foundation

/// A bounded graphics-state/Form resource check. Passing is not visual acceptance.
/// Scan original bytes; never repair a resource or infer its intended appearance.
enum PDFResourceCheck {
    static func affectedPages(_ document: CGPDFDocument) -> [Int] {
        guard document.numberOfPages > 0 else { return [] }
        return (1...document.numberOfPages).filter { number in
            guard let page = document.page(at: number) else { return true }
            let state = State(resources: pageResources(page), depth: 0)
            state.scan(CGPDFContentStreamCreateWithPage(page))
            return state.failed
        }
    }

    private static func pageResources(_ page: CGPDFPage) -> CGPDFDictionaryRef? {
        var node = page.dictionary
        for _ in 0..<100 {
            guard let dictionary = node else { return nil }
            var object: CGPDFObjectRef?
            if CGPDFDictionaryGetObject(dictionary, "Resources", &object) {
                var resources: CGPDFDictionaryRef?
                _ = CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources)
                return resources
            }
            var parent: CGPDFDictionaryRef?
            _ = CGPDFDictionaryGetDictionary(dictionary, "Parent", &parent)
            node = parent
        }
        return nil
    }

    private final class State {
        private final class Budget { var scans = 0 }
        let resources: CGPDFDictionaryRef?
        let depth: Int
        var failed = false
        private let budget: Budget
        init(resources: CGPDFDictionaryRef?, depth: Int) {
            self.resources = resources; self.depth = depth
            self.budget = Budget()
        }
        private init(resources: CGPDFDictionaryRef?, depth: Int, budget: Budget) {
            self.resources = resources; self.depth = depth; self.budget = budget
        }
        func scan(_ stream: CGPDFContentStreamRef) {
            budget.scans += 1
            guard budget.scans <= 10_000, depth <= 50,
                  let table = CGPDFOperatorTableCreate() else { failed = true; return }
            CGPDFOperatorTableSetCallback(table, "gs") { scanner, info in
                guard let info else { return }
                Unmanaged<State>.fromOpaque(info).takeUnretainedValue().graphicsState(scanner)
            }
            CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in
                guard let info else { return }
                Unmanaged<State>.fromOpaque(info).takeUnretainedValue().form(scanner)
            }
            let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(self).toOpaque())
            if !CGPDFScannerScan(scanner) { failed = true }
        }
        func graphicsState(_ scanner: CGPDFScannerRef) {
            var name: UnsafePointer<CChar>?, states: CGPDFDictionaryRef?, value: CGPDFDictionaryRef?
            guard CGPDFScannerPopName(scanner, &name), let name, let resources,
                  CGPDFDictionaryGetDictionary(resources, "ExtGState", &states), let states,
                  CGPDFDictionaryGetDictionary(states, name, &value), value != nil else { failed = true; return }
        }
        func form(_ scanner: CGPDFScannerRef) {
            guard !failed else { return }
            var name: UnsafePointer<CChar>?, objects: CGPDFDictionaryRef?, stream: CGPDFStreamRef?
            guard CGPDFScannerPopName(scanner, &name), let name, let resources,
                  CGPDFDictionaryGetDictionary(resources, "XObject", &objects), let objects,
                  CGPDFDictionaryGetStream(objects, name, &stream), let stream else { failed = true; return }
            guard let dictionary = CGPDFStreamGetDictionary(stream) else { failed = true; return }
            var subtype: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(dictionary, "Subtype", &subtype), let subtype else { failed = true; return }
            guard String(cString: subtype) == "Form" else { return }
            // Bound recursive/cyclic Forms by depth and shared scan count. SDK
            // PDF dictionary wrappers do not expose stable Swift object identity.
            guard depth < 50 else { failed = true; return }
            var own: CGPDFDictionaryRef?, object: CGPDFObjectRef?
            let explicit = CGPDFDictionaryGetObject(dictionary, "Resources", &object)
            if explicit, !CGPDFDictionaryGetDictionary(dictionary, "Resources", &own) { failed = true; return }
            guard let childResources = explicit ? own : resources else { failed = true; return }
            let child = State(resources: childResources, depth: depth + 1,
                              budget: budget)
            child.scan(CGPDFContentStreamCreateWithStream(stream, childResources,
                                                        CGPDFScannerGetContentStream(scanner)))
            if child.failed { failed = true }
        }
    }
}
