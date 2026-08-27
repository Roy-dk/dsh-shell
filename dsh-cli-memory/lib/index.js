import { randomUUID } from "node:crypto";
import z from "@deepseek-ai/schemastery";
import { installModelSelection } from "@deepseek-ai/dsh-agent";
import { createUserMessage } from "@deepseek-ai/dsh-llm";
import { SessionId } from "@deepseek-ai/dsh-session";

const name = "cli-memory-runner";
const inject = ["agentDefaultModel", "agents", "sessions", "cliStartup"];

const Config = z.object({
	task: z.string().required(),
	sessionId: z.string().default("")
});

const internals = { stdout: process.stdout, stderr: process.stderr };

function summarize(events, firstSeq) {
	let started = false;
	let text = "";
	let reason;
	for (const event of events) {
		if (event.seq < firstSeq) continue;
		if (event.type === "turn/start") {
			started = true;
			continue;
		}
		if (!started) continue;
		if (event.type === "assistant/message") {
			const joined = event.data.message.content.filter((block) => block.type === "text").map((block) => block.text).join("");
			if (joined !== "") text = joined;
		}
		if (event.type === "turn/end") reason = event.data.reason;
	}
	return { text, reason };
}

function fail(io, error) {
	io.stderr.write(`dsh: ${error instanceof Error ? error.message : String(error)}\n`);
	io.exit(1);
}

async function run(ctx, config, io) {
	await ctx.get("loader")?.await();
	const agents = ctx.get("agents");
	const defaultModel = ctx.get("agentDefaultModel");
	const sessions = ctx.get("sessions");
	if (agents === void 0 || defaultModel === void 0 || sessions === void 0) return;

	const selection = defaultModel.currentSelection();
	const agentOptions = { provider: selection.provider, model: selection.model };
	const resumeId = config.sessionId;

	let agent;
	if (resumeId) {
		try {
			const handle = await agents.resume({
				resumeSessionId: SessionId(resumeId),
				agentOptions,
				// 更新工作目录为触发时的当前目录（用户在哪触发，就在哪干活）
				meta: { cwd: process.cwd() }
			});
			agent = handle.agent;
			// 尝试更新工作目录为触发时的当前目录（header.cwd 只读时静默忽略）
			try {
				if (agent.session?.meta) {
					agent.session.meta.cwd = process.cwd();
				}
			} catch { /* 只读元数据，忽略 */ }
		} catch (error) {
			io.stderr.write(`dsh: 会话续接失败（session id: ${resumeId}）\n`);
			io.stderr.write(`dsh:   ${error instanceof Error ? error.message : String(error)}\n`);
			io.stderr.write('dsh: 可去掉 -s 新建会话，或检查 id 是否正确。\n');
			io.exit(1);
			return;
		}
	} else {
		const handle = await agents.create({
			sessionId: SessionId(`session-${randomUUID()}`),
			meta: { cwd: process.cwd() },
			agentOptions,
			setup: (agentCtx) => {
				installModelSelection(agentCtx, {
					current: selection,
					assembled: void 0
				});
			}
		});
		agent = handle.agent;
	}

	await agent.whenIdle();
	const firstSeq = agent.session.seq;

	// ---- 流式输出：订阅会话事件，实时打印文本增量 ----
	let streamed = 0;
	const onEvent = (session, event) => {
		if (session !== agent.session) return;
		if (event.type === "assistant/chunk") {
			const chunk = event.data.chunk;
			if (chunk.type === "text-delta" && chunk.text) {
				streamed += chunk.text.length;
				io.stdout.write(chunk.text);
			}
		}
	};
	const off = ctx.on("session/event", onEvent);

	agent.followup(createUserMessage({
		content: [{ type: "text", text: config.task }],
		source: { kind: "user" }
	}));
	await agent.whenIdle();
	off?.();

	if (streamed > 0) io.stdout.write("\n");   // 流式输出的收尾换行
	await sessions.flush(agent.session);
	const outcome = summarize(agent.session.events, firstSeq);
	if (streamed === 0) io.stdout.write(outcome.text + "\n");   // 无流式内容时兜底打印
	if (!resumeId) {
		io.stdout.write(`\n[新会话 id] ${agent.session.id}\n下次续接：dsh --profile cli -s ${agent.session.id} "接着上次说"\n`);
	}
	io.exit(outcome.reason?.kind === "completed" ? 0 : 1);
}

function apply(ctx, config) {
	const exit = ctx.get("appExit");
	if (exit === void 0) throw new Error("cli-memory-runner: the launcher must provide ctx.appExit before the tree mounts");
	const io = { stdout: internals.stdout, stderr: internals.stderr, exit };
	run(ctx, config, io).catch((error) => {
		fail(io, error);
	});
}

export { Config, apply, inject, internals, name };
