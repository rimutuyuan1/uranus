// Presentation state only. Never change Codex threads or their permissions.
import {
  mkdirSync,
  readFileSync,
  writeFileSync,
  renameSync,
  unlinkSync,
} from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { createHash, randomUUID } from "node:crypto";

const uuid = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/;
export const flatten = (rows) =>
  rows.flatMap(({ children, ...r }) => [r, ...flatten(children)]);

export function layout(base, state, forest) {
  const all = flatten(base);
  const active = new Set(all.map((r) => r.id));
  return forest(
    all.map((r) => {
      const manual = Object.hasOwn(state.links, r.id);
      const target = manual ? state.links[r.id] : r.parent;
      return {
        ...r,
        creator: r.parent,
        hub: state.hubs?.includes(r.id) ?? false,
        ...(state.quietHubs?.includes(r.id) ? { quietHub: true } : {}),
        manual,
        folded: state.folded.includes(r.id),
        parent: active.has(target) ? target : null,
      };
    }),
  );
}

export function change(state, base, action) {
  const { op, id, parent } = action;
  const next = structuredClone(state);
  const creators = new Map(flatten(base).map((r) => [r.id, r.parent]));
  if (op === "pin" || op === "pinProject") {
    const project = op === "pinProject";
    const field = project ? "pinnedProjects" : "pins";
    const valid = project
      ? typeof id === "string" &&
        (id === "unassigned" ||
          /^(local-|folder:)[^/\\\x00-\x1f]{1,256}$/.test(id) ||
          uuid.test(id))
      : creators.has(id);
    if (!valid || typeof action.pinned !== "boolean")
      throw Error("Invalid pin");
    const pins = (next[field] || []).filter((x) => x !== id);
    if (action.pinned) pins.unshift(id);
    next[field] = pins;
  } else if (op === "fold") {
    if (!Array.isArray(action.ids) || action.ids.some((x) => !creators.has(x)))
      throw Error("Invalid fold targets");
    next.folded = [...new Set(action.ids)];
  } else if (op === "add") {
    if (
      typeof id !== "string" ||
      !uuid.test(id) ||
      creators.has(id) ||
      next.extra.includes(id) ||
      next.extra.length >= 100
    )
      throw Error("Invalid or duplicate thread");
    next.extra.push(id);
  } else {
    if (!creators.has(id)) throw Error("Unknown thread");
    if (op === "remove" && next.extra.includes(id)) {
      next.extra = next.extra.filter((x) => x !== id);
      next.folded = next.folded.filter((x) => x !== id);
      if (next.pins) next.pins = next.pins.filter((x) => x !== id);
      if (next.hubs) next.hubs = next.hubs.filter((x) => x !== id);
      delete next.links[id];
      for (const [k, v] of Object.entries(next.links))
        if (v === id) delete next.links[k];
    } else if (op === "setHub") {
      if (typeof action.enabled !== "boolean") throw Error("Invalid Hub");
      next.hubs = (next.hubs || []).filter((x) => x !== id);
      if (next.quietHubs)
        next.quietHubs = next.quietHubs.filter((x) => x !== id);
      if (action.enabled) {
        next.hubs.push(id);
        if (action.groupOnly === true) (next.quietHubs ??= []).push(id);
      }
    } else if (op === "addChildren") {
      // Only attach independent roots. An existing relationship can still be
      // changed explicitly through the single-chat grouping action.
      const { ids } = action;
      if (!Array.isArray(ids) || !ids.length) throw Error("Missing chats");
      for (const child of ids) {
        const current = Object.hasOwn(next.links, child)
          ? next.links[child]
          : creators.get(child);
        if (!creators.has(child) || current || child === id)
          throw Error("Invalid child");
        next.links[child] = id;
      }
    } else if (op === "reset") delete next.links[id];
    else if (op === "bind" && (parent === null || creators.has(parent)))
      next.links[id] = parent;
    else throw Error("Invalid binding");
  }
  // Resetting a manual edge can also close a cycle.
  for (const start of creators.keys()) {
    const seen = new Set();
    let cursor = start;
    while (cursor) {
      if (seen.has(cursor)) throw Error("Circular binding");
      seen.add(cursor);
      cursor = Object.hasOwn(next.links, cursor)
        ? next.links[cursor]
        : creators.get(cursor);
    }
  }
  if (
    op === "bind" ||
    op === "reset" ||
    op === "addChildren" ||
    (op === "setHub" && action.enabled)
  ) {
    let parent =
      op === "addChildren"
        ? id
        : Object.hasOwn(next.links, id)
          ? next.links[id]
          : creators.get(id);
    while (parent) {
      next.folded = next.folded.filter((x) => x !== parent);
      parent = Object.hasOwn(next.links, parent)
        ? next.links[parent]
        : creators.get(parent);
    }
  }
  next.revision++;
  return next;
}

export function createHub(
  scope,
  load,
  forest,
  dir = join(
    process.env.CODEX_HOME || join(homedir(), ".codex"),
    "session-hub",
  ),
) {
  // Sort scope keys so the same live view and plugin share one file.
  const key = JSON.stringify([[...scope.ids].sort(), [...scope.paths].sort()]);
  const file = join(
    dir,
    createHash("sha256").update(key).digest("hex") + ".json",
  );
  function read() {
    try {
      return JSON.parse(readFileSync(file, "utf8"));
    } catch (e) {
      if (e.code !== "ENOENT") throw e;
      return { links: {}, folded: [], extra: [], revision: 0 };
    }
  }
  function save(next) {
    mkdirSync(dir, { recursive: true, mode: 0o700 });
    const tmp = file + "." + randomUUID();
    // No await between reading the revision and swapping the file.
    writeFileSync(file + ".lock", "", { flag: "wx", mode: 0o600 });
    try {
      if (read().revision !== next.revision - 1)
        throw Error("View changed. Refresh and retry.");
      writeFileSync(tmp, JSON.stringify(next), { mode: 0o600 });
      renameSync(tmp, file);
    } finally {
      unlinkSync(file + ".lock");
    }
  }
  async function operation(action) {
    let state = read();
    if (action && action.revision !== state.revision)
      throw Error("View changed. Refresh and retry.");
    let base = await load(state.extra);
    if (action) {
      state = change(state, base, action);
      if (action.op === "add" || action.op === "remove") {
        base = await load(state.extra);
        if (
          action.op === "add" &&
          !flatten(base).some((r) => r.id === action.id)
        )
          throw Error("Thread not available");
      }
      save(state);
    }
    const visibleIds = new Set(flatten(base).map((r) => r.id));
    return {
      rows: layout(base, state, forest),
      pins: (state.pins || []).filter((id) => visibleIds.has(id)),
      pinnedProjects: scope.allLocal ? state.pinnedProjects || [] : [],
      revision: state.revision,
      extra: state.extra,
    };
  }
  let pending = Promise.resolve();
  return (action) => {
    const run = pending.then(() => operation(action));
    pending = run.catch(() => {});
    return run;
  };
}
