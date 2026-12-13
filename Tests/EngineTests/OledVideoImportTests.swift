import KeyboardKit
import OledStudio
import Testing

struct OledVideoImportTests {
    private let oled = DisplaySpec(width: 184, height: 97, maxFrames: 180, minFrameMs: 40)

    @Test func calibrationCapsAutoButLeavesManualChoicesIntact() throws {
        let calibration = try #require(DisplaySlotCalibration(referenceFrames: 100, referenceDelayMs: 40, measuredDurationMs: 16000))
        let metadata = OledVideoMetadata(durationSeconds: 4, nominalFPS: 25, width: 1472, height: 776)
        let plan = OledMediaDecoder.planVideoImport(metadata: metadata, spec: oled, calibration: calibration)
        #expect(plan.capacityMaxFPS == 45 && plan.wireMaxFPS == 100 && plan.officialMaxFPS == 25)
        #expect(plan.calibratedEffectiveFPS == 6.25 && plan.recommendedFPS == 6 && plan.chosenFPS == 6)
        #expect(plan.recommendationReason.contains("校准"))
        #expect(plan.frameCount == 24 && plan.delayMs == 167 && plan.estimatedDeviceSeconds == 4.008)
        let fixed = OledMediaDecoder.planVideoImport(metadata: metadata, spec: oled, choice: .fixed(25), calibration: calibration)
        #expect(fixed.chosenFPS == 25 && fixed.estimatedDeviceSeconds == 16)
        let short = OledVideoMetadata(durationSeconds: 0.5, nominalFPS: 120, width: 800, height: 600)
        let maximum = OledMediaDecoder.planVideoImport(metadata: short, spec: oled, choice: .maximum)
        #expect(maximum.capacityMaxFPS == 360 && maximum.slotMaxFPS == 100 && maximum.chosenFPS == 100)
        #expect(maximum.calibratedEffectiveFPS == nil && maximum.estimatedDeviceSeconds == nil)
    }

    @Test func azothImportChoicesFitWholeClips() {
        let cases = [(4.0, 45, 15, 60, 180, 22), (4.8, 37, 15, 72, 178, 27), (15.0, 12, 10, 150, 180, 83)]
        for (seconds, cap, recommended, frames, maxCount, maxDelay) in cases {
            let metadata = OledVideoMetadata(durationSeconds: seconds, nominalFPS: 25, width: 1472, height: 776)
            let auto = OledMediaDecoder.planVideoImport(metadata: metadata, spec: oled)
            #expect(auto.sourceFPS == 25 && auto.officialMaxFPS == 25 && auto.slotMaxFPS == cap)
            #expect(auto.recommendedFPS == recommended && auto.chosenFPS == recommended)
            #expect(auto.frameCount == frames && !auto.exceedsOfficialSpec)
            #expect(auto.estimatedWirelessSeconds > auto.estimatedWiredSeconds && auto.estimatedWiredSeconds > 0)
            #expect(!auto.recommendationReason.isEmpty)
            let maximum = OledMediaDecoder.planVideoImport(metadata: metadata, spec: oled, choice: .maximum)
            #expect(maximum == OledMediaDecoder.planVideoImport(metadata: metadata, spec: oled, choice: .fixed(45)))
            #expect(maximum.chosenFPS == cap && maximum.recommendedFPS == recommended)
            #expect(maximum.frameCount == maxCount && maximum.delayMs == maxDelay)
            #expect(maximum.exceedsOfficialSpec == (cap > 25))
            #expect(maximum.outputDurationSeconds == Double(maximum.frameCount * maximum.delayMs) / 1_000)
        }
    }

    @Test func autoRespectsSourceRateAndMatrixTiming() {
        let matrix = DisplaySpec(width: 7, height: 7, maxFrames: 120, minFrameMs: 50, kind: .dotMatrix, pixelFormat: .rgb888)
        let short = OledVideoMetadata(durationSeconds: 2, nominalFPS: 60, width: 640, height: 480)
        let fixed = OledMediaDecoder.planVideoImport(metadata: short, spec: oled, choice: .fixed(45))
        #expect(fixed.slotMaxFPS == 90 && fixed.chosenFPS == 45 && fixed.frameCount == 90 && fixed.delayMs == 22)
        let plan = OledMediaDecoder.planVideoImport(metadata: short, spec: matrix, choice: .maximum)
        #expect(plan.recommendedFPS == 12 && plan.chosenFPS == 20 && plan.delayMs == 50 && !plan.exceedsOfficialSpec)
        let lowFPS = OledVideoMetadata(durationSeconds: 8, nominalFPS: 7.9, width: 640, height: 480)
        #expect(OledMediaDecoder.planVideoImport(metadata: lowFPS, spec: oled).chosenFPS == 8)
        let unknownFPS = OledVideoMetadata(durationSeconds: 8, nominalFPS: .nan, width: 640, height: 480)
        #expect(OledMediaDecoder.planVideoImport(metadata: unknownFPS, spec: oled).chosenFPS == 12)
    }
}
