import Foundation

@main
struct StatusSmoke {
    static func main() async throws {
        // No subprocesses, network requests, server changes or cache writes.
        let local = LMStatusCollector(commandRunner: { path, arguments in
            if path == "/usr/bin/memory_pressure" {
                return Data("System-wide memory free percentage: 32%".utf8)
            }
            precondition(arguments.suffix(2) == ["ps", "--json"])
            return Data(#"[{"type":"llm","modelKey":"local","status":"generating","queued":2,"contextLength":65536,"maxContextLength":262144}]"#.utf8)
        })
        let remote = LMStatusCollector(sshTarget: "neural", commandRunner: { path, arguments in
            precondition(path == "/usr/bin/ssh")
            precondition(arguments.contains("neural"))
            precondition(arguments.contains("BatchMode=yes"))
            precondition(arguments.contains("StrictHostKeyChecking=yes"))
            if arguments.last == "/usr/bin/memory_pressure" {
                return Data("System-wide memory free percentage: 8%".utf8)
            }
            precondition(arguments.last?.contains("ps --json") == true)
            return Data(#"[{"type":"llm","modelKey":"remote","status":"idle","queued":0,"contextLength":524288,"maxContextLength":1048576},{"type":"llm","modelKey":"unknown"}]"#.utf8)
        })
        let a = await local.collect()
        let b = await remote.collect()
        precondition(a.primaryModelStatus?.queueLabel == "2")
        precondition(a.primaryModelStatus?.contextFraction == 0.25)
        precondition(a.memory?.pressure == "normal")
        precondition(b.primaryModelStatus?.modelKey == "remote")
        precondition(b.primaryModelStatus?.queueLabel == "0")
        precondition(b.primaryModelStatus?.contextFraction == 0.5)
        precondition(b.memory?.pressure == "critical")
        precondition(b.models.last?.queueLabel == "Unknown")
        precondition(b.models.last?.contextFraction == nil)

        let offline = LMStatusCollector(sshTarget: "neural", commandRunner: { _, _ in
            throw NSError(domain: "fixture", code: 1)
        })
        let failed = await offline.collect()
        precondition(!failed.lmStudioReachable && failed.memory == nil)
        precondition(a.lmStudioReachable)
        let noModel = await LMStatusCollector(sshTarget: "neural", commandRunner: { _, arguments in
            if arguments.last == "/usr/bin/memory_pressure" {
                throw NSError(domain: "fixture", code: 2)
            }
            return Data("[]".utf8)
        }).collect()
        precondition(noModel.lmStudioReachable && noModel.models.isEmpty && noModel.memory == nil)

        precondition(!LMStatusCollector.validSSHTarget("-oProxyCommand=bad"))
        precondition(!LMStatusCollector.validSSHTarget("host; echo hi"))
        precondition(LMStatusCollector.validSSHTarget("user@neural.local"))
        let dashboard = LMStatusDashboard(local: a, neural: b, neuralTarget: "neural")
        let encoded = try JSONEncoder().encode(dashboard)
        let decoded = try JSONDecoder().decode(LMStatusDashboard.self, from: encoded)
        precondition(decoded == dashboard)
        print("Two-host status smoke checks passed")
    }
}
