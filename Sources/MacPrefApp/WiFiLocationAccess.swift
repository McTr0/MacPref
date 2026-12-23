import Combine
import CoreLocation
import Foundation
import MacPrefCore

@MainActor
final class WiFiLocationAccess: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var status: CLAuthorizationStatus
    private let manager: CLLocationManager?
    private var requestedThisSession = false
    var isAuthorized: Bool { status == .authorizedAlways }
    var statusTitle: String {
        switch status {
        case .notDetermined: return L10n.tr("未请求")
        case .denied: return L10n.tr("未授权")
        case .restricted: return L10n.tr("受系统限制")
        case .authorizedAlways: return L10n.tr("已允许")
        default: return L10n.tr("未知")
        }
    }

    init(fixture: Bool) {
        let manager = fixture ? nil : CLLocationManager()
        self.manager = manager; status = manager?.authorizationStatus ?? .notDetermined
        super.init()
        manager?.delegate = self
    }

    func requestOnFirstVisit() {
        if !requestedThisSession { request() }
    }
    func request() {
        guard let manager, manager.authorizationStatus == .notDetermined else { return }
        requestedThisSession = true
        manager.requestWhenInUseAuthorization()
    }
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let value = manager.authorizationStatus
        Task { @MainActor [weak self] in
            guard let self else { return }
            if requestedThisSession && value == .denied { PermissionIntro.wifiLocation.acknowledge() }
            status = value
        }
    }
    // No location updates or coordinate requests are made. Authorization is
    // needed because macOS protects Wi-Fi network identities as location data.
}
