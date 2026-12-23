import MacPrefCore

struct MaintenanceResult {
    struct Backup: Hashable {
        let id: String
        let system: Bool

        func actionTitle(multiple: Bool) -> String {
            if multiple { return system ? L10n.tr("查看系统文件备份") : L10n.tr("查看个人文件备份") }
            return L10n.tr("查看备份")
        }
    }

    enum Status: Equatable {
        case completed, needsReview, failed, skipped

        var title: String {
            switch self {
            case .completed: return L10n.tr("已完成")
            case .needsReview: return L10n.tr("需检查")
            case .failed: return L10n.tr("失败")
            case .skipped: return L10n.tr("未执行")
            }
        }
    }

    struct Step {
        var title: String? = nil
        let status: Status
        var messages: [String] = []
        var backup: Backup? = nil
    }

    let title: String
    let steps: [Step]
    var nextStep: String? = nil

    var backups: [Backup] { steps.compactMap(\.backup) }

    var needsAttention: Bool {
        nextStep != nil || steps.contains { $0.status == .needsReview || $0.status == .failed }
    }

    var detail: String {
        let sections = steps.map { step in
            let status = [step.title, step.status.title].compactMap(\.self).joined(separator: " · ")
            return ([status] + step.messages).joined(separator: "\n")
        }
        return (sections + [nextStep].compactMap(\.self)).joined(separator: "\n\n")
    }
}

extension MaintenanceResult.Step {
    init(_ result: Result<MaintenanceOutcome, Error>, title: String? = nil, system: Bool = false) {
        switch result {
        case .success(let outcome):
            self.init(title: title, status: outcome.warnings.isEmpty ? .completed : .needsReview,
                      messages: outcome.warnings,
                      backup: outcome.recordID.map { .init(id: $0, system: system) })
        case .failure(let error) where error is CancellationError:
            self.init(title: title, status: .skipped)
        case .failure(let error):
            self.init(title: title, status: .failed, messages: [error.localizedDescription])
        }
    }
}
