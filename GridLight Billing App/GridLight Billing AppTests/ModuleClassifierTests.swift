import Testing
@testable import GridLight_Billing_App

@MainActor
struct ModuleClassifierTests {
    @Test func serialRangesComeBeforeGenericType() {
        // Servers often report "AmsCPU" for Grid units; the serial range decides.
        #expect(ModuleClassifier.classify(serial: "2900100123", type: "AmsCPU") == .gridDOT_LTE)
        #expect(ModuleClassifier.classify(serial: "2900200123", type: "AmsCPU") == .gridCPU_LTE)
        #expect(ModuleClassifier.classify(serial: "2400100123", type: nil) == .gridDOT_LoRa)
        #expect(ModuleClassifier.classify(serial: "2400200123", type: nil) == .gridCPU_LoRa)
        #expect(ModuleClassifier.classify(serial: "2400290123", type: nil) == .gridDOT_LoRa)
    }

    @Test func explicitRadarTypeWinsOverRange() {
        #expect(ModuleClassifier.classify(serial: "2900100123", type: "gridDOT-Radar") == .gridDOT_Radar)
        #expect(ModuleClassifier.classify(serial: "2400100123", type: "gridDOT Radar") == .gridDOT_Radar)
    }

    @Test func typeSpellingDoesNotMatter() {
        #expect(ModuleClassifier.classify(serial: "146420391", type: "AmpIO") == .ampIO)
        #expect(ModuleClassifier.classify(serial: "146420391", type: "amp-io") == .ampIO)
        #expect(ModuleClassifier.classify(serial: "146420391", type: "Amp_IO ") == .ampIO)
        #expect(ModuleClassifier.classify(serial: "2004063339", type: "AmsCPU-IO") == .amsCPU_IO)
    }

    @Test func amsCPUAndUnknown() {
        #expect(ModuleClassifier.classify(serial: "2004063339", type: nil) == .amsCPU)
        #expect(ModuleClassifier.classify(serial: "2004063339", type: "AmsCPU") == .amsCPU)
        #expect(ModuleClassifier.classify(serial: "12345", type: nil) == .unknown)
        // Inside the 24… family but outside every known range: not guessed.
        #expect(ModuleClassifier.classify(serial: "2400250000", type: nil) == .unknown)
    }

    @Test func csvUsesSemicolonAndEscapesIt() {
        let csv = CSVExport.makeCSV(headers: ["Name", "Count"], rows: [["A; B", "3"], ["Plain, text", "4"]])
        #expect(csv == "\u{FEFF}Name;Count\n\"A; B\";3\n\"Plain, text\";4\n")
    }
}
