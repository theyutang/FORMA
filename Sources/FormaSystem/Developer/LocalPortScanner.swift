import Darwin
import FormaCore
import Foundation

public enum PortProcessSafetyPolicy {
    public struct SafetyVerdict: Sendable, Equatable {
        public let isProtected: Bool
        public let reason: String?

        public init(isProtected: Bool, reason: String?) {
            self.isProtected = isProtected
            self.reason = reason
        }
    }

    public static func evaluate(
        pid: Int32,
        userID: UInt32,
        realUserID: UInt32? = nil,
        executablePath: String? = nil,
        currentPID: Int32 = getpid(),
        currentUID: UInt32 = getuid()
    ) -> SafetyVerdict {
        if pid <= 100 {
            return SafetyVerdict(isProtected: true, reason: "系统核心守护进程 (PID <= 100)")
        }
        if pid == currentPID {
            return SafetyVerdict(isProtected: true, reason: "FORMA 当前自身进程")
        }
        if userID == 0 || realUserID == 0 {
            return SafetyVerdict(isProtected: true, reason: "Root 特权进程受保护")
        }
        if userID != currentUID {
            return SafetyVerdict(isProtected: true, reason: "非当前登录用户进程 (UID \(userID))")
        }
        if let realUID = realUserID, realUID != currentUID {
            return SafetyVerdict(isProtected: true, reason: "非当前登录用户进程 (RUID \(realUID))")
        }
        if let path = executablePath,
           path.hasPrefix("/System/") || path.hasPrefix("/usr/libexec/") || path.hasPrefix("/usr/sbin/") {
            return SafetyVerdict(isProtected: true, reason: "macOS 系统组件受保护")
        }
        return SafetyVerdict(isProtected: false, reason: nil)
    }

    public static func validateTerminationRequest(
        pid: Int32,
        liveUserID: UInt32,
        liveRealUserID: UInt32,
        liveProcessName: String,
        liveExecutablePath: String? = nil,
        expectedProcessName: String?,
        currentPID: Int32 = getpid(),
        currentUID: UInt32 = getuid()
    ) throws {
        let verdict = evaluate(
            pid: pid,
            userID: liveUserID,
            realUserID: liveRealUserID,
            executablePath: liveExecutablePath,
            currentPID: currentPID,
            currentUID: currentUID
        )
        if verdict.isProtected {
            throw FormaError.invalidParameter(
                "安全拦截：禁止终止受保护进程 PID \(pid)（\(verdict.reason ?? "系统保护")）"
            )
        }

        if let expected = expectedProcessName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !expected.isEmpty,
           expected != liveProcessName {
            throw FormaError.invalidParameter(
                "PID \(pid) 当前进程名已变为「\(liveProcessName)」（原为「\(expected)」），已取消释放以防误杀"
            )
        }
    }
}

public enum LocalPortScanner {
    /// On-demand read-only scan of local TCP `LISTEN` sockets via Darwin `<libproc.h>`.
    /// Zero subprocess execution (`lsof` not spawned) and never invoked from background timers.
    public static func scanListeningTCPPorts() -> [ListeningPortEntry] {
        let currentPID = getpid()
        let currentUID = getuid()

        let estimatedBytes = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0)
        guard estimatedBytes > 0 else { return [] }

        let capacity = Int(estimatedBytes) / MemoryLayout<pid_t>.size + 64
        var pids = [pid_t](repeating: 0, count: capacity)
        let actualBytes = proc_listpids(
            UInt32(PROC_ALL_PIDS),
            0,
            &pids,
            Int32(capacity * MemoryLayout<pid_t>.size)
        )
        guard actualBytes > 0 else { return [] }

        let pidCount = min(pids.count, Int(actualBytes) / MemoryLayout<pid_t>.size)
        var seenKeys = Set<String>()
        var results: [ListeningPortEntry] = []

        for index in 0..<pidCount {
            let pid = pids[index]
            guard pid > 0 else { continue }

            guard let procMeta = readProcessMetadata(pid: pid) else { continue }
            let fdBytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            guard fdBytes > 0 else { continue }

            let fdCapacity = Int(fdBytes) / MemoryLayout<proc_fdinfo>.size + 16
            var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: fdCapacity)
            let gotFDBytes = proc_pidinfo(
                pid,
                PROC_PIDLISTFDS,
                0,
                &fds,
                Int32(fdCapacity * MemoryLayout<proc_fdinfo>.size)
            )
            guard gotFDBytes > 0 else { continue }

            let fdCount = min(fds.count, Int(gotFDBytes) / MemoryLayout<proc_fdinfo>.size)
            let safety = PortProcessSafetyPolicy.evaluate(
                pid: pid,
                userID: procMeta.uid,
                realUserID: procMeta.ruid,
                executablePath: procMeta.executablePath,
                currentPID: currentPID,
                currentUID: currentUID
            )

