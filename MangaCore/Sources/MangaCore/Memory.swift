import Foundation
#if os(iOS)
import os
#endif

/// 확장 프로세스가 쓰는 메모리(MB). iPhone에서 한계에 얼마나 가까운지 보는 데 쓴다.
enum Memory {
    /// 시스템이 이 확장을 종료하기까지 남은 메모리가 넉넉한지. Mac에는 이런 한도가 없다.
    static var isTight: Bool {
        #if os(iOS)
        let left = os_proc_available_memory()
        return left > 0 && left < 50 << 20
        #else
        return false
        #endif
    }

    static func report() -> [String: Int] {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        guard status == KERN_SUCCESS else { return [:] }
        var result = ["now": Int(info.phys_footprint >> 20), "peak": Int(info.ledger_phys_footprint_peak >> 20)]
        #if os(iOS)
        result["left"] = os_proc_available_memory() >> 20
        #endif
        return result
    }
}
