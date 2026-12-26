import { closeSync, constants, lstatSync, openSync, readFileSync, realpathSync, statSync, writeSync } from "node:fs";
import { basename, dirname, resolve, sep } from "node:path";
import { tmpdir } from "node:os";
import { fileURLToPath } from "node:url";

const BRIDGE_VERSION = "dream-memory-bridge-v1";
const STATUS_TIMEOUT_MS = 2000;
const STATUS_MISSING = "dream status did not answer";
const REQUEST_NAME = "dream-memory-request.json";
const RESPONSE_NAME = "dream-memory-response.json";

type ExecResult = { stdout: string; stderr: string; code: number; killed?: boolean };
type ZodSchema = { optional(): ZodSchema };
type ZodBuilder = {
  object(shape: Record<string, ZodSchema>): unknown;
  string(): ZodSchema;
  number(): ZodSchema;
  array(item: ZodSchema): ZodSchema;
};
type MemoryRuntime = {
  status(): Promise<unknown>;
  search(query: string, options?: { limit?: number }): Promise<unknown>;
  save(item: Record<string, unknown>): Promise<unknown>;
};
type ExtensionContext = {
  cwd?: string;
  agent?: { kind?: string };
  memory?: MemoryRuntime;
  ui: { notify(message: string, type: "info" | "warning" | "error"): void };
};
type ExtensionApi = {
  on(event: string, handler: (event: { reason?: string } | undefined, ctx: ExtensionContext) => Promise<void>): void;
  registerCommand(
    name: string,
    command: { description: string; handler: (args: string, ctx: ExtensionContext) => Promise<void> },
  ): void;
  registerTool(tool: Record<string, unknown>): void;
  zod: ZodBuilder;
  exec(command: string, args: string[], options?: { cwd?: string; signal?: AbortSignal; timeout?: number }): Promise<ExecResult>;
};

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function textOf(value: unknown): string | undefined {
  return typeof value === "string" ? value : undefined;
}

function privateTempDir(dir: string): boolean {
  if (!basename(dir).startsWith("dream-memory-")) return false;
  const base = realpathSync(tmpdir());
  const real = realpathSync(dir);
  if (!real.startsWith(base + sep)) return false;
  const info = statSync(dir);
  if (!info.isDirectory() || (info.mode & 0o077) !== 0) return false;
  const uid = process.getuid?.();
  return uid === undefined || info.uid === uid;
}

function requestPath(encoded: string): string | undefined {
  let target: string;
  try {
    target = resolve(Buffer.from(encoded, "base64url").toString("utf8"));
  } catch {
    return undefined;
  }
  if (basename(target) !== REQUEST_NAME || !privateTempDir(target)) return undefined;
  const info = lstatSync(target);
  if (!info.isFile() || info.size > 2_000_000 || (info.mode & 0o077) !== 0) return undefined;
  const uid = process.getuid?.();
  if (uid !== undefined && info.uid !== uid) return undefined;
  return target;
}

function responsePath(encoded: string): string | undefined {
  let target: string;
  try {
    target = resolve(Buffer.from(encoded, "base64url").toString("utf8"));
  } catch {
    return undefined;
  }
  if (basename(target) !== RESPONSE_NAME || !privateTempDir(target)) return undefined;
  try {
    lstatSync(target);
    return undefined;
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code !== "ENOENT") return undefined;
  }
  return target;
}

function writeResponse(path: string, value: Record<string, unknown>): void {
  const fd = openSync(path, constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL, 0o600);
  try {
    writeSync(fd, JSON.stringify(value) + "\n");
  } finally {
    closeSync(fd);
  }
}

async function runStatus(pi: ExtensionApi, ctx: ExtensionContext): Promise<void> {
  const config = (process.env.OMP_DREAM_SETTINGS || "").trim();
  const bin = (process.env.OMP_DREAM_BIN || "dream").trim() || "dream";
  const fallback = () => {
    try {
      ctx.ui.notify(STATUS_MISSING, "warning");
    } catch {
      return;
    }
  };
  if (!config) {
    fallback();
    return;
  }
  const controller = new AbortController();
  const timeout = Promise.withResolvers<null>();
  const timer = setTimeout(() => {
    controller.abort();
    timeout.resolve(null);
  }, STATUS_TIMEOUT_MS);
  try {
    const running = pi
      .exec(bin, ["status", "--json", "--config", config], { cwd: ctx.cwd, signal: controller.signal })
      .catch(() => null);
    const result = await Promise.race([running, timeout.promise]);
    if (!result || result.killed || (result.code !== 0 && result.code !== 1)) {
      fallback();
      return;
    }
    let payload: unknown;
    try {
      payload = JSON.parse(result.stdout);
    } catch {
      fallback();
      return;
    }
    if (!isRecord(payload) || payload.format !== 1 || !Array.isArray(payload.messages)) {
      fallback();
      return;
    }
    if (result.code === 0) return;
    const lines: string[] = [];
    for (const item of payload.messages) {
      if (!isRecord(item) || typeof item.text !== "string") {
        fallback();
        return;
      }
      const line = item.text.replace(/[\r\n]+/g, " ").trim();
      if (line) lines.push(line);
    }
    for (const line of lines) ctx.ui.notify(line, "warning");
  } catch {
    fallback();
  } finally {
    clearTimeout(timer);
  }
}

