//
//  JustCameraTests.swift
//  JustCameraTests
//
//  Created by Vitaly Rumyancev on 09/10/2024.
//

import AVFoundation
import Testing
@testable import JustCamera

struct JustCameraTests {

    @Test func captureQualityTogglesBetween4KAnd1920() {
        #expect(CaptureQuality.uhd4K.toggled() == .hd1920)
        #expect(CaptureQuality.hd1920.toggled() == .uhd4K)
        #expect(CaptureQuality.uhd4K.title == "4K")
        #expect(CaptureQuality.hd1920.title == "1920")
        #expect(CaptureQuality.uhd4K.preset(supports4K: true) == .hd4K3840x2160)
        #expect(CaptureQuality.uhd4K.preset(supports4K: false) == .hd1920x1080)
        #expect(CaptureQuality.hd1920.preset(supports4K: true) == .hd1920x1080)
    }

    @Test func libraryAndLockAllowBothLandscapes() {
        #expect(cameraInterfaceOrientations(libraryOrLockVisible: true) == .landscape)
        #expect(cameraInterfaceOrientations(libraryOrLockVisible: false) == .landscapeRight)
        #expect(landscapeMaskAfterPortrait(device: .landscapeRight, interface: .portrait) == .landscapeLeft)
        #expect(landscapeMaskAfterPortrait(device: .landscapeLeft, interface: .portrait) == .landscapeRight)
        #expect(landscapeMaskAfterPortrait(device: .faceUp, interface: .landscapeLeft) == .landscapeLeft)
    }

}
