import AgentVM
import Foundation

enum CommandResultFixture {
    static func make(exitCode: Int32) -> CommandResult {
        CommandResult(exitCode: exitCode, output: "x", seconds: 0.1)
    }
}