async function bridge(pi: ExtensionApi, ctx: ExtensionContext, args: string): Promise<void> {
  const parts = args.trim().split(/\s+/).filter(Boolean);
  if (parts.length !== 3) {
    ctx.ui.notify("dream-memory: expected OP REQUEST RESPONSE", "error");
    return;
  }
  const [op, requestEncoded, responseEncoded] = parts;
  let requestFile: string | undefined;
  let responseFile: string | undefined;
  try {
    requestFile = requestPath(requestEncoded);
    responseFile = responsePath(responseEncoded);
  } catch {
    requestFile = undefined;
    responseFile = undefined;
  }
  if (!requestFile || !responseFile || dirname(requestFile) !== dirname(responseFile)) {
    ctx.ui.notify("dream-memory: bad temporary path", "error");
    return;
  }
  let request: unknown = {};
  try {
    request = JSON.parse(readFileSync(requestFile, "utf8"));
  } catch {
    writeResponse(responseFile, { ok: false, error: "cannot read request" });
    return;
  }
  try {
    if (!ctx.memory) {
      writeResponse(responseFile, { ok: false, error: "memory runtime is unavailable; choose the mnemopi backend" });
      return;
    }
    const requestObject = isRecord(request) ? request : {};
    let result: unknown;
    if (op === "status") {
      result = await ctx.memory.status();
    } else if (op === "search") {
      const query = textOf(requestObject.query) || "";
      const rawLimit = requestObject.limit;
      const limit = typeof rawLimit === "number" && Number.isFinite(rawLimit)
        ? Math.max(1, Math.min(50, Math.trunc(rawLimit)))
        : 10;
      result = await ctx.memory.search(query, { limit });
    } else if (op === "save") {
      const items = Array.isArray(requestObject.items) ? requestObject.items : [];
      const results: unknown[] = [];
      for (const item of items) {
        try {
          const payload: Record<string, unknown> = { content: "" };
          if (isRecord(item)) {
            payload.content = textOf(item.content) || "";
            if (textOf(item.context) !== undefined) payload.context = item.context;
            if (textOf(item.source) !== undefined) payload.source = item.source;
            if (typeof item.importance === "number" && Number.isFinite(item.importance)) payload.importance = item.importance;
          }
          results.push(await ctx.memory.save(payload));
        } catch (error) {
          results.push({ backend: "mnemopi", stored: 0, ids: [], message: String(error) });
        }
      }
      result = results;
    } else {
      writeResponse(responseFile, { ok: false, error: `unknown memory operation ${op}` });
      return;
    }
    writeResponse(responseFile, { ok: true, result });
  } catch (error) {
    writeResponse(responseFile, { ok: false, error: String(error) });
  }
}

function rubyArgs(args: string[]): string[] {
  const out = [...args];
  if (process.env.OMP_DREAM_SETTINGS) out.push("--config", process.env.OMP_DREAM_SETTINGS);
  if (process.env.OMP_DREAM_BIN) out.push("--dream", process.env.OMP_DREAM_BIN);
  if (process.env.OMP_BIN) out.push("--omp", process.env.OMP_BIN);
  if (process.env.OMP_DREAM_ADAPTER_DIR) out.push("--adapter-dir", process.env.OMP_DREAM_ADAPTER_DIR);
  return out;
}

export default function dreamExtension(pi: ExtensionApi) {
  pi.on("session_start", async (event, ctx) => {
    if (process.env.OMP_DREAM_BRIDGE === "1") return;
    if (event?.reason && event.reason !== "startup") return;
    if (ctx.agent?.kind === "sub") return;
    await runStatus(pi, ctx);
  });

  pi.registerCommand("dream-memory", {
    description: "Internal bridge for the dream memory executable",
    handler: async (args, ctx) => {
      await bridge(pi, ctx, args);
    },
  });

  pi.registerTool({
    name: "dream_memory",
    label: "Dream Memory",
    description:
      "Review old omp memories, save nightly dream facts in omp memory, or plan and finish an undo. " +
      "Use save with a report date, review with topic queries, undo to get the safe invalidate steps, and undo_finish after the memory_edit invalidate calls succeeded.",
    parameters: pi.zod.object({
      op: pi.zod.string(),
      date: pi.zod.string().optional(),
      fact: pi.zod.array(pi.zod.string()).optional(),
      query: pi.zod.array(pi.zod.string()).optional(),
      limit: pi.zod.number().optional(),
      stale_days: pi.zod.number().optional(),
    }),
    async execute(
      _toolCallId: string,
      params: Record<string, unknown>,
      signal: AbortSignal,
      _onUpdate: unknown,
      _ctx: ExtensionContext,
    ) {
      const op = textOf(params.op);
      if (!op || !["review", "save", "undo", "undo_finish"].includes(op)) {
        throw new Error("dream_memory op must be review, save, undo or undo_finish");
      }
      const script = fileURLToPath(new URL("./memory", import.meta.url));
      const ruby = process.env.OMP_DREAM_RUBY || "ruby";
      let args: string[] = [script, op === "undo_finish" ? "undo-finish" : op];
      if (op === "review") {
        for (const query of Array.isArray(params.query) ? params.query : []) {
          if (typeof query === "string") args.push("--query", query);
        }
        if (typeof params.limit === "number") args.push("--limit", String(params.limit));
        if (typeof params.stale_days === "number") args.push("--stale-days", String(params.stale_days));
      } else {
        const date = textOf(params.date);
        if (!date) throw new Error("dream_memory needs date");
        args.push(date);
        for (const id of Array.isArray(params.fact) ? params.fact : []) {
          if (typeof id === "string") args.push("--fact", id);
        }
      }
      args = rubyArgs(args);
      const result = await pi.exec(ruby, args, { signal });
      const output = result.stdout || result.stderr || "(no output)";
      return { content: [{ type: "text", text: output }], details: { exit_code: result.code } };
    },
  });
}
