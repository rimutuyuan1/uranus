import { flatten } from "./session-hub.js";
import { execFile, spawn } from "node:child_process";
import { open } from "node:fs/promises";
import { promisify } from "node:util";
import { readFileSync } from "node:fs";
import { basename, resolve, join } from "node:path";
import { homedir } from "node:os";
import { createInterface } from "node:readline";
const help = "Invalid Session Hub scope";
const uuid = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i;
const clean = (s) =>
  s.replace(/[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]/g, " ").trim();

export function options(args) {
  const ids = new Set();
  const paths = new Set();
  let mode = "text";
  let allLocal = false;
  for (let i = 0; i < args.length; i++) {
    const flag = args[i];
    if (flag === "--all-local") allLocal = true;
    else if (flag === "--id" && uuid.test(args[i + 1]))
      ids.add(args[++i].toLowerCase());
    else if (flag === "--cwd" && args[i + 1] && !args[i + 1].startsWith("--"))
      paths.add(resolve(args[++i]));
    else if (["--html", "--json", "--live"].includes(flag) && mode === "text")
      mode = flag.slice(2);
    else throw new Error(help);
  }
  if (ids.size > 100 || (ids.size && paths.size)) throw new Error(help);
  if (!allLocal && !ids.size && !paths.size) paths.add(process.cwd());
  return { ids, paths, mode, allLocal };
}

// Only the first host-created delegation can establish a display relationship.
// Replies, pasted XML and inherited fork history do not grant parenthood.
export function source(item, name) {
  if (
    item?.type !== "functionCallOutput" ||
    !["codex_app", "codex_tui"].includes(item.namespace) ||
    item.name !== name ||
    typeof item.output !== "string"
  )
    return null;
  const id =
    /^<codex_delegation>\s*<source_thread_id>([^<]+)<\/source_thread_id>\s*<input>[\s\S]*<\/input>\s*<\/codex_delegation>$/.exec(
      item.output,
    )?.[1];
  return uuid.test(id) ? id.toLowerCase() : null;
}

export function forest(rows) {
  const byId = new Map(rows.map((r) => [r.id, { ...r, children: [] }]));
  const parents = new Map(rows.map((r) => [r.id, r.parent]));
  const roots = [];
  for (const row of byId.values()) {
    const parent = byId.get(row.parent);
    const seen = new Set([row.id]);
    let ancestor = parent;
    while (ancestor && !seen.has(ancestor.id)) {
      seen.add(ancestor.id);
      ancestor = byId.get(parents.get(ancestor.id));
    }
    if (parent && !ancestor) parent.children.push(row);
    else {
      row.parent = null;
      roots.push(row);
    }
    if (row.callback && !byId.has(row.callback)) row.callback = null;
  }
  return roots;
}

export function appServer({ experimentalApi = false } = {}) {
  const child = spawn(
    process.env.SESSION_HUB_CODEX || "codex",
    ["app-server", "--listen", "stdio://"],
    {
      stdio: ["pipe", "pipe", "ignore"],
    },
  );
  const lines = createInterface({ input: child.stdout })[
    Symbol.asyncIterator
  ]();
  let failure;
  child.on("error", (err) => {
    failure = err;
  });
  child.stdin.on("error", (err) => {
    failure = err;
  });
  let seq = 0;
  // Sequential reads keep large workspaces from flooding the local history store.
  async function request(method, params) {
    const id = ++seq;
    child.stdin.write(JSON.stringify({ id, method, params }) + "\n");
    const timeout = setTimeout(() => child.kill(), 30000);
    try {
      for (;;) {
        const line = await lines.next();
        if (line.done)
          throw (
            failure ?? new Error("App Server disconnected during " + method)
          );
        const result = JSON.parse(line.value);
        if (result.id !== id || result.method) continue;
        if (result.error) throw new Error(method + ": " + result.error.message);
        return result.result;
      }
    } finally {
      clearTimeout(timeout);
    }
  }
  return {
    async start() {
      await request("initialize", {
        ...(experimentalApi ? { capabilities: { experimentalApi: true } } : {}),
        clientInfo: {
          name: "codex_tree",
          title: "Session tree",
          version: "0.1",
        },
      });
      child.stdin.write('{"method":"initialized"}\n');
    },
    request,
    close() {
      child.stdin.end();
      child.kill();
    },
  };
}

