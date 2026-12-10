import Foundation
import ServiceManagement

/// 薄封装，便于在视图中统一调用且不直接依赖 ServiceManagement 类型
enum SMAppServiceProxy {
    static var status: SMAppService.Status {
        SMAppService.mainApp.status
    }

    static func register() throws {
        try SMAppService.mainApp.register()
    }

    static func unregister() throws {
        try SMAppService.mainApp.unregister()
    }
}