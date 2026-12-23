# Dependencies and assets

MacPref uses Swift Package Manager with local targets. No external Swift package, prebuilt framework or downloaded runtime is part of the app.

| Component | Source and purpose |
| --- | --- |
| SwiftUI, AppKit, Combine | Native windows, controls, app lookup and state |
| Foundation, Darwin, SQLite, CryptoKit | File handling, storage, database backups and integrity checks |
| CoreWLAN, CoreLocation, SecurityFoundation | Saved Wi-Fi profiles, access status and network authorization |
| ApplicationServices, Carbon, ServiceManagement, Security | Accessibility, input sources, service status and app identity |
| JavaScriptCore | Runs local feature programs shipped in [FeaturePackages](Sources/MacPrefCore/FeaturePackages) |

Apple supplies the system frameworks. The [package manifest](Package.swift) defines the app, one-shot helper, fixtures and tests. Some operations use system tools and nonpublic macOS behavior. See [Security](SECURITY.md) for limits.

The app icon is drawn by [a Swift script](scripts/make-icon.swift). README images show the MacPref interface with example data. System icons shown inside these screenshots come from macOS. No third-party application icons are bundled as standalone app assets.

Building and testing use Apple developer tools and system shell utilities. The optional source export uses Git and the Python 3 standard library. CI uses GitHub's checkout and artifact actions, pinned to commits and monitored by Dependabot.
