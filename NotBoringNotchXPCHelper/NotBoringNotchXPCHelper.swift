//
//  NotBoringNotchXPCHelper.swift
//  NotBoringNotchXPCHelper
//
//  Created by Alexander on 2025-11-16.
//

import Foundation
import AppKit
import ApplicationServices
import IOKit
import CoreGraphics

class NotBoringNotchXPCHelper: NSObject, NotBoringNotchXPCHelperProtocol {

    /// Where the agents' config lives. The user's home, which this unsandboxed service can reach
    /// and the app cannot; tests point it at a temporary one.
    var homeDirectory: URL = {
        guard let entry = getpwuid(getuid()), let path = entry.pointee.pw_dir else {
            return URL(fileURLWithPath: NSHomeDirectory())
        }
        return URL(fileURLWithPath: String(cString: path))
    }()

    func menuItemEdges(display: CGRect, with reply: @escaping ([NSNumber]) -> Void) {
        MenuBarReader.queue.async {
            guard let bar = MenuBarReader.read(display) else { reply([]); return }
            var frames = bar.items
            if let overflow = bar.overflow { frames.append(overflow) }
            if let owner = NSWorkspace.shared.frontmostApplication {
                frames += MenuBarReader.readMenus(of: owner.processIdentifier, on: display)
            }
            reply(frames.flatMap { [NSNumber(value: $0.minX), NSNumber(value: $0.maxX)] })
        }
    }

    @objc func isAccessibilityAuthorized(with reply: @escaping (Bool) -> Void) {
        reply(AXIsProcessTrusted())
    }

