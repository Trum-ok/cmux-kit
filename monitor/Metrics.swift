import Darwin
import Foundation

private let host = mach_host_self()

func ticks() throws -> [UInt32] {
    var cpu = host_cpu_load_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: cpu) / MemoryLayout<integer_t>.size)
    let status = withUnsafeMutablePointer(to: &cpu) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
        }
    }
    guard status == KERN_SUCCESS else { throw Failure.statistics }
    let (user, system, idle, nice) = cpu.cpu_ticks
    return [user, system, idle, nice]
}

func reading(_ previous: inout [UInt32]) throws -> String {
    let current = try ticks()
    let delta = zip(current, previous).map { Double($0 &- $1) }
    let total = delta.reduce(0, +)
    let busy = total - delta[Int(CPU_STATE_IDLE)]
    var vm = vm_statistics64_data_t()
    var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: vm) / MemoryLayout<integer_t>.size)
    let status = withUnsafeMutablePointer(to: &vm) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            host_statistics64(host, HOST_VM_INFO64, $0, &count)
        }
    }
    guard status == KERN_SUCCESS else { throw Failure.statistics }
    previous = current
    let used = Double(vm.wire_count) + Double(vm.internal_page_count)
             - Double(vm.purgeable_count) + Double(vm.compressor_page_count)
    let ram = 100 * used * Double(vm_kernel_page_size) / Double(ProcessInfo.processInfo.physicalMemory)
    let cpu = 100 * busy / max(1, total)
    return "\(Int(cpu.rounded(.toNearestOrEven))),\(Int(min(100, max(0, ram)).rounded(.toNearestOrEven)))"
}
