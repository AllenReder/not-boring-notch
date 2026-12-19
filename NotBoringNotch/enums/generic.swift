//
//  generic.swift
//  NotBoringNotch
//
//  Created by Harsh Vardhan  Goswami  on 04/08/24.
//

import Foundation
import Defaults

public enum Style {
    case notch
}

public enum NotchState {
    case closed
    case open
}

public enum NotchViews: Hashable, CaseIterable {
    case home
    case shelf
    case launcher
    case chat
    case performance
    case inbox

    var usesKeyboard: Bool { self == .launcher || self == .chat }
}

enum MirrorShapeEnum: String, Defaults.Serializable {
    case rectangle = "Rectangular"
    case circle = "Circular"
}

enum WindowHeightMode: String, Defaults.Serializable {
    case matchMenuBar = "Match menubar height"
    case matchRealNotchSize = "Match real notch height"
    case custom = "Custom height"
}

enum SliderColorEnum: String, CaseIterable, Defaults.Serializable, SelfLabeling {
    case white = "White"
    case albumArt = "Match album art"
    case accent = "Accent color"
}
