import Darwin
import Foundation
import MacPrefCore

let response: PrivilegedResponse
do {
    guard geteuid() == 0, CommandLine.arguments.count == 2,
          CommandLine.arguments[1].count <= 2 * 1024 * 1024,
          let data = Data(base64Encoded: CommandLine.arguments[1]) else { throw MaintenanceFailure(L10n.tr("无效的系统维护请求。")) }
    let request = try JSONDecoder().decode(PrivilegedRequest.self, from: data)
    if let language = request.language { L10n.configure(language: language) }
    guard request.userID >= 501, let entry = getpwuid(request.userID) else { throw MaintenanceFailure(L10n.tr("用户身份无效。")) }
    let home = URL(fileURLWithPath: String(cString: entry.pointee.pw_dir))
    let environment = try MaintenanceEnvironment(home: home, uid: request.userID)
    let service = BackgroundService(environment)
    switch request.action {
    case .quarantine: response = PrivilegedResponse(outcome: try service.quarantine(request.items, system: true))
    case .restore:
        guard let id = request.recordID else { throw MaintenanceFailure(L10n.tr("缺少恢复记录。")) }
        response = PrivilegedResponse(outcome: try service.restore(id, system: true))
    }
} catch { response = PrivilegedResponse(error: error.localizedDescription) }
if let data = try? JSONEncoder().encode(response) { FileHandle.standardOutput.write(data) }