// A second server may reconstruct a still-running Desktop turn as interrupted.
// Require both a live writer and a matching, unclosed task. Read only the tail
// of visible local rollouts and never return paths or content to the panel.
const codexHome = process.env.CODEX_HOME || join(homedir(), ".codex");
export async function writers() {
  const ids = new Set();
  try {
    const { stdout } = await promisify(execFile)(
      "/usr/sbin/lsof",
      ["-nP", "-c", "codex", "-Fpn"],
      { timeout: 1500 },
    );
    const prefix = "n" + join(codexHome, "thread-writer-locks") + "/";
    for (const line of stdout.split("\n")) {
      if (line.startsWith(prefix) && line.endsWith(".lock"))
        ids.add(line.slice(prefix.length, -5));
    }
  } catch {
    /* Keep unknown status if lsof is unavailable. */
  }
  return ids;
}

// Scan backwards to the latest lifecycle event, not to a fixed byte limit.
// Keep only the start of a line spanning chunks. Large tool output is skipped.
async function scanTurn(file, turn, size, from) {
  const chunk = Buffer.alloc(Math.min(size - from, 128 * 1024));
  let prefix = "";
  for (let end = size; end > from; ) {
    const length = Math.min(end - from, chunk.length);
    end -= length;
    const { bytesRead } = await file.read(chunk, 0, length, end);
    if (bytesRead !== length) return false;
    let right = length;
    while (right > 0) {
      const left = chunk.lastIndexOf(10, right - 1) + 1;
      const line =
        chunk.toString("utf8", left, Math.min(left + 2048, right)) + prefix;
      prefix = "";
      if (!left && end > from) {
        prefix = line.slice(0, 2048);
        break;
      }
      const event =
        /^\{"timestamp":"[^"]+",(?:"ordinal":\d+,)?"type":"event_msg","payload":\{"type":"(task_started|task_complete|turn_aborted|task_aborted|turn_completed)"/.exec(
          line,
        );
      if (event)
        return (
          event[1] === "task_started" &&
          JSON.parse(line).payload.turn_id === turn
        );
      right = left - 1;
    }
  }
  // No new lifecycle event since the last confirmed start.
  return from > 0;
}

export async function activeTurn(t, turn, home = codexHome, cursor = {}) {
  if (
    !turn ||
    !uuid.test(t.id) ||
    typeof t.path !== "string" ||
    !resolve(t.path).startsWith(resolve(home, "sessions") + "/") ||
    !basename(t.path).endsWith("-" + t.id + ".jsonl")
  )
    return false;
  try {
    const file = await open(t.path, "r");
    try {
      const { size, ino, dev, mtimeMs } = await file.stat();
      // Only reuse the offset for this exact live turn in the same append-only file.
      const resume =
        cursor.turn === turn &&
        cursor.ino === ino &&
        cursor.dev === dev &&
        (size > cursor.size ||
          (size === cursor.size && mtimeMs === cursor.mtimeMs));
      const from = resume ? cursor.size : 0;
      cursor.turn = null;
      if (!size || !(await scanTurn(file, turn, size, from))) return false;
      // Don't checkpoint partial JSON or skip the end event on the next poll.
      const tail = Buffer.alloc(1);
      if (
        from === size ||
        ((await file.read(tail, 0, 1, size - 1)).bytesRead === 1 &&
          tail[0] === 10)
      )
        Object.assign(cursor, { turn, ino, dev, size, mtimeMs });
      return true;
    } finally {
      await file.close();
    }
  } catch {
    /* Partial writes and missing logs cannot establish activity. */
  }
  return false;
}

// Native agent threads are absent from the default Desktop thread list.
// Only attach chains that reach a visible chat, regardless of page order.
async function addAgents(request, threads) {
  const agents = new Map();
  let cursor = null;
  do {
    const page = await request("thread/list", {
      sourceKinds: ["subAgentThreadSpawn"],
      archived: false,
      currentAccountOnly: true,
      useStateDbOnly: true,
      limit: 100,
      sortKey: "updated_at",
      cursor,
    });
    for (const t of page.data) {
      const source = t.source?.subAgent?.thread_spawn;
      if (
        !source ||
        !uuid.test(t.id) ||
        t.ephemeral ||
        t.archived ||
        threads.has(t.id)
      )
        continue;
      const parent = t.parentThreadId || source.parent_thread_id;
      if (!uuid.test(parent)) continue;
      agents.set(t.id, {
        ...t,
        parentThreadId: parent,
        agent: true,
        name:
          t.name ||
          t.agentNickname ||
          source.agent_nickname ||
          t.agentRole ||
          source.agent_role ||
          "Agent · " + t.id.slice(-6),
      });
    }
    cursor = page.nextCursor;
  } while (cursor);
  const children = new Map();
  for (const t of agents.values()) {
    if (!children.has(t.parentThreadId)) children.set(t.parentThreadId, []);
    children.get(t.parentThreadId).push(t);
  }
  // Map iteration also visits children appended while walking their parents.
  for (const id of threads.keys()) {
    for (const child of children.get(id) || []) threads.set(child.id, child);
  }
}

