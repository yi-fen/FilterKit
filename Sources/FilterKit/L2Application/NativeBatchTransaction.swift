import Foundation

/// Executes a group of Native deployments as one compensating transaction.
/// A receipt marked as pre-existing is never removed during rollback.
struct NativeBatchTransaction {
    static func execute<Item, Receipt>(
        _ items: [Item],
        deploy: (Item) throws -> Receipt,
        isNew: (Receipt) -> Bool,
        rollback: (Receipt) throws -> Void
    ) throws -> [Receipt] {
        var receipts: [Receipt] = []
        do {
            for item in items {
                receipts.append(try deploy(item))
            }
            return receipts
        } catch {
            let primaryFailure = error.localizedDescription
            var rollbackFailures: [String] = []
            for receipt in receipts.reversed() where isNew(receipt) {
                do { try rollback(receipt) }
                catch { rollbackFailures.append(error.localizedDescription) }
            }
            if rollbackFailures.isEmpty {
                throw PluginInstallError.commandFailed(
                    "批次部署失败，已回滚本批次此前成功发布的组件：\(primaryFailure)")
            }
            throw PluginInstallError.commandFailed(
                "批次部署失败：\(primaryFailure)；部分组件回滚失败：\(rollbackFailures.joined(separator: "；"))。请检查 ElleKit 插件目录。")
        }
    }
}
