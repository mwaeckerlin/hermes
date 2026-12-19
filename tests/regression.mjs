// The regression of this project: every test group, each as its own npm
// script, in one run that a failed group does not stop. The images are built
// once, by the groups build and build-test, and every group that needs them
// requires them. Up to REGRESSION_WORKERS groups (default and maximum 2) run at
// the same time, never two on the same compose project, and a second one starts
// only while MemAvailable of /proc/meminfo stays at REGRESSION_MEMORY_RESERVE_GB
// (default 8) or more after its need, the peak `docker stats --no-stream`
// measured for it in an earlier run, else its estimate below. On a CI runner
// (CI=true) one group runs at a time.
//
// The journal (REGRESSION_JOURNAL, default build/regression.json) records every
// running group before it starts and its result, with the identity of the
// files it ran on and, with HERMES_PRODUCT_IMAGES as in the range scripts, of
// the images it tested, as soon as it ends, so an interrupted run resumes with the
// groups that were cut off and keeps every group that passed. A run first takes
// the groups that never passed or failed last, then the catch-up: the groups
// that passed on other files than the current ones. A group that passed on the
// current files does not run again, unless --again clears the results. The
// files are approved once every group has passed on them.
//
// Usage: node tests/regression.mjs [--list] [--from <id|position>] [--to <id|position>] [--only <id|position>,…] [--again]
import { execFileSync, spawn, spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { closeSync, existsSync, mkdirSync, openSync, readFileSync, renameSync, statSync, writeFileSync } from "node:fs";
import { dirname, resolve } from "node:path";

// stable ids; `requires` names the groups whose success a group needs,
// `stack` the compose project it starts (two groups of one stack never run at
// the same time), `memoryGB` the estimate before a measurement exists
const CASES = [
  { id: "docs", script: "test:docs", requires: [], stack: null, memoryGB: 0.5 },
  { id: "unit", script: "test:unit", requires: [], stack: null, memoryGB: 1 },
  { id: "compose", script: "test:compose", requires: [], stack: null, memoryGB: 0.5 },
  { id: "lock", script: "test:lock", requires: [], stack: null, memoryGB: 0.5 },
  { id: "audit", script: "test:audit", requires: [], stack: "hermes-audit", memoryGB: 0.5 },
  { id: "build", script: "build:check", requires: [], stack: null, memoryGB: 3 },
  { id: "build-test", script: "build:test", requires: ["build"], stack: null, memoryGB: 2 },
  { id: "python", script: "test:python", requires: ["build-test"], stack: "hermes-test", memoryGB: 1 },
  { id: "e2e", script: "test:e2e", requires: ["build-test"], stack: "hermes-test", memoryGB: 3 },
  { id: "base-path", script: "test:base-path", requires: ["build"], stack: "hermes-base-path", memoryGB: 3 },
  { id: "oidc", script: "test:oidc", requires: ["build"], stack: "hermes-oidc", memoryGB: 4 },
  { id: "isolation", script: "test:isolation", requires: ["build-test"], stack: "hermes-test", memoryGB: 3 },
  { id: "opencode", script: "test:opencode", requires: ["build"], stack: "hermes-opencode", memoryGB: 2 },
  { id: "mcp", script: "test:mcp", requires: ["build"], stack: "hermes-mcp-servers", memoryGB: 2 },
  { id: "alert", script: "test:alert", requires: ["build-test"], stack: "hermes-test", memoryGB: 4 },
  // umask: peak 0.65 GiB over its containers, docker stats every 5 s, 2026-12-17
  { id: "umask", script: "test:umask", requires: ["build"], stack: "hermes-umask", memoryGB: 2 },
];
const IDS = CASES.map((c) => c.id);
const JOURNAL = resolve(process.env.REGRESSION_JOURNAL?.trim() || "build/regression.json");
const LOCK = `${JOURNAL}.lock`;
// on a CI runner one group at a time: the admission measures MemAvailable when
// a group starts, before the group that started just before it has grown to
// its need, and a CI runner has no memory to spare for two growing stacks; each
// pipeline job runs one range, so the cost is small
const WORKERS = process.env.CI === "true" ? 1 : Math.min(2, Math.max(1, Number(process.env.REGRESSION_WORKERS || 2) || 2));
// the memory that stays free beside the groups for the programs beside the run
const RESERVE_GB = reserveGB(process.env.REGRESSION_MEMORY_RESERVE_GB);
// the memory of a running stack is sampled this often; a sample costs one docker call
const SAMPLE_MS = 30_000;

function fail(message) {
  console.error(`regression: ${message}`);
  process.exit(2);
}

function reserveGB(raw) {
  if (raw === undefined || raw.trim() === "") return 8;
  const value = Number(raw);
  if (!Number.isFinite(value) || value < 0) fail(`REGRESSION_MEMORY_RESERVE_GB is '${raw}'; it must be a number of gigabytes, 0 or more`);
  return value;
}

function option(name) {
  const at = process.argv.indexOf(name);
  if (at === -1) return undefined;
  const value = process.argv[at + 1];
  if (value === undefined || value.startsWith("--")) fail(`${name} needs a test id or a position`);
  return value;
}

function position(value, fallback) {
  if (value === undefined) return fallback;
  if (IDS.includes(value)) return IDS.indexOf(value);
  if (/^\d+$/.test(value) && Number(value) >= 1 && Number(value) <= IDS.length) return Number(value) - 1;
  fail(`unknown test id or position «${value}»; known: ${IDS.map((id, i) => `${i + 1} ${id}`).join(", ")}`);
}

/**
 * The identity of the files a test reads: every tracked and every new, not
 * ignored file, with its content and its modification time, so a file that was
 * changed and written back byte for byte counts as changed too, and with
 * HERMES_PRODUCT_IMAGES the ids of the images the groups test. null when git
 * cannot list the files: an identity nobody observed proves nothing, so no group
 * starts and no result is approved on it.
 */
function sourceIdentity() {
  const listed = spawnSync("git", ["ls-files", "-z", "--cached", "--others", "--exclude-standard"], { encoding: "utf8" });
  if (listed.error || listed.status !== 0) {
    const reason = listed.error ? listed.error.code : `exit ${listed.status ?? listed.signal}`;
    console.error(`regression: git ls-files could not list the files of this checkout (${reason}): ${(listed.stderr ?? "").trim().split("\n")[0]}`);
    return null;
  }
  const hash = createHash("sha256");
  for (const file of [...new Set(listed.stdout.split("\0").filter(Boolean))].sort()) {
    hash.update(`${file}\0`);
    if (existsSync(file)) {
      hash.update(readFileSync(file));
      hash.update(`\0${statSync(file, { bigint: true }).mtimeNs}`);
    } else {
      hash.update("deleted");
    }
    hash.update("\0");
  }
  // with HERMES_PRODUCT_IMAGES the groups test those images as they are, so
  // their ids count as well: a newly pulled image runs the groups again on
  // unchanged files. An image that is not there counts as absent, and the
  // group build names it
  const images = process.env.HERMES_PRODUCT_IMAGES?.trim();
  if (images) {
    for (const kind of ["gateway", "dashboard", "sandbox"]) {
      const inspected = spawnSync("docker", ["image", "inspect", "--format", "{{.Id}}", `${images}:${kind}`], { encoding: "utf8", timeout: 120_000 });
      hash.update(`image ${kind}\0${inspected.status === 0 ? inspected.stdout.trim() : "absent"}\0`);
    }
  }
  return hash.digest("hex");
}

function save(state) {
  mkdirSync(dirname(JOURNAL), { recursive: true });
  const temporary = `${JOURNAL}.${process.pid}.tmp`;
  writeFileSync(temporary, `${JSON.stringify(state, null, 2)}\n`);
  renameSync(temporary, JOURNAL);
}

// the descriptor of the locked file; every test process inherits it, so the lock lasts as long as any of them lives
let lockFd;

/**
 * One run at a time: this process opens the lock file and `flock` (util-linux)
 * takes an exclusive lock on that open file. The lock belongs to the open file,
 * which the main process and every test process hold, so the kernel keeps it
 * until the last of them ends, also after the main process died, and no age or
 * process number decides who owns it.
 */
function takeLock() {
  mkdirSync(dirname(LOCK), { recursive: true });
  lockFd = openSync(LOCK, "a");
  const taken = spawnSync("flock", ["-n", "-x", "3"], { stdio: ["ignore", "inherit", "inherit", lockFd] });
  if (taken.status === 1) fail(`another regression of this project runs (${LOCK})`);
  if (taken.status !== 0) fail(`the lock ${LOCK} could not be taken: ${taken.error?.code === "ENOENT" ? "flock of util-linux is required" : `flock ended with ${taken.status ?? taken.signal}`}`);
  return () => closeSync(lockFd);
}

/** GB the machine has available now, from /proc/meminfo */
function availableGB() {
  const line = readFileSync("/proc/meminfo", "utf8").split("\n").find((l) => l.startsWith("MemAvailable:"));
  return line ? Number(line.split(/\s+/)[1]) / 1024 / 1024 : 0;
}

/** GB the containers of a compose project use now, from `docker stats --no-stream` */
function stackGB(stack) {
  let lines = [];
  try {
    lines = execFileSync("docker", ["stats", "--no-stream", "--format", "{{.Name}}\t{{.MemUsage}}"], { encoding: "utf8", timeout: 120_000 }).split("\n");
  } catch {
    return 0;
  }
  const units = { B: 1 / 1024 ** 3, KiB: 1 / 1024 ** 2, MiB: 1 / 1024, GiB: 1, kB: 1e3 / 1024 ** 3, MB: 1e6 / 1024 ** 3, GB: 1e9 / 1024 ** 3 };
  let total = 0;
  for (const line of lines) {
    const [name, usage] = line.split("\t");
    if (!name || !usage || !name.startsWith(`${stack}-`)) continue;
    const match = usage.trim().match(/^([\d.]+)\s*([A-Za-z]+)/);
    if (match) total += Number(match[1]) * (units[match[2]] ?? 0);
  }
  return total;
}

if (process.argv.includes("--list")) {
  CASES.forEach((c, i) => console.log(`${i + 1} ${c.id} (npm run ${c.script}; requires: ${c.requires.join(", ") || "none"}; stack: ${c.stack ?? "none"})`));
  process.exit(0);
}

const only = option("--only");
if (only !== undefined && (option("--from") !== undefined || option("--to") !== undefined)) fail("--only does not combine with --from or --to");
const first = position(option("--from"), 0);
const last = position(option("--to"), IDS.length - 1);
if (first > last) fail("--from lies after --to");
const requested = new Set(only === undefined ? IDS.slice(first, last + 1) : only.split(",").map((value) => IDS[position(value.trim())]));
const selected = new Set(requested);
const expand = (id) => CASES.find((c) => c.id === id).requires.forEach((r) => { selected.add(r); expand(r); });
[...requested].forEach(expand);
const expanded = [...selected].filter((id) => !requested.has(id));
const inventory = CASES.map(({ id, script, requires, stack }) => ({ id, script, requires, stack }));

const release = takeLock();
// the files as last measured: at the start, before and after every group, and
// at the end, where the verdict counts only passes on the ending files
const startSource = sourceIdentity();
if (startSource === null) fail("no group runs on files that could not be observed");
let current = startSource;
// set once an observation of the files failed during the run: no further group
// starts, and the run is not approved
let unobserved = false;
let state = existsSync(JOURNAL) ? JSON.parse(readFileSync(JOURNAL, "utf8")) : undefined;
const memory = state?.memory ?? {};
// a journal of another inventory or of the earlier format starts afresh; the
// measured memory of the groups stays
if (!state || state.version !== 2 || JSON.stringify(state.inventory) !== JSON.stringify(inventory)) {
  state = { version: 2, inventory, last: {}, running: [], attempts: [], memory };
}
if (process.argv.includes("--again")) state.last = {};
const interrupted = [state.running ?? []].flat().filter(Boolean);
if (interrupted.length) console.log(`regression: resuming, interrupted: ${interrupted.join(", ")}`);
state.running = [];
state.memory = memory;
save(state);

const greenNow = (id) => state.last[id]?.outcome === "passed" && state.last[id].source === current;
const neverGreen = (id) => state.last[id]?.outcome !== "passed";

/** runs one group, its output prefixed with its id; resolves with its exit code */
function runCase(c) {
  return new Promise((done) => {
    // the locked file as descriptor 3 keeps the lock while the group runs
    const child = spawn("npm", ["run", c.script], { stdio: ["ignore", "pipe", "pipe", lockFd] });
    const prefix = (stream, out) => {
      let rest = "";
      stream.on("data", (chunk) => {
        const lines = (rest + chunk).split("\n");
        rest = lines.pop();
        for (const line of lines) out.write(`[${c.id}] ${line}\n`);
      });
      stream.on("end", () => rest && out.write(`[${c.id}] ${rest}\n`));
    };
    prefix(child.stdout, process.stdout);
    prefix(child.stderr, process.stderr);
    let peak = 0;
    const sample = () => { if (c.stack) peak = Math.max(peak, stackGB(c.stack)); };
    const timer = c.stack ? setInterval(sample, SAMPLE_MS) : undefined;
    child.on("close", (code) => {
      if (timer) clearInterval(timer);
      if (peak > 0) state.memory[c.id] = Number(peak.toFixed(2));
      done(code ?? 1);
    });
  });
}

// first what never passed or failed last, then the catch-up of what passed on
// other files; a group green on the current files does not run again
const ended = new Map();
const blocked = new Map();
const kind = (id) => (neverGreen(id) ? "repair" : "catch-up");
const due = () => CASES
  .filter((c) => selected.has(c.id) && !greenNow(c.id) && !ended.has(c.id) && !blocked.has(c.id))
  .sort((a, b) => Number(kind(a.id) === "catch-up") - Number(kind(b.id) === "catch-up"));
const running = new Map();
for (;;) {
  for (const c of due()) {
    if (running.has(c.id)) continue;
    if (running.size >= WORKERS || unobserved) break;
    // the files the group would start on: its prerequisites count only when
    // they passed on these same files
    const before = sourceIdentity();
    current = before;
    if (before === null) {
      unobserved = true;
      break;
    }
    const missing = c.requires.filter((r) => !greenNow(r));
    if (missing.some((r) => ended.get(r) === "failed" || blocked.has(r) || !selected.has(r))) {
      // a failed, blocked or unselected prerequisite: the group stays blocked in this run
      blocked.set(c.id, missing);
      console.log(`regression: ${c.id} blocked by ${missing.join(", ")}`);
      continue;
    }
    if (missing.length) continue;
    const lock = c.lock ?? c.stack;
    if (lock && [...running.values()].some((r) => (r.case.lock ?? r.case.stack) === lock)) continue;
    const need = state.memory[c.id] ?? c.memoryGB;
    const free = availableGB();
    if (running.size > 0 && free - need < RESERVE_GB) {
      console.log(`regression: ${c.id} waits, ${free.toFixed(1)}GB available, it needs ${need}GB and ${RESERVE_GB}GB stay free`);
      continue;
    }
    const startedAt = Date.now();
    const runKind = kind(c.id);
    state.running.push(c.id);
    save(state);
    console.log(`\n=== regression ${runKind}: ${c.id} (npm run ${c.script}), ${free.toFixed(1)}GB available`);
    running.set(c.id, { case: c, promise: runCase(c).then((code) => ({ c, code, startedAt, runKind, before })) });
  }
  if (running.size === 0) break;
  // the next start waits for a group to end: its slot, its stack or its memory
  const { c, code, startedAt, runKind, before } = await Promise.race([...running.values()].map((r) => r.promise));
  running.delete(c.id);
  // a group passes only on files that did not change while it ran; a change,
  // also one written back byte for byte, leaves no pass to reuse
  const after = sourceIdentity();
  current = after;
  if (after === null) unobserved = true;
  const outcome = code !== 0 ? "failed" : before === after ? "passed" : "invalidated";
  const record = { id: c.id, kind: runKind, source: before, ...(before === after ? {} : { sourceAfter: after }), seconds: Math.round((Date.now() - startedAt) / 1000), exit: code, outcome, memoryGB: state.memory[c.id] ?? null };
  state.attempts.push(record);
  state.last[c.id] = record;
  ended.set(c.id, outcome === "passed" ? "passed" : "failed");
  state.running = state.running.filter((id) => id !== c.id);
  save(state);
  console.log(`=== regression: ${c.id} ${outcome} in ${record.seconds}s${record.memoryGB ? `, peak ${record.memoryGB}GB` : ""}${outcome === "invalidated" ? (after === null ? "; the files could not be observed when it ended" : `; the files changed while it ran (${before.slice(0, 12)} → ${after.slice(0, 12)})`) : ""}`);
}
release();

// the verdict counts only passes on the files the run ends with
current = sourceIdentity();
const green = IDS.filter(greenNow);
const failed = IDS.filter((id) => ["failed", "invalidated"].includes(state.last[id]?.outcome));
const approved = !unobserved && green.length === IDS.length;
const pct = (n) => `${((100 * n) / IDS.length).toFixed(0)}%`;
console.log(current === null || unobserved
  ? "\nregression: the files could not be observed during the run, so nothing is approved"
  : `\nregression: files ${current.slice(0, 12)}${current === startSource ? "" : `, changed during the run from ${startSource.slice(0, 12)}`}`);
console.log(`regression: ${green.length}/${IDS.length} passed on the current files (${pct(green.length)}), ${failed.length} failed or invalidated (${pct(failed.length)})${failed.length ? `: ${failed.join(", ")}` : ""}, ${IDS.length - green.length - failed.length} pending or blocked; selected ${selected.size}${expanded.length ? `, added as prerequisite: ${expanded.join(", ")}` : ""}; journal ${JOURNAL}`);
console.log(approved ? "regression: APPROVED, every group passed on the current files" : "regression: NOT approved yet");
process.exit(!unobserved && [...selected].every(greenNow) ? 0 : 1);