export async function snapshot(
  request,
  { ids, paths, allLocal = false, mode },
  cache = new Map(),
  extra = [],
  liveWriters = new Set(),
) {
  const filter = allLocal
    ? { archived: false }
    : ids.size
      ? { includedThreadIds: [...ids] }
      : { cwd: [...paths] };
  const threads = new Map();
  const queries = [filter];
  if (!allLocal && extra.length) queries.push({ includedThreadIds: extra });
  for (const query of queries) {
    let cursor = null;
    do {
      const page = await request("thread/list", {
        ...query,
        cursor,
        currentAccountOnly: true,
        useStateDbOnly: true,
        limit: 100,
        sortKey: "updated_at",
      });
      for (const t of page.data) {
        if (
          !uuid.test(t.id) ||
          (!allLocal &&
            !(query.includedThreadIds
              ? query.includedThreadIds.includes(t.id)
              : paths.has(t.cwd)))
        )
          continue;
        threads.set(t.id, t);
      }
      cursor = page.nextCursor;
    } while (cursor);
  }

  if (!allLocal && !extra.length && ids.size && ids.size !== threads.size)
    throw new Error(
      "One or more requested threads are unavailable to the current account.",
    );
  if (allLocal && mode === "live") {
    try {
      await addAgents(request, threads);
    } catch {
      console.error("Agent index unavailable. Showing regular sessions.");
    }
  }
  const rows = [];
  const coldStart =
    allLocal &&
    mode === "live" &&
    cache.size === 0 &&
    [...ids].some((id) => threads.has(id));
  const first = async (threadId, turnId) =>
    (
      await request("thread/items/list", {
        threadId,
        turnId,
        limit: 1,
        sortDirection: "asc",
      })
    ).data[0]?.item;
  for (const t of threads.values()) {
    const previous = cache.get(t.id);
    const row = {
      id: t.id,
      title: clean(t.name || "") || "Untitled · " + t.id.slice(-6),
      folder: clean(basename(t.cwd || "")),
      ...(t.agent ? { agent: true, parent: t.parentThreadId } : {}),
      updated: t.updatedAt,
      ...(t.projectId?.startsWith("local-") ? { project: t.projectId } : {}),
    };
    // Paint a complete index before resolving saved delegation links.
    if (coldStart && !ids.has(t.id) && !extra.includes(t.id)) {
      rows.push({
        ...row,
        status: "unknown",
        parent: t.parentThreadId || null,
      });
      continue;
    }
    try {
      // Reuse immutable completed turns between live refreshes. Recheck rows
      // changed in the same second as the previous refresh on the next pass.
      if (
        previous?.settled &&
        previous.row.updated === t.updatedAt &&
        !liveWriters.has(t.id)
      ) {
        rows.push({ ...previous.row, ...row });
        continue;
      }
      const last = (
        await request("thread/turns/list", {
          threadId: t.id,
          itemsView: "notLoaded",
          sortDirection: "desc",
          limit: 1,
        })
      ).data[0];
      if (last) {
        if (t.parentThreadId) row.parent = t.parentThreadId;
        else if (!t.forkedFromId)
          row.parent = previous
            ? previous.row.parent
            : source(await first(t.id), "create_thread");
        row.turn = last.id;
        row.rootTurn = last.rootTurnId ?? null;
        // A separate App Server may reconstruct Desktop's active turn as interrupted.
        row.status = last.status === "interrupted" ? "unknown" : last.status;
        const cursor = previous?.cursor || {};
        if (
          row.status === "unknown" &&
          liveWriters.has(t.id) &&
          (await activeTurn(t, last.id, codexHome, cursor))
        )
          row.status = "inProgress";
        row.callback =
          previous?.row.turn === last.id
            ? previous.row.callback
            : t.agent ||
                t.forkedFromId ||
                (allLocal &&
                  (!last.rootTurnId || last.rootTurnId === last.id) &&
                  !ids.has(t.id))
              ? null
              : source(await first(t.id, last.id), "send_message_to_thread");
        cache.set(t.id, {
          cursor: row.status === "inProgress" ? cursor : undefined,
          row,
          settled:
            ["completed", "failed"].includes(row.status) &&
            Date.now() / 1000 - row.updated > 2,
        });
      } else row.status = "empty";
    } catch (error) {
      console.error("History unavailable for " + t.id + ": " + error.message);
      row.status = "unknown";
    }
    rows.push(row);
  }
  for (const id of cache.keys()) if (!threads.has(id)) cache.delete(id);
  return forest(rows);
}

