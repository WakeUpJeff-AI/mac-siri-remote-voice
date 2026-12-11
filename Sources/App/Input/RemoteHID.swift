//
//  RemoteHID.swift — the Siri Remote's buttons over IOHIDManager.
//
//  Matches Apple vendor 0x004C + the known Siri Remote product IDs, opens each interface seized
//  (exclusive, so macOS doesn't also act on the buttons) except the usage-page-0x20 interfaces
//  that carry the radio / mic enable, and reports clean down/up edges per RemoteControl.
//  Seizing does not keep macOS from handling Mute, Play/Pause and Volume ± (the remote's own
//  AppleEmbeddedBluetoothButtons service still delivers them), see RemoteControl.isSystemHandled.
//  Same approach as this project's first terminal version, which is proven on the A2854.
//  Runs entirely on the main run loop.
//
import Foundation
import IOKit.hid

final class RemoteHID {
    private static let appleVendorID = 0x004C
    // 0x0314 / 0x0315 are the 3rd-gen USB-C remote; the rest are earlier Siri Remotes.
    private static let productIDs = [0x0314, 0x0315, 0x0266, 0x0267, 0x0269,
                                     0x0221, 0x0255, 0x030D, 0x030E, 0x0C4E, 0x0C4F]

    /// (control, isDown) edges, deduplicated.
    var onButton: ((RemoteControl, Bool) -> Void)?
    /// Connected ↔ disconnected (any matched interface open).
    var onConnectionChange: ((Bool) -> Void)?

    private var manager: IOHIDManager?
    private var devices: [IOHIDDevice] = []
    private var seized = false
    /// Elements currently held, per control. One control can arrive on several usages
    /// (e.g. Select as 0x0C/0x80 and 0x09/0x01); it is down while any of them is.
    private var held: [RemoteControl: Set<UInt64>] = [:]

    var isConnected: Bool { !devices.isEmpty }

    /// The connected remotes' PhysicalDeviceUniqueIDs (equal to their CoreBluetooth identifiers).
    var physicalDeviceIDs: Set<UUID> {
        Set(devices.compactMap {
            (IOHIDDeviceGetProperty($0, "PhysicalDeviceUniqueID" as CFString) as? String).flatMap(UUID.init(uuidString:))
        })
    }

    /// Opens the manager. Returns false when IOKit refused (usually Input Monitoring missing).
    @discardableResult
    func start(seize: Bool) -> Bool {
        stop()
        seized = seize
        if IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) != kIOHIDAccessTypeGranted {
            // Shows the Input Monitoring prompt once; the Settings status tab has the fix button.
            IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        }
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matches = Self.productIDs.map {
            [kIOHIDVendorIDKey: Self.appleVendorID, kIOHIDProductIDKey: $0] as [String: Any]
        }
        IOHIDManagerSetDeviceMatchingMultiple(manager, matches as CFArray)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { context, _, _, device in
            guard let context else { return }
            Unmanaged<RemoteHID>.fromOpaque(context).takeUnretainedValue().attach(device)
        }, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, _, _, device in
            guard let context else { return }
            Unmanaged<RemoteHID>.fromOpaque(context).takeUnretainedValue().detach(device)
        }, context)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        self.manager = manager
        let result = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        if result != kIOReturnSuccess {
            Log.error(String(format: "IOHIDManagerOpen failed 0x%08X (Input Monitoring?)", result))
            return false
        }
        Log.info("remote HID started (seize=\(seize))")
        return true
    }

    func stop() {
        let wasConnected = isConnected
        for device in devices { close(device) }
        devices.removeAll()
        releaseAll()
        if let manager {
            IOHIDManagerRegisterDeviceMatchingCallback(manager, nil, nil)
            IOHIDManagerRegisterDeviceRemovalCallback(manager, nil, nil)
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        manager = nil
        if wasConnected { onConnectionChange?(false) }
    }

    private func attach(_ device: IOHIDDevice) {
        guard !devices.contains(where: { $0 == device }) else { return }
        let usagePage = IOHIDDeviceGetProperty(device, kIOHIDPrimaryUsagePageKey as CFString) as? Int ?? -1
        // Never seize the 0x20 interfaces: they carry the radio / mic enable the voice path needs.
        let wantSeize = seized && usagePage != 0x20
        var result = IOHIDDeviceOpen(device, IOOptionBits(wantSeize ? kIOHIDOptionsTypeSeizeDevice
                                                                    : kIOHIDOptionsTypeNone))
        if result != kIOReturnSuccess && wantSeize {
            Log.info(String(format: "seize refused (0x%08X), opening shared", result))
            result = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        guard result == kIOReturnSuccess else {
            Log.error(String(format: "IOHIDDeviceOpen failed 0x%08X", result))
            return
        }
        IOHIDDeviceRegisterInputValueCallback(device, { context, _, _, value in
            guard let context else { return }
            Unmanaged<RemoteHID>.fromOpaque(context).takeUnretainedValue().handle(value)
        }, Unmanaged.passUnretained(self).toOpaque())
        IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        let wasConnected = isConnected
        devices.append(device)
        let product = IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? Int ?? 0
        Log.info(String(format: "remote interface attached product=0x%04X page=0x%02X seized=%d",
                        product, max(usagePage, 0), wantSeize ? 1 : 0))
        if !wasConnected { onConnectionChange?(true) }
    }

    private func detach(_ device: IOHIDDevice) {
        guard devices.contains(where: { $0 == device }) else { return }
        devices.removeAll { $0 == device }
        // The device is gone; just unhook it (closing a removed device is harmless but pointless).
        IOHIDDeviceRegisterInputValueCallback(device, nil, nil)
        IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        if devices.isEmpty {
            releaseAll()
            Log.info("remote disconnected")
            onConnectionChange?(false)
        }
    }

    private func close(_ device: IOHIDDevice) {
        IOHIDDeviceRegisterInputValueCallback(device, nil, nil)
        IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    /// Forget every held button without emitting ups (the caller resets the gesture engine).
    private func releaseAll() { held.removeAll() }

    private func handle(_ value: IOHIDValue) {
        let element = IOHIDValueGetElement(value)
        let page = IOHIDElementGetUsagePage(element)
        let usage = IOHIDElementGetUsage(element)
        guard let control = RemoteControl.fromHID(usagePage: page, usage: usage) else { return }
        let key = UInt64(page) << 32 | UInt64(usage)
        let down = IOHIDValueGetIntegerValue(value) != 0
        var set = held[control] ?? []
        let wasDown = !set.isEmpty
        if down { set.insert(key) } else { set.remove(key) }
        held[control] = set
        let isDown = !set.isEmpty
        if isDown != wasDown { onButton?(control, isDown) }
    }
}
