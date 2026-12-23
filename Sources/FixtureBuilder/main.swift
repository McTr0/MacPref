import Foundation
import TestFixtures

do {
    let fixture = try FixtureContainer()
    try fixture.seedPreview(); fixture.keep = true
    print(fixture.environment.home.path)
} catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