export function outline(rows, prefix = "") {
  return rows
    .map((r, i) => {
      const end = i === rows.length - 1;
      const branch = prefix ? (end ? "└─ " : "├─ ") : "";
      const next = prefix ? prefix + (end ? "   " : "│  ") : "  ";
      const receipt = r.callback ? " ← " + r.callback : "";
      return [
        prefix + branch + r.title + " [" + r.status + "] " + r.id + receipt,
        outline(r.children, next),
      ]
        .filter(Boolean)
        .join("\n");
    })
    .join("\n")
    .trimEnd();
}

// Archive browsing is a separate read-only index. Never hydrate archived turns.
export async function archivedIndex(request) {
  const byId = new Map();
  let cursor = null;
  do {
    const page = await request("thread/list", {
      archived: true,
      currentAccountOnly: true,
      useStateDbOnly: true,
      limit: 100,
      sortKey: "updated_at",
      cursor,
    });
    for (const t of page.data) {
      if (!uuid.test(t.id)) continue;
      byId.set(t.id, {
        id: t.id,
        title: clean(t.name || "") || "Untitled · " + t.id.slice(-6),
        folder: clean(basename(t.cwd)),
        updated: t.updatedAt,
        archived: true,
      });
    }
    cursor = page.nextCursor;
  } while (cursor);
  return [...byId.values()];
}

// Native thread operations are available only in the opt-in, local desktop panel.
// Keep the normal CLI preview and model-facing MCP server layout-only.
const PINNED = "01984de2-8f74-7c91-a3b2-5c5e937cf318";
export class DesktopError extends Error {}

export async function listed(request, id, archived) {
  const page = await request("thread/list", {
    includedThreadIds: [id],
    currentAccountOnly: true,
    useStateDbOnly: true,
    archived,
    limit: 2,
  });
  return page.data.find((t) => t.id === id);
}

export async function syncThread(request, action) {
  const { op, id, pinned } = action;
  if (
    !uuid.test(id) ||
    typeof id !== "string" ||
    !["pin", "archive", "restore"].includes(op) ||
    (op === "pin" ? typeof pinned !== "boolean" : action.confirmed !== true)
  )
    throw new DesktopError("invalid");
  const restore = op === "restore";
  const before = await listed(request, id, restore);
  if (!before) throw new DesktopError("stale");
  if (
    before.source?.subAgent ||
    before.parentThreadId ||
    before.attachedToThreadId ||
    before.ephemeral
  )
    throw new DesktopError("invalid");
  if (op === "pin") {
    // A section move would otherwise silently remove custom membership.
    if (before.section && before.section.id !== PINNED)
      throw new DesktopError("custom-section");
    if ((before.section?.id === PINNED) !== pinned) {
      await request("thread/section/move", {
        threadId: id,
        sectionId: pinned ? PINNED : null,
      });
    }
    const after = await listed(request, id, false);
    if (!after || (after.section?.id ?? null) !== (pinned ? PINNED : null))
      throw new DesktopError("not-verified");
  } else {
    try {
      await request(restore ? "thread/unarchive" : "thread/archive", {
        threadId: id,
      });
    } catch (error) {
      if (/active writer|locked by another|thread is busy/i.test(error.message))
        throw new DesktopError("busy");
      throw error;
    }
    const after = await listed(request, id, !restore);
    if (!after || (await listed(request, id, restore)))
      throw new DesktopError("not-verified");
  }
}

// Only the Desktop panel needs task metadata. Keep summaries, evidence and
// follow-up text out of the web view and out of the portable HTML snapshot.
const taskStates = new Map([
  ["待决策", "decision"],
  ["阻塞", "blocked"],
  ["进行中", "assigned"],
  ["待核验", "review"],
  ["待派", "queued"],
  ["完成", "done"],
]);
const priority = [
  "decision",
  "blocked",
  "failed",
  "report",
  "updated",
  "running",
  "review",
  "unavailable",
  "queued",
  "assigned",
  "reported",
  "done",
];
function mostUrgent(states) {
  return priority.find((state) => states.includes(state));
}