    @objc func requestAccessibilityAuthorization() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        AXIsProcessTrustedWithOptions(options)
    }

    @objc func ensureAccessibilityAuthorization(_ promptIfNeeded: Bool, with reply: @escaping (Bool) -> Void) {
        if AXIsProcessTrusted() {
            reply(true)
            return
        }

        if promptIfNeeded {
            requestAccessibilityAuthorization()
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            reply(AXIsProcessTrusted())
        }
    }
    
    private class KeyboardBrightnessClient {
        private static let keyboardID: UInt64 = 1
        private var clientInstance: NSObject?
        private let getSelector = NSSelectorFromString("brightnessForKeyboard:")
        private let setSelector = NSSelectorFromString("setBrightness:forKeyboard:")

        init() {
            var loaded = false
            let bundlePaths = [
                "/System/Library/PrivateFrameworks/CoreBrightness.framework",
                "/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness"
            ]
            for path in bundlePaths where !loaded {
                if let bundle = Bundle(path: path) {
                    loaded = bundle.load()
                }
            }
            if loaded, let cls = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type {
                clientInstance = cls.init()
            }
        }

        func currentBrightness() -> Float? {
            guard let clientInstance,
                  let fn: BrightnessGetter = methodIMP(on: clientInstance, selector: getSelector, as: BrightnessGetter.self)
            else { return nil }
            return fn(clientInstance, getSelector, Self.keyboardID)
        }

        func setBrightness(_ value: Float) -> Bool {
            guard let clientInstance,
                  let fn: BrightnessSetter = methodIMP(on: clientInstance, selector: setSelector, as: BrightnessSetter.self)
            else { return false }
            return fn(clientInstance, setSelector, value, Self.keyboardID).boolValue
        }

        private typealias BrightnessGetter = @convention(c) (NSObject, Selector, UInt64) -> Float
        private typealias BrightnessSetter = @convention(c) (NSObject, Selector, Float, UInt64) -> ObjCBool

        private func methodIMP<T>(on object: NSObject, selector: Selector, as type: T.Type) -> T? {
            guard let cls = object_getClass(object),
                  let method = class_getInstanceMethod(cls, selector)
            else { return nil }
            let imp = method_getImplementation(method)
            return unsafeBitCast(imp, to: type)
        }
    }

    private static let keyboardClient = KeyboardBrightnessClient()

    @objc func currentKeyboardBrightness(with reply: @escaping (NSNumber?) -> Void) {
        reply(Self.keyboardClient.currentBrightness().map { NSNumber(value: $0) })
    }

    @objc func setKeyboardBrightness(_ value: Float, with reply: @escaping (Bool) -> Void) {
        reply(Self.keyboardClient.setBrightness(value))
    }
    // MARK: - Screen Brightness (moved from client app into helper)

    @objc func currentScreenBrightness(with reply: @escaping (NSNumber?) -> Void) {
        var b: Float = 0
        if displayServicesGetBrightness(displayID: CGMainDisplayID(), out: &b) {
            reply(NSNumber(value: b))
            return
        }
        if let io = ioServiceFor(displayID: CGMainDisplayID()) {
            var level: Float = 0
            if IODisplayGetFloatParameter(io, 0, kIODisplayBrightnessKey as CFString, &level) == kIOReturnSuccess {
                IOObjectRelease(io)
                reply(NSNumber(value: level))
                return
            }
            IOObjectRelease(io)
        }
        reply(nil)
    }

    @objc func setScreenBrightness(_ value: Float, with reply: @escaping (Bool) -> Void) {
        let clamped = max(0, min(1, value))
        if displayServicesSetBrightness(displayID: CGMainDisplayID(), value: clamped) {
            reply(true)
            return
        }
        if let io = ioServiceFor(displayID: CGMainDisplayID()) {
            let ok = IODisplaySetFloatParameter(io, 0, kIODisplayBrightnessKey as CFString, clamped) == kIOReturnSuccess
            IOObjectRelease(io)
            reply(ok)
            return
        }
        reply(false)
    }

    // MARK: - Agent hooks

    @objc func agentProcessStartTimes(_ pids: [NSNumber], with reply: @escaping ([NSNumber: NSNumber]) -> Void) {
        let times = AgentProcess.startTimes(of: pids.map(\.int32Value))
        reply(Dictionary(uniqueKeysWithValues: times.map { (NSNumber(value: $0.key), NSNumber(value: $0.value)) }))
    }

    @objc func t3HasPendingRequests(_ threadID: String, with reply: @escaping (NSNumber?) -> Void) {
        let cli = T3ThreadTitles.cli(home: homeDirectory)
        reply(T3ThreadTitles.hasPendingRequests(threadID, cli: cli).map { NSNumber(value: $0) })
    }

    @objc func t3CodexHasPendingRequests(_ sessionID: String, turnID: String?, with reply: @escaping (NSNumber?) -> Void) {
        let pending = T3CodexRequests.hasPendingRequests(sessionID: sessionID, turnID: turnID, home: homeDirectory)
        reply(pending.map { NSNumber(value: $0) })
    }

    @objc func t3ThreadTitles(_ threadIDs: [String], with reply: @escaping ([String: String]) -> Void) {
        reply(T3ThreadTitles.titles(of: threadIDs, cli: T3ThreadTitles.cli(home: homeDirectory)))
    }

    @objc func agentHooksStatus(hookScript: String, with reply: @escaping (Data) -> Void) {
        reply(Self.encode(AgentHookInstaller(home: homeDirectory).report(bundledScript: hookScript)))
    }

    @objc func installAgentHooks(_ agents: [String], hookScript: String, with reply: @escaping (Data) -> Void) {
        let targets = agents.compactMap(AgentHookTarget.init(rawValue:))
        reply(Self.encode(AgentHookInstaller(home: homeDirectory).install(targets, script: hookScript)))
    }

    @objc func uninstallAgentHooks(_ agents: [String], hookScript: String, with reply: @escaping (Data) -> Void) {
        let targets = agents.compactMap(AgentHookTarget.init(rawValue:))
        reply(Self.encode(AgentHookInstaller(home: homeDirectory).uninstall(targets, bundledScript: hookScript)))
    }

    @objc func trustCodexHooks(with reply: @escaping (Data) -> Void) {
        let report: CodexTrustReport
        do {
            report = CodexTrustReport(trusted: try CodexTrust.trustOurHooks(installer: AgentHookInstaller(home: homeDirectory)))
        } catch {
            report = CodexTrustReport(trusted: 0, problem: error.localizedDescription)
        }
        reply(Self.encode(report))
    }

    private static func encode<T: Encodable>(_ value: T) -> Data {
        (try? JSONEncoder().encode(value)) ?? Data()
    }

    // MARK: - Private helpers for DisplayServices / IOKit access
    private func displayServicesGetBrightness(displayID: CGDirectDisplayID, out: inout Float) -> Bool {
        guard let sym = dlsym(DisplayServicesHandle.handle, "DisplayServicesGetBrightness") else { return false }
        typealias Fn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
        let fn = unsafeBitCast(sym, to: Fn.self)
        var tmp: Float = 0
        let r = fn(displayID, &tmp)
        if r == 0 { out = tmp; return true }
        return false
    }

    private func displayServicesSetBrightness(displayID: CGDirectDisplayID, value: Float) -> Bool {
        guard let sym = dlsym(DisplayServicesHandle.handle, "DisplayServicesSetBrightness") else { return false }
        typealias Fn = @convention(c) (CGDirectDisplayID, Float) -> Int32
        let fn = unsafeBitCast(sym, to: Fn.self)
        return fn(displayID, value) == 0
    }

    private func ioServiceFor(displayID: CGDirectDisplayID) -> io_service_t? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IODisplayConnect"), &iterator) == kIOReturnSuccess else { return nil }
        defer { IOObjectRelease(iterator) }

        while case let service = IOIteratorNext(iterator), service != 0 {
            let info = IODisplayCreateInfoDictionary(service, 0).takeRetainedValue() as NSDictionary
            if let vendorID = info[kDisplayVendorID] as? UInt32,
               let productID = info[kDisplayProductID] as? UInt32,
               vendorID == CGDisplayVendorNumber(displayID),
               productID == CGDisplayModelNumber(displayID) {
                return service
            }
            IOObjectRelease(service)
        }
        return nil
    }

    // MARK: - Helper handle for private framework
    private enum DisplayServicesHandle {
        static let handle: UnsafeMutableRawPointer? = {
            let paths = [
                "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices",
                "/System/Library/PrivateFrameworks/DisplayServices.framework/Versions/Current/DisplayServices"
            ]
            for p in paths {
                if let h = dlopen(p, RTLD_LAZY) { return h }
            }
            return nil
        }()
    }
}
