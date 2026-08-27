import { Command } from "commander";
import { parseCmdline } from "@deepseek-ai/dsh-cmdline";

const name = "cli-memory-startup";
const inject = ["cmdlineArgs"];
const CLI_STARTUP_SERVICE = "cliStartup";

function cliCommand() {
	return new Command()
		.name("dsh --profile cli")
		.description("命令行对话（带记忆）：首次新建会话，-s <id> 续接")
		.helpOption("-h, --help", "show this help")
		.option("-s, --session <id>", "续接指定 session id（保留之前的对话记忆）")
		.argument("[task...]", "the task text; multiple words are joined by spaces")
		.addHelpText("after", `
Examples:
  dsh --profile cli "你的问题"                  # 新建记忆会话，末尾打印 session id
  dsh --profile cli -s <id> "接着上次继续"      # 续接该会话（带记忆）
`);
}

function apply(ctx) {
	const program = cliCommand();
	program.action(() => {
		const task = program.args.join(" ");
		if (task.trim() === "") {
			program.error('error: a task is required, for example: dsh --profile cli "run the tests"');
		}
		const opts = program.opts();
		ctx.provide(CLI_STARTUP_SERVICE, { task, sessionId: (opts.session || "").trim() });
	});
	parseCmdline(ctx, program);
}

export { CLI_STARTUP_SERVICE, apply, inject, name };