// Read only Desktop's current local unread lists. The legacy migration
// snapshot and durable (remote) hosts may still contain already-opened IDs.
export function localUnread(state) {
  const unread = new Set();
  if (state?.version !== 1) return unread;
  for (const hosts of Object.values(state.unreadByIdentity ?? {})) {
    for (const [host, ids] of Object.entries(hosts ?? {})) {
      if ((host === "local" || host.startsWith("local:")) && Array.isArray(ids))
        for (const id of ids)
          if (typeof id === "string" && uuid.test(id)) unread.add(id);
    }
  }
  return unread;
}

export function panelProgress(
  rows,
  dir = join(
    process.env.CODEX_HOME || join(homedir(), ".codex"),
    "session-hub",
    "boards",
  ),
  unread = new Set(),
) {
  function visit(row, parent, assigned) {
    const children = new Map(row.children.map((child) => [child.id, []]));
    const own = [...assigned];
    if (row.hub && uuid.test(row.id)) {
      try {
        const tasks = JSON.parse(
          readFileSync(join(dir, row.id + ".json"), "utf8"),
        );
        if (!Array.isArray(tasks)) throw Error("Invalid board");
        for (const task of tasks) {
          if (!taskStates.has(task?.state) || typeof task.key !== "string")
            continue;
          if (task.owner == null) own.push(task);
          else children.get(task.owner)?.push(task);
        }
      } catch (e) {
        if (e.code !== "ENOENT") row.boardUnavailable = true;
      }
    }
    // A child can have multiple assignments. Don't mark older completed tasks
    // as new again when a later task in the same chat has been checked.
    const acknowledged = assigned.some(
      (task) => task.turn && task.turn === row.turn,
    );
    const changed =
      assigned.length &&
      row.turn &&
      row.status === "completed" &&
      !acknowledged &&
      assigned.some(
        (task) => task.turn || Date.parse(task.updated) < row.updated * 1000,
      );
    const callback =
      parent &&
      parent.callback === row.id &&
      row.creator === parent.id &&
      row.turn &&
      row.turn === parent.rootTurn;
    const tasks = own.map((task) => ({
      key: clean(task.key).slice(0, 80),
      state: taskStates.get(task.state),
    }));
    // Board acceptance and the state of a later turn are independent.
    // Only an explicit board entry can put a task back in review.
    const flags = tasks.map((t) => t.state);
    if (row.status === "failed") flags.push("failed");
    if (row.status === "inProgress") flags.push("running");
    // Viewing a reply clears its notification without accepting the task.
    if (changed && unread.has(row.id))
      flags.push(callback ? "report" : "updated");
    else if (callback && !assigned.length) flags.push("reported");
    const missingTurn = assigned.some(
      (task) => task.state === "完成" && !task.turn,
    );
    if (
      row.boardUnavailable ||
      missingTurn ||
      (assigned.length &&
        (!row.turn || row.status === "unknown") &&
        !acknowledged)
    )
      flags.push("unavailable");
    const nested = [];
    for (const child of row.children) {
      visit(child, row, children.get(child.id));
      if (
        child.progress &&
        child.progress.state !== "done" &&
        child.progress.state !== "reported"
      ) {
        nested.push({ id: child.id, state: child.progress.state });
      }
    }
    // A sibling's older update must not mask a currently executing Hub.
    const state = mostUrgent([
      ...flags,
      ...nested
        .map((n) => n.state)
        .filter((s) => row.status !== "inProgress" || s !== "updated"),
    ]);
    if (state)
      row.progress = {
        state,
        tasks,
        nested,
        inherited: !flags.includes(state),
      };
  }
  for (const row of rows) visit(row, null, []);
}

// Share a single ordered request stream with the layout snapshot. Never mirror
// native pins into the JSON file or infer successful writes from an HTTP 200.
export function desktopHub(hub, request) {
  let pending = Promise.resolve();
  async function operation(action) {
    const native = ["pin", "archive", "restore"].includes(action?.op);
    if (native) await syncThread(request, action);
    const view = await hub(native ? undefined : action);
    const visible = new Set(flatten(view.rows).map((r) => r.id));
    const pins = [];
    let cursor = null;
    do {
      const page = await request("thread/list", {
        sectionId: PINNED,
        archived: false,
        currentAccountOnly: true,
        useStateDbOnly: true,
        sortKey: "section_position",
        sortDirection: "asc",
        cursor,
        limit: 100,
      });
      for (const t of page.data)
        if (t.section?.id === PINNED && visible.has(t.id)) pins.push(t.id);
      cursor = page.nextCursor;
    } while (cursor);
    return { ...view, pins, nativeSync: true };
  }
  return (action) => {
    const result = pending.then(() => operation(action));
    pending = result.catch(() => {});
    return result;
  };
}
