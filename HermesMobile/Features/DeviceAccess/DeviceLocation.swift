import CoreLocation
import Foundation

struct DeviceFix: Equatable, Sendable {
    let latitude: Double
    let longitude: Double
    let accuracy: Double
    let date: Date
}

protocol DeviceLocation: DeviceSource {
    func current() async -> DeviceFix?
}

@MainActor final class CoreLocationSource: NSObject, DeviceLocation, CLLocationManagerDelegate {
    private static let limit: Duration = .seconds(15)
    private static let freshness: TimeInterval = 60

    private lazy var manager = {
        let manager = CLLocationManager()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        return manager
    }()
    private var asking: [CheckedContinuation<Void, Never>] = []
    private var finding: [CheckedContinuation<DeviceFix?, Never>] = []
    private var expiry: Task<Void, Never>?

    nonisolated override init() { super.init() }

    nonisolated var permission: DevicePermission {
        switch CLLocationManager().authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse: .granted
        case .notDetermined: .notAsked
        default: .refused
        }
    }

    func requestPermission() async -> Bool {
        if permission == .notAsked {
            await withCheckedContinuation {
                asking.append($0)
                manager.requestWhenInUseAuthorization()
            }
        }
        return permission == .granted
    }

    func current() async -> DeviceFix? {
        if let last = manager.location, -last.timestamp.timeIntervalSinceNow < Self.freshness { return DeviceFix(last) }
        return await withCheckedContinuation {
            finding.append($0)
            guard finding.count == 1 else { return }
            manager.requestLocation()
            expiry = Task {
                try? await Task.sleep(for: Self.limit)
                guard !Task.isCancelled else { return }
                manager.stopUpdatingLocation()
                finish(nil)
            }
        }
    }

    private func finish(_ fix: DeviceFix?) {
        expiry?.cancel()
        let waiting = finding
        finding = []
        waiting.forEach { $0.resume(returning: fix) }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard manager.authorizationStatus != .notDetermined else { return }
        MainActor.assumeIsolated {
            let waiting = asking
            asking = []
            waiting.forEach { $0.resume() }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let fix = locations.last.map(DeviceFix.init)
        MainActor.assumeIsolated { finish(fix) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        MainActor.assumeIsolated { finish(nil) }
    }
}

private extension DeviceFix {
    init(_ location: CLLocation) {
        self.init(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude,
                  accuracy: location.horizontalAccuracy, date: location.timestamp)
    }
}

struct DeviceLocationAnswers: Sendable {
    let location: any DeviceLocation
    var timeZone = TimeZone.current

    func current() async -> DeviceAccessAnswer {
        guard let fix = await location.current() else { return .unavailable("The iPhone could not find its location right now.") }
        return .succeeded(["latitude": .number(fix.latitude), "longitude": .number(fix.longitude),
                           "accuracy_meters": .number(fix.accuracy.rounded()),
                           "timestamp": .string(DeviceTime.string(fix.date, in: timeZone))])
    }
}
