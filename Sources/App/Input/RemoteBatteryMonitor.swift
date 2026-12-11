//
//  RemoteBatteryMonitor.swift — the Siri Remote's battery level (main thread).
//
//  macOS doesn't publish the remote's battery in the IORegistry (no "BatteryPercent" on any of
//  its services, checked on the A2854 / macOS 27), but the remote exposes the standard BLE
//  Battery Service (0x180F): Battery Level (0x2A19, percent) and Battery Power State (0x2A1A,
//  charging bits). CoreBluetooth can attach to the already-connected remote without pairing.
//  Needs the Bluetooth permission (NSBluetoothAlwaysUsageDescription), asked once.
//
//  Read on connect, then the level characteristic notifies; it is also re-read every 5 minutes.
//
import CoreBluetooth
import Foundation

final class RemoteBatteryMonitor: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    /// Latest reading, nil when unknown (not connected / no permission).
    var onUpdate: ((RemoteBattery?) -> Void)?

    private static let batteryService = CBUUID(string: "180F")
    private static let levelCharacteristic = CBUUID(string: "2A19")
    private static let powerStateCharacteristic = CBUUID(string: "2A1A")
    private static let refreshInterval: TimeInterval = 300

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var levelChar: CBCharacteristic?
    private var powerChar: CBCharacteristic?
    private var timer: Timer?
    private var percent: Int?
    private var charging: Bool?
    private var wanted = false
    /// Identifiers of the remote (IORegistry PhysicalDeviceUniqueID == CoreBluetooth identifier).
    private var remoteIDs: Set<UUID> = []
    /// Retries while the battery service isn't visible yet (it can lag the HID connection).
    private static let retryDelays: [TimeInterval] = [2, 5, 15]
    private var retryIndex = 0
    private var retryWork: DispatchWorkItem?

    /// The remote's HID side connected / disconnected. `ids` are its PhysicalDeviceUniqueIDs.
    func remoteConnected(_ connected: Bool, ids: Set<UUID>) {
        wanted = connected
        remoteIDs = ids
        if connected {
            if central == nil {
                central = CBCentralManager(delegate: self, queue: .main)
            } else {
                attach()
            }
            startTimer()
        } else {
            detach()
            timer?.invalidate()
            timer = nil
            publish(nil, nil)
        }
    }

    func stop() {
        remoteConnected(false, ids: [])
        central = nil
    }

    // MARK: Central

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            attach()
        case .unauthorized:
            Log.error("battery: Bluetooth permission not granted")
            publish(nil, nil)
        default:
            peripheral = nil
            publish(nil, nil)
        }
    }

    private func attach() {
        guard wanted, let central, central.state == .poweredOn else { return }
        if let peripheral, peripheral.state == .connected {
            refresh()
            return
        }
        let candidates = central.retrieveConnectedPeripherals(withServices: [Self.batteryService])
        // Prefer the exact remote; fall back to Apple's remote name if the IDs aren't known.
        let match = candidates.first { remoteIDs.contains($0.identifier) }
            ?? candidates.first { $0.name == "Remote Controller" }
        guard let match else {
            Log.info("battery: remote not found among \(candidates.count) BLE battery devices")
            scheduleRetry()
            return
        }
        cancelRetry()
        peripheral = match
        match.delegate = self
        central.connect(match)
    }

    private func scheduleRetry() {
        guard retryWork == nil, retryIndex < Self.retryDelays.count else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.retryWork = nil
            self?.attach()
        }
        retryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.retryDelays[retryIndex], execute: work)
        retryIndex += 1
    }

    private func cancelRetry() {
        retryWork?.cancel()
        retryWork = nil
        retryIndex = 0
    }

    private func detach() {
        cancelRetry()
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        peripheral = nil
        levelChar = nil
        powerChar = nil
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([Self.batteryService])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        Log.error("battery: connect failed \(error?.localizedDescription ?? "")")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        guard peripheral == self.peripheral else { return }
        self.peripheral = nil
        levelChar = nil
        powerChar = nil
    }

    // MARK: Peripheral

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.batteryService }) else { return }
        peripheral.discoverCharacteristics([Self.levelCharacteristic, Self.powerStateCharacteristic], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        // Without a power-state characteristic the charging state is "not charging", not unknown.
        if !(service.characteristics ?? []).contains(where: { $0.uuid == Self.powerStateCharacteristic }) {
            charging = false
        }
        for c in service.characteristics ?? [] {
            if c.uuid == Self.levelCharacteristic {
                levelChar = c
                if c.properties.contains(.notify) { peripheral.setNotifyValue(true, for: c) }
            } else if c.uuid == Self.powerStateCharacteristic {
                powerChar = c
            }
        }
        refresh()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let data = characteristic.value else { return }
        let bytes = [UInt8](data)
        if characteristic.uuid == Self.levelCharacteristic {
            publish(BatteryParsing.level(bytes), charging)
        } else if characteristic.uuid == Self.powerStateCharacteristic {
            // Bits that say "unknown" count as not charging, so the reading becomes complete.
            publish(percent, BatteryParsing.isCharging(powerState: bytes) ?? false)
        }
    }

    // MARK: Helpers

    private func refresh() {
        guard let peripheral, peripheral.state == .connected else { attach(); return }
        if let levelChar { peripheral.readValue(for: levelChar) }
        if let powerChar { peripheral.readValue(for: powerChar) }
    }

    private func startTimer() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in self?.refresh() }
        t.tolerance = 30
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func publish(_ percent: Int?, _ charging: Bool?) {
        if let percent, percent != self.percent || charging != self.charging {
            Log.info("battery: \(percent)%\(charging == true ? " charging" : "")")
        }
        self.percent = percent
        self.charging = charging
        onUpdate?(percent.map { RemoteBattery(percent: $0, charging: charging) })
    }
}
