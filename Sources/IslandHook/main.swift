import Foundation
import IslandCore

// island-hook: the command Claude Code's hooks run. Everything it does is in AgentHookRunner; any trouble is no output and exit 0.
signal(SIGPIPE, SIG_IGN)
let result = AgentHookRunner.run(arguments: Array(CommandLine.arguments.dropFirst()), stdin: AgentHookRunner.readInput())
if let output = result.stdout { try? FileHandle.standardOutput.write(contentsOf: output) }
exit(result.exitCode)
