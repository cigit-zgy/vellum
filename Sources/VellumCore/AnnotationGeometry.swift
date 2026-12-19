import CoreGraphics
import Foundation

/// Rule-driven geometry policy for Venn-diagram text-markup annotation merging.
public struct AnnotationGeometryPolicy: Sendable, Equatable {
    public let overlapTolerance: CGFloat
    public let lineToleranceY: CGFloat
    public let gapToleranceX: CGFloat

    public static let `default` = AnnotationGeometryPolicy(
        overlapTolerance: 2.0,
        lineToleranceY: 4.0,
        gapToleranceX: 2.0
    )

    public init(overlapTolerance: CGFloat, lineToleranceY: CGFloat, gapToleranceX: CGFloat) {
        self.overlapTolerance = overlapTolerance
        self.lineToleranceY = lineToleranceY
        self.gapToleranceX = gapToleranceX
    }
}

/// Pure, deterministic Venn-diagram union geometry engine for PDF text markup annotations.
public enum AnnotationGeometry {
    /// Returns true when two rects overlap or touch within `tolerance` points.
    public static func rectsOverlapOrTouch(
        _ a: CGRect,
        _ b: CGRect,
        tolerance: CGFloat = AnnotationGeometryPolicy.default.overlapTolerance
    ) -> Bool {
        let na = a.standardized
        let nb = b.standardized
        guard !na.isEmpty, !nb.isEmpty else { return false }
        return na.insetBy(dx: -tolerance, dy: -tolerance).intersects(nb)
    }

    /// Merges overlapping or adjacent rects on the same visual line into minimal, deterministic, sorted rects.
    /// Invariants:
    /// - Output rects are strictly positive (`width > 0 && height > 0`).
    /// - Output is invariant under input permutation (commutative) and idempotent (`merge(merge(X)) == merge(X)`).
    /// - Every input rect is contained in the union of output rects (containment monotonicity).
    public static func mergeLineRects(
        _ rects: [CGRect],
        policy: AnnotationGeometryPolicy = .default
    ) -> [CGRect] {
        let valid = rects
            .map(\.standardized)
            .filter { $0.width > 0 && $0.height > 0 }
        guard !valid.isEmpty else { return [] }

        // Canonical sort: top-to-bottom in PDF coordinates (higher midY first), then left-to-right (lower minX first).
        // Group into horizontal bands first using a single deterministic pass so permutation order never changes grouping.
        let sorted = valid.sorted { a, b in
            if abs(a.midY - b.midY) > policy.lineToleranceY {
                return a.midY > b.midY
            }
            if abs(a.minX - b.minX) > 1e-6 {
                return a.minX < b.minX
            }
            if abs(a.maxX - b.maxX) > 1e-6 {
                return a.maxX < b.maxX
            }
            return a.minY < b.minY
        }

        // Fixed-point merge ensures full commutativity even when a bridge rect connects two earlier disjoint bands/segments.
        var current = sorted
        var changed = true
        while changed {
            changed = false
            var next: [CGRect] = []
            for rect in current {
                if let idx = next.firstIndex(where: { existing in
                    abs(existing.midY - rect.midY) <= policy.lineToleranceY
                        && existing.minX - policy.gapToleranceX <= rect.maxX
                        && rect.minX - policy.gapToleranceX <= existing.maxX
                }) {
                    next[idx] = next[idx].union(rect)
                    changed = true
                } else {
                    next.append(rect)
                }
            }
            current = next
        }

        return current.sorted { a, b in
            if abs(a.midY - b.midY) > policy.lineToleranceY {
                return a.midY > b.midY
            }
            return a.minX < b.minX
        }
    }

    /// Returns indices of existing annotation quad-sets that overlap or touch any rect in `incoming`.
    public static func overlappingSetIndices(
        existingSets: [[CGRect]],
        incoming: [CGRect],
        policy: AnnotationGeometryPolicy = .default
    ) -> [Int] {
        guard !incoming.isEmpty else { return [] }
        return existingSets.enumerated().compactMap { idx, set in
            let hits = set.contains { er in
                incoming.contains { ir in
                    rectsOverlapOrTouch(er, ir, tolerance: policy.overlapTolerance)
                }
            }
            return hits ? idx : nil
        }
    }

    /// Computes the Venn-diagram union of all matched existing quad-sets plus the incoming selection rects.
    public static func unionQuadSets(
        existingSets: [[CGRect]],
        incoming: [CGRect],
        policy: AnnotationGeometryPolicy = .default
    ) -> (matchedIndices: [Int], mergedRects: [CGRect]) {
        let matched = overlappingSetIndices(existingSets: existingSets, incoming: incoming, policy: policy)
        var combined = incoming
        for idx in matched {
            combined.append(contentsOf: existingSets[idx])
        }
        return (matched, mergeLineRects(combined, policy: policy))
    }
}