            for fdIdx in 0..<fdCount where fds[fdIdx].proc_fdtype == PROX_FDTYPE_SOCKET {
                var sockInfo = socket_fdinfo()
                let gotSock = proc_pidfdinfo(
                    pid,
                    fds[fdIdx].proc_fd,
                    PROC_PIDFDSOCKETINFO,
                    &sockInfo,
                    Int32(MemoryLayout<socket_fdinfo>.size)
                )
                guard gotSock == MemoryLayout<socket_fdinfo>.size,
                      sockInfo.psi.soi_kind == SOCKINFO_TCP,
                      sockInfo.psi.soi_proto.pri_tcp.tcpsi_state == TSI_S_LISTEN
                else {
                    continue
                }

                let tcpIn = sockInfo.psi.soi_proto.pri_tcp.tcpsi_ini
                let rawPort = UInt16(truncatingIfNeeded: tcpIn.insi_lport)
                let port = UInt16(bigEndian: rawPort)
                guard port > 0 else { continue }

                let (protoLabel, bindAddress) = decodeBindEndpoint(tcpIn)
                let dedupKey = "\(pid):\(port):\(protoLabel):\(bindAddress)"
                guard seenKeys.insert(dedupKey).inserted else { continue }

                results.append(
                    ListeningPortEntry(
                        id: dedupKey,
                        port: port,
                        protocolName: protoLabel,
                        bindAddress: bindAddress,
                        pid: pid,
                        processName: procMeta.name,
                        userID: procMeta.uid,
                        isProtectedSystemProcess: safety.isProtected,
                        protectionReason: safety.reason
                    )
                )
            }
        }

        return results.sorted { lhs, rhs in
            if lhs.port != rhs.port {
                return lhs.port < rhs.port
            }
            return lhs.pid < rhs.pid
        }
    }

    /// Sends gentle `SIGTERM` after re-validating PID ownership, UID, system protection, and process name.
    public static func terminateListeningProcess(pid: Int32, expectedProcessName: String?) throws {
        guard pid > 0 else {
            throw FormaError.invalidParameter("无效的进程 PID：\(pid)")
        }
        guard let liveMeta = readProcessMetadata(pid: pid) else {
            throw FormaError.hardwareIOFailed(
                component: "LocalPort",
                code: ESRCH,
                message: "进程 PID \(pid) 已退出或不可访问"
            )
        }

        try PortProcessSafetyPolicy.validateTerminationRequest(
            pid: pid,
            liveUserID: liveMeta.uid,
            liveRealUserID: liveMeta.ruid,
            liveProcessName: liveMeta.name,
            liveExecutablePath: liveMeta.executablePath,
            expectedProcessName: expectedProcessName
        )

        if Darwin.kill(pid, SIGTERM) != 0 {
            let err = errno
            let msg = String(cString: strerror(err))
            throw FormaError.hardwareIOFailed(
                component: "LocalPort",
                code: err,
                message: "发送 SIGTERM 失败（PID \(pid)）：\(msg)"
            )
        }
    }

    // MARK: - Private libproc Helpers

    private struct ProcessMetadata {
        let name: String
        let executablePath: String?
        let uid: UInt32
        let ruid: UInt32
    }

    private static func readProcessMetadata(pid: Int32) -> ProcessMetadata? {
        var bsdInfo = proc_bsdinfo()
        let got = proc_pidinfo(
            pid,
            PROC_PIDTBSDINFO,
            0,
            &bsdInfo,
            Int32(MemoryLayout<proc_bsdinfo>.size)
        )
        guard got == MemoryLayout<proc_bsdinfo>.size else {
            return nil
        }

        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let pathLen = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
        let resolvedName: String
        let resolvedExecPath: String?
        if pathLen > 0 {
            let fullPath = decodeNullTerminatedUTF8(pathBuffer)
            resolvedExecPath = fullPath.isEmpty ? nil : fullPath
            let last = URL(fileURLWithPath: fullPath).lastPathComponent
            resolvedName = last.isEmpty ? decodeCommName(bsdInfo) : last
        } else {
            resolvedExecPath = nil
            resolvedName = decodeCommName(bsdInfo)
        }

        return ProcessMetadata(
            name: resolvedName,
            executablePath: resolvedExecPath,
            uid: bsdInfo.pbi_uid,
            ruid: bsdInfo.pbi_ruid
        )
    }

    /// Safely decodes fixed-size C char tuples (`pbi_name` / `pbi_comm`) strictly within tuple byte bounds,
    /// even when all `MAXCOMLEN` bytes are non-null.
    public static func decodeFixedCCharBytes(_ bytes: some Sequence<UInt8>) -> String {
        let prefix = bytes.prefix { $0 != 0 }
        return String(decoding: prefix, as: UTF8.self)
    }

    private static func decodeCommName(_ info: proc_bsdinfo) -> String {
        let nameStr = withUnsafeBytes(of: info.pbi_name) { rawBuffer in
            decodeFixedCCharBytes(rawBuffer)
        }
        if !nameStr.isEmpty {
            return nameStr
        }
        return withUnsafeBytes(of: info.pbi_comm) { rawBuffer in
            decodeFixedCCharBytes(rawBuffer)
        }
    }

    private static func decodeBindEndpoint(_ ini: in_sockinfo) -> (protocolName: String, bindAddress: String) {
        let vflag = Int32(ini.insi_vflag)
        if (vflag & INI_IPV6) != 0 {
            var addr6 = ini.insi_laddr.ina_6
            let isWildcard = withUnsafeBytes(of: &addr6) { rawBytes in
                rawBytes.allSatisfy { $0 == 0 }
            }
            if isWildcard {
                return ("TCP6", "*")
            }
            var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            let converted = withUnsafePointer(to: &addr6) { ptr in
                inet_ntop(AF_INET6, ptr, &buf, socklen_t(buf.count))
            }
            let text = converted != nil ? decodeNullTerminatedUTF8(buf) : "::"
            return ("TCP6", text)
        }

        var addr4 = ini.insi_laddr.ina_46.i46a_addr4
        if addr4.s_addr == 0 {
            return ("TCP", "*")
        }
        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        let converted = withUnsafePointer(to: &addr4) { ptr in
            inet_ntop(AF_INET, ptr, &buf, socklen_t(buf.count))
        }
        let text = converted != nil ? decodeNullTerminatedUTF8(buf) : "0.0.0.0"
        return ("TCP", text)
    }

    private static func decodeNullTerminatedUTF8(_ buffer: [CChar]) -> String {
        String(
            decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) },
            as: UTF8.self
        )
    }
}
