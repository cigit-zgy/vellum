import CoreGraphics
import Foundation
import PDFKit
import VellumCore

private struct Phase3Failure: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}

private func check3(_ condition: @autoclosure () -> Bool, _ message: String, file: StaticString = #file, line: UInt = #line) throws {
    if !condition() {
        throw Phase3Failure(message: "\(file):\(line): \(message)")
    }
}

extension VellumTestRunner {
    static func testResearchDocumentIndexerAccuracyAndSpeed() throws {
        // 1. Accuracy: English + Chinese Figures/Tables/Equations, Acronyms, Numeric & Author-Year Backlinks
        let pages: [String] = [
            """
            Abstract
            We evaluate Activated Sludge Model No. 3 (ASM3) and Neural Ordinary Differential Equations (NODE) for wastewater treatment [1, 3-5].
            Prior benchmarks (Smith et al., 2023) used a fixed time step, while Fig. 1 illustrates the hybrid architecture.
            Figure 1: Hybrid ASM3-NODE reactor schematic and mass balance flow.
            Table 1: Kinetic parameters calibrated on full-scale WWTP influent data.
            The governing dynamics follow:
            dx/dt = f(x, u) + g_theta(x)    (1)
            Eq. (2) defines the dissolved oxygen transfer term.
            """,
            """
            Results
            As shown in Figure 2, prediction RMSE drops by 42% compared with [2] and [4].
            图 3：冬季低温工况下出水氨氮浓度动态拟合曲线。
            表 2：不同混合建模方案在测试集上的误差对比。
            Additional discussion confirms earlier findings (Smith et al., 2023) and [1].
            DO (Dissolved Oxygen) and PDF (Portable Document Format) are noted; PDF should be filtered as stop-word.
            """,
            """
            References
            [1] Smith, J. et al. (2023). Hybrid wastewater dynamics modeling. Water Research, 240, 120001.
            [2] Zhang, L., & Li, W. (2022). Mechanistic ASM3 calibration. Journal of Environmental Engineering.
            [3] Chen, K. (2021). Stiff Neural ODE solvers. Nature Computational Science.
            [4] Wang, H. (2020). Full-scale WWTP telemetry. Environmental Science & Technology.
            [5] Lee, M. (2019). Biological nutrient removal. Bioresource Technology.
            """
        ]

        let idx = ResearchDocumentIndexer.buildIndex(pageTexts: pages)
        try check3(idx.scannedPageCount == 3, "Expected 3 scanned pages")

        // Figures & Tables & Equations
        let figLabels = idx.assets.filter { $0.kind == .figure }.map(\.label)
        let tabLabels = idx.assets.filter { $0.kind == .table }.map(\.label)
        let eqLabels = idx.assets.filter { $0.kind == .equation }.map(\.label)
        try check3(figLabels.contains("Figure 1"), "Missing Figure 1: \(figLabels)")
        try check3(figLabels.contains("图 3"), "Missing 图 3: \(figLabels)")
        try check3(tabLabels.contains("Table 1"), "Missing Table 1: \(tabLabels)")
        try check3(tabLabels.contains("表 2"), "Missing 表 2: \(tabLabels)")
        try check3(eqLabels.contains("Eq. (1)") && eqLabels.contains("Eq. (2)"), "Missing equations: \(eqLabels)")

        // Acronyms (first definition wins, PDF stop-word excluded)
        let acroMap = Dictionary(uniqueKeysWithValues: idx.acronyms.map { ($0.acronym, $0.expansion) })
        try check3(acroMap["ASM3"] != nil, "Missing ASM3 acronym")
        try check3(acroMap["NODE"] != nil, "Missing NODE acronym")
        try check3(acroMap["DO"] != nil, "Missing reverse DO acronym")
        try check3(acroMap["PDF"] == nil, "Stop-word PDF must be filtered out")

        // Reference Backlinks (O(1) hash join: [1] cited on p1 & p2 plus Smith et al. 2023; [4] cited via [1, 3-5] & [4])
        try check3(idx.references.count == 5, "Expected 5 parsed references, got \(idx.references.count)")
        let ref1 = idx.references.first { $0.refNumber == 1 }
        let ref4 = idx.references.first { $0.refNumber == 4 }
        try check3((ref1?.citations.count ?? 0) >= 3, "Expected >=3 backlinks for [1] (numeric + author-year), got \(ref1?.citations.count ?? 0)")
        try check3((ref4?.citations.count ?? 0) >= 2, "Expected >=2 backlinks for [4] (range expansion + direct), got \(ref4?.citations.count ?? 0)")

        // 2. Performance Benchmark: 100-page synthetic academic manuscript must finish in < 50 ms
        var largePages: [String] = []
        largePages.reserveCapacity(100)
        for p in 0..<90 {
            largePages.append("""
            Section \(p + 1): Experimental Analysis of Hybrid Bioreactor Dynamics
            In this section we examine Dissolved Oxygen Control (DOC\(p % 10)) and cite previous work [\( (p % 30) + 1 ), \((p % 25) + 2)-\((p % 25) + 4)] as well as (Smith et al., 2023).
            Figure \(p + 1): Measured effluent nitrogen concentration profile across reactor stage \(p + 1).
            Table \(p + 1): Summary statistics for run \(p + 1) across seasonal regimes.
            dC/dt = k_L a (C* - C) - r_O2    (\(p + 1))
            """)
        }
        for rPage in 0..<10 {
            var block = rPage == 0 ? "References\n" : ""
            for k in 1...10 {
                let num = rPage * 10 + k
                block += "[\(num)] Author\(num), A. (202\(k % 5)). Study on process \(num). Water Research, 200.\n"
            }
            largePages.append(block)
        }

        let largeIdx = ResearchDocumentIndexer.buildIndex(pageTexts: largePages)
        print(String(format: "  [BENCHMARK] ResearchDocumentIndexer (100-page manuscript): %.2fms (assets=%d, acronyms=%d, refs=%d)",
                     largeIdx.elapsedMs, largeIdx.assets.count, largeIdx.acronyms.count, largeIdx.references.count))
        try check3(largeIdx.scannedPageCount == 100, "Expected 100 scanned pages")
        try check3(largeIdx.references.count == 100, "Expected 100 references, got \(largeIdx.references.count)")
        try check3(largeIdx.elapsedMs < 50.0, "100-page indexing too slow: \(largeIdx.elapsedMs)ms >= 50ms")
    }
}
