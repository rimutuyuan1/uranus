// JSON lines over the app's private pipes. No HTTP endpoint or arbitrary RPC.
import { execFile } from "node:child_process";
import { promisify } from "node:util";
import { hubNotifications } from "./notifications.mjs";
import { readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { createInterface } from "node:readline";
import {
  appServer,
  archivedIndex,
  desktopHub,
  DesktopError,
  forest,
  listed,
  localUnread,
  options,
  panelProgress,
  snapshot,
  writers,
} from "./codex-tree.js";
import { summaryService, validId } from "./summary.mjs";
import { manageSkill } from "./skill-manager.mjs";
import { createHub, flatten } from "./session-hub.js";

function localScope() {
  // Use the existing companion layout if present. Never execute configuration
  // commands or copy its environment into the Codex process.
  const config = join(
    homedir(),
    ".local/share/codex-session-hub/plugins/session-hub/.mcp.json",
  );
  try {
    const saved = JSON.parse(readFileSync(config, "utf8")).mcpServers?.[
      "session-hub"
    ]?.args;
    const args = Array.isArray(saved) ? saved.slice(1) : [];
    if (
      args.length &&
      args.length % 2 === 0 &&
      args.every(
        (v, i) =>
          typeof v === "string" && (i % 2 || v === "--id" || v === "--cwd"),
      )
    )
      return options([...args, "--all-local", "--live"]);
  } catch {
    /* A standalone install needs no companion. */
  }
  return options(["--all-local", "--live"]);
}

// Older app versions store local project assignments outside thread/list.
// Limit field selection to project metadata for the visible chats.
async function desktopMetadata(view) {
  let db;
  try {
    const { DatabaseSync } = await import("node:sqlite");
    const home = process.env.CODEX_HOME || join(homedir(), ".codex");
    db = new DatabaseSync(join(home, ".codex-global-state.sqlite"), {
      readOnly: true,
    });
    const get = db.prepare("SELECT value FROM settings WHERE key = ?");
    const read = (key) => JSON.parse(get.get(key)?.value ?? "null");
    const projects = read("local-projects") || {};
    const assignments = read("thread-project-assignments") || {};
    const order = read("project-order") || [];
    const loose = new Set(read("projectless-thread-ids") || []);
    for (const row of view.rows) {
      if (loose.has(row.id)) {
        row.project = "unassigned";
        row.projectName = "";
        row.rank = 9999;
        continue;
      }
      const key = assignments[row.id]?.projectId || row.project;
      if (key && typeof projects[key]?.name === "string") {
        row.project = key;
        row.projectName = projects[key].name;
        row.rank = order.includes(key) ? order.indexOf(key) : 1000;
      }
    }
    return localUnread(read("electron-thread-read-state-v1"));
  } catch {
    // Keep folder basenames and live activity, but don't invent unread alerts.
    return new Set();
  } finally {
    db?.close();
  }
}

const allowed = new Set([
  "fold",
  "pin",
  "pinProject",
  "bind",
  "reset",
  "setHub",
  "addChildren",
  "archive",
  "restore",
]);
const scope = localScope();
const summary = summaryService();
let api, hub;
// A scheduled notification and a UI action must never share an in-flight
// JSON-RPC reader. Serialize both on the same pipe across the two views.
let tail = Promise.resolve();
function serial(job) {
  const result = tail.then(job);
  tail = result.catch(() => {});
  return result;
}
const notifications = hubNotifications({
  dir: join(
    process.env.CODEX_HOME || homedir() + "/.codex",
    "session-hub",
    "notifications",
  ),
  readTree: () => hub(),
  request: (method, params) => api.request(method, params),
  wake: async (id) => {
    const desktop = [
      "/Applications/ChatGPT.app",
      "/Applications/Codex.app",
    ].find(
      (path) =>
        process.env.SESSION_HUB_CODEX ===
        path + "/Contents/Resources/codex-cli/bin/codex",
    );
    if (!desktop) throw Error("Unsupported Desktop");
    await promisify(execFile)(
      "/usr/bin/open",
      ["-g", "-a", desktop, "codex://threads/wake/" + id],
      { timeout: 8000 },
    );
  },
  hasSkill: async () => {
    try {
      const list = await api.request("skills/list", {
        cwds: [homedir()],
        forceReload: true,
      });
      return list.data.some((d) =>
        d.skills?.some((s) => s.name === "hub" && s.enabled),
      );
    } catch {
      return false;
    }
  },
  schedule: (job, delay) => setTimeout(() => serial(job), delay).unref(),
});
const stop = () => {
  api?.close();
  api = hub = undefined;
};
process.once("SIGTERM", () => {
  stop();
  process.exit(0);
});
process.stdout.on("error", () => {
  stop();
  process.exit(0);
});

// Only the native watcher can request this after following a draft's
// window and temporary token. Never select a thread by title or recency.
async function promoteNew({ id, opened, groupOnly, language }) {
  if (
    !validId(id) ||
    !Number.isSafeInteger(opened) ||
    typeof groupOnly !== "boolean" ||
    !["zh", "en"].includes(language)
  )
    throw new DesktopError("invalid");
  const thread = await listed(api.request, id, false);
  if (!thread) return "waiting";
  if (
    !Number.isFinite(thread.createdAt) ||
    thread.createdAt < opened ||
    thread.source?.subAgent ||
    thread.parentThreadId ||
    thread.forkedFromId
  )
    return "manual";
  const { data } = await api.request("thread/items/list", {
    threadId: id,
    sortDirection: "asc",
    limit: 1,
  });
  if (!data.length) return "waiting";
  if (data[0].item?.type !== "userMessage") return "manual";
  const before = await hub();
  const lead = flatten(before.rows).find((row) => row.id === id);
  if (!lead) return "waiting";
  if (lead.agent || lead.parent || lead.creator) return "manual";
  if (!lead.hub) {
    const change = {
      op: "setHub",
      enabled: true,
      id,
      revision: before.revision,
      groupOnly,
      language,
    };
    const after = await hub(change);
    notifications.change(change, before, after);
  }
  return "created";
}

async function dispatch({ method, action }) {
  if (method === "skill") {
    try {
      const home = process.env.CODEX_HOME || join(homedir(), ".codex");
      const state = manageSkill(home, action || "status");
      if (api && action && action !== "status") {
        try {
          const list = await api.request("skills/list", {
            cwds: [homedir()],
            forceReload: true,
          });
          state.discovered = list.data.some((d) =>
            d.skills?.some((s) => s.name === "hub" && s.enabled),
          );
        } catch {
          /* Some versions discover skills only on the next chat. */
        }
      }
      return state;
    } catch {
      throw new DesktopError("skill-unavailable");
    }
  }
  if (method === "hubStatus") return notifications.status(action?.id);
  if (method === "holdInit") {
    notifications.hold(action?.id, action?.open === true);
    return {};
  }
  if (method === "reinitialize") {
    if (!api || !hub) throw new DesktopError("stale");
    return notifications.reinitialize(action?.id, action?.language);
  }
  if (method === "summarize" || method === "summaryStatus") {
    if (!api || !hub) throw new DesktopError("stale");
    return summary(api.request, hub, method, action);
  }
  if (!["tree", "archives", "promoteNew"].includes(method))
    throw new DesktopError("invalid");
  if (
    method !== "promoteNew" &&
    action != null &&
    (method !== "tree" || !allowed.has(action.op))
  )
    throw new DesktopError("invalid");
  if (!api) {
    api = appServer({ experimentalApi: true });
    await api.start();
    const cache = new Map();
    const local = createHub(
      scope,
      async (extra) =>
        snapshot(api.request, scope, cache, extra, await writers()),
      forest,
    );
    hub = desktopHub(local, api.request);
  }
  if (method === "promoteNew") return promoteNew(action ?? {});
  if (method === "archives") return archivedIndex(api.request);
  const notify =
    action?.notifyHub === true &&
    ["setHub", "addChildren", "bind", "reset"].includes(action.op);
  const before = notify ? await hub() : null;
  const view = await hub(action ?? undefined);
  if (notify) notifications.change(action, before, view);
  panelProgress(view.rows, undefined, await desktopMetadata(view));
  return view;
}
try {
  for await (const line of createInterface({ input: process.stdin })) {
    try {
      if (Buffer.byteLength(line) > 65536) throw new DesktopError("invalid");
      const value = await serial(() => dispatch(JSON.parse(line)));
      process.stdout.write(JSON.stringify({ value }) + "\n");
    } catch (error) {
      if (!(error instanceof DesktopError)) stop();
      process.stdout.write(
        JSON.stringify({
          error: error instanceof DesktopError ? error.message : "failed",
        }) + "\n",
      );
    }
  }
} finally {
  await serial(() => notifications.flush());
  stop();
}
