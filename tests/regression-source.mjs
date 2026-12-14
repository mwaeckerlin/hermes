// Source contract of tests/regression.mjs, with the real command line in a
// temporary git checkout and a fake `npm` first in PATH that records which
// group runs and, on demand, writes a file while a group runs: a pass counts
// only for the files the group started and ended on, and the verdict only for
// the files the run ends with. No test group of the project runs.
//
// Usage: node tests/regression-source.mjs [<evidence file>]
import { spawnSync } from "node:child_process";
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const REGRESSION = resolve(dirname(fileURLToPath(import.meta.url)), "regression.mjs");
const EVIDENCE = process.argv[2];
const ROOT = mkdtempSync(join(tmpdir(), "regression-source-"));
const WORK = join(ROOT, "checkout");
const BIN = join(ROOT, "bin");
const RECORD = join(ROOT, "record.log");
const CONTROL = join(ROOT, "control.json");
const JOURNAL = join(ROOT, "journal", "regression.json");
const evidence = [];
let passed = 0;
const failed = [];

mkdirSync(WORK);
mkdirSync(BIN);
spawnSync("git", ["init", "-q"], { cwd: WORK });
writeFileSync(join(WORK, "source.txt"), "state A\n");
// the fake npm: `npm run <script>` appends the script to the record; for the
// script control.json names under `write`, it writes the given text into
// source.txt while the group runs; with `timeline`, it runs for `sleepMs` and
// appends its start and its end, each with the millisecond, to that file
writeFileSync(join(BIN, "npm"), `#!/usr/bin/env node
const { appendFileSync, readFileSync, writeFileSync } = require("node:fs");
const script = process.argv[3];
appendFileSync(${JSON.stringify(RECORD)}, script + "\\n");
const control = JSON.parse(readFileSync(${JSON.stringify(CONTROL)}, "utf8"));
if (control.write && control.write.script === script) writeFileSync("source.txt", control.write.text);
if (control.timeline) {
  appendFileSync(control.timeline, "start " + script + " " + Date.now() + "\\n");
  Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, control.sleepMs);
  appendFileSync(control.timeline, "end " + script + " " + Date.now() + "\\n");
}
`);
chmodSync(join(BIN, "npm"), 0o755);
// without the HERMES_PRODUCT_IMAGES of a range script, so no stand-in run asks
// the docker of the machine for its images; the check of the pulled images
// below sets it with a stand-in docker
const { HERMES_PRODUCT_IMAGES: rangeImages, ...callerEnv } = process.env;
const env = { ...callerEnv, PATH: `${BIN}:${process.env.PATH}`, REGRESSION_JOURNAL: JOURNAL, REGRESSION_WORKERS: "1", REGRESSION_MEMORY_RESERVE_GB: "0" };
const groups = spawnSync("node", [REGRESSION, "--list"], { encoding: "utf8" }).stdout
  .split("\n").filter(Boolean).map((line) => line.match(/^\d+ (\S+) \(npm run (\S+);/)).map((m) => ({ id: m[1], script: m[2] }));
const scriptOf = (id) => groups.find((g) => g.id === id).script;
const all = groups.map((g) => g.script);

/** one real invocation with the given control: its status, output, the scripts it ran and the journal */
function invoke(name, control) {
  writeFileSync(CONTROL, JSON.stringify(control));
  writeFileSync(RECORD, "");
  const result = spawnSync("node", [REGRESSION], { cwd: WORK, env, encoding: "utf8" });
  const output = `${result.stdout}${result.stderr}`;
  const journal = JSON.parse(readFileSync(JOURNAL, "utf8"));
  const run = { status: result.status, output, ran: readFileSync(RECORD, "utf8").split("\n").filter(Boolean), journal };
  const files = output.match(/regression: files .*/)?.[0] ?? "";
  evidence.push(`--- ${name}: exit ${run.status}, ran ${run.ran.length} groups\n${files}\n${output.split("\n").filter((l) => /invalidated|APPROVED|NOT approved/.test(l)).join("\n")}`);
  return run;
}

function check(name, ok, detail) {
  if (ok) {
    passed += 1;
    console.log(`  PASS  ${name}`);
  } else {
    failed.push(name);
    console.log(`  FAIL  ${name}: ${detail}`);
  }
}

const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);
const approved = (run) => run.output.includes("regression: APPROVED");

console.log("==> Source contract: tests/regression.mjs");
try {
  const docs = scriptOf("docs");
  const unit = scriptOf("unit");

  // a malformed memory reserve stops the run with its name, before any group
  const malformed = spawnSync("node", [REGRESSION, "--list"], { env: { ...env, REGRESSION_MEMORY_RESERVE_GB: "8GB" }, encoding: "utf8" });
  check("malformed_memory_reserve_is_named", malformed.status === 2 && malformed.stderr.includes("REGRESSION_MEMORY_RESERVE_GB is '8GB'"),
    `exit ${malformed.status}: ${malformed.stdout}${malformed.stderr}`);

  // on a CI runner one group runs at a time, also with REGRESSION_WORKERS=2 and
  // no memory reserve; the same run without CI starts two groups together,
  // which shows that the timeline catches an overlap. Each run has a journal
  // of its own, so every group runs
  const TIMELINE = join(ROOT, "timeline.log");
  const concurrency = (ci) => {
    writeFileSync(CONTROL, JSON.stringify({ timeline: TIMELINE, sleepMs: 300 }));
    writeFileSync(RECORD, "");
    writeFileSync(TIMELINE, "");
    const result = spawnSync("node", [REGRESSION], { cwd: WORK, encoding: "utf8",
      env: { ...env, CI: ci, REGRESSION_WORKERS: "2", REGRESSION_MEMORY_RESERVE_GB: "0", REGRESSION_JOURNAL: join(ROOT, `concurrency-${ci || "none"}`, "regression.json") } });
    // the most groups running at once; at the same millisecond an end counts before a start
    const events = readFileSync(TIMELINE, "utf8").split("\n").filter(Boolean).map((line) => line.split(" "))
      .sort((a, b) => Number(a[2]) - Number(b[2]) || Number(a[0] === "start") - Number(b[0] === "start"));
    let open = 0;
    let peak = 0;
    for (const [what] of events) {
      open += what === "start" ? 1 : -1;
      peak = Math.max(peak, open);
    }
    evidence.push(`--- concurrency with CI='${ci}': exit ${result.status}, ${events.length / 2} groups, at most ${peak} at once`);
    return { status: result.status, peak, groups: events.length / 2, output: `${result.stdout}${result.stderr}` };
  };
  const local = concurrency("");
  const ci = concurrency("true");
  check("ci_runs_one_group_at_a_time", local.peak === 2 && ci.status === 0 && ci.groups === all.length && ci.peak === 1,
    `without CI at most ${local.peak} at once; with CI=true exit ${ci.status}, ${ci.groups} groups, at most ${ci.peak} at once: ${ci.output.slice(-400)}`);

  // unchanged files: every group passes, the run is approved, and the next run
  // has nothing left to do
  const first = invoke("unchanged files, first run", {});
  check("unchanged_files_are_approved", first.status === 0 && approved(first) && same([...first.ran].sort(), [...all].sort()), `exit ${first.status}, ran ${first.ran.join(" ")}`);
  const again = invoke("unchanged files, next run", {});
  check("unchanged_files_run_nothing_again", again.status === 0 && approved(again) && same(again.ran, []), `exit ${again.status}, ran ${again.ran.join(" ")}`);

  // a change while a group runs: that group leaves no pass, and the run is not
  // approved for files that no longer exist; a change between the runs makes
  // every group due again, docs first
  writeFileSync(join(WORK, "source.txt"), "state A2\n");
  const changed = invoke("a change while docs runs", { write: { script: docs, text: "state B\n" } });
  const docsRecord = changed.journal.last.docs;
  check("change_during_a_group_is_not_approved", changed.status !== 0 && !approved(changed) && docsRecord.outcome === "invalidated" && docsRecord.source !== docsRecord.sourceAfter,
    `exit ${changed.status}, docs ${JSON.stringify(docsRecord)}`);
  evidence.push(`docs record: source ${docsRecord.source}, sourceAfter ${docsRecord.sourceAfter}`);
  // the next run measures again: everything passes on state B
  const settled = invoke("after the change, next run", {});
  check("next_run_reruns_only_the_invalidated_group", settled.status === 0 && approved(settled) && same(settled.ran, [docs]), `exit ${settled.status}, ran ${settled.ran.join(" ")}`);

  // the same content written back while unit runs: the modification time
  // changed, so unit leaves no pass, and the resumed run starts with it
  writeFileSync(join(WORK, "source.txt"), "state C\n");
  const restored = invoke("unit writes the same content back", { write: { script: unit, text: "state C\n" } });
  const unitRecord = restored.journal.last.unit;
  check("byte_identical_restore_invalidates_the_group", restored.status !== 0 && !approved(restored) && unitRecord.outcome === "invalidated",
    `exit ${restored.status}, unit ${JSON.stringify(unitRecord)}`);
  evidence.push(`unit record: source ${unitRecord.source}, sourceAfter ${unitRecord.sourceAfter}`);
  const resumed = invoke("resume after the restore", {});
  check("resume_reruns_the_invalidated_group_first", resumed.status === 0 && approved(resumed) && resumed.ran[0] === unit && resumed.ran.includes(unit),
    `exit ${resumed.status}, ran ${resumed.ran.join(" ")}`);

  // with HERMES_PRODUCT_IMAGES, as in the range scripts, the ids of the images
  // count toward the identity: a fake docker first in PATH answers
  // `docker image inspect` with the id in image-id.txt; on unchanged files and
  // images nothing runs again, and a newly pulled image runs every group again
  const DOCKER_BIN = join(ROOT, "docker-bin");
  const IMAGE_ID = join(ROOT, "image-id.txt");
  mkdirSync(DOCKER_BIN);
  writeFileSync(join(DOCKER_BIN, "docker"), `#!/usr/bin/env node
const args = process.argv.slice(2);
if (args[0] !== "image" || args[1] !== "inspect") process.exit(1);
console.log(require("node:fs").readFileSync(${JSON.stringify(IMAGE_ID)}, "utf8").trim() + " " + args.at(-1));
`);
  chmodSync(join(DOCKER_BIN, "docker"), 0o755);
  const imagesEnv = { ...env, PATH: `${DOCKER_BIN}:${env.PATH}`, HERMES_PRODUCT_IMAGES: "registry.invalid/hermes", REGRESSION_JOURNAL: join(ROOT, "images-journal", "regression.json") };
  const imagesRun = () => {
    writeFileSync(CONTROL, JSON.stringify({}));
    writeFileSync(RECORD, "");
    const result = spawnSync("node", [REGRESSION], { cwd: WORK, env: imagesEnv, encoding: "utf8" });
    return { status: result.status, ran: readFileSync(RECORD, "utf8").split("\n").filter(Boolean), output: `${result.stdout}${result.stderr}` };
  };
  writeFileSync(IMAGE_ID, "sha256:aaaa");
  const pulled = imagesRun();
  const unchangedImages = imagesRun();
  writeFileSync(IMAGE_ID, "sha256:bbbb");
  const newImages = imagesRun();
  evidence.push(`--- pulled images: first run ${pulled.ran.length} groups, same images ${unchangedImages.ran.length}, new images ${newImages.ran.length}`);
  check("pulled_images_count_toward_the_identity", pulled.status === 0 && same([...pulled.ran].sort(), [...all].sort())
    && unchangedImages.status === 0 && same(unchangedImages.ran, []) && newImages.status === 0 && same([...newImages.ran].sort(), [...all].sort()),
    `first exit ${pulled.status}, ran ${pulled.ran.length}; same images exit ${unchangedImages.status}, ran ${unchangedImages.ran.join(" ")}; new images exit ${newImages.status}, ran ${newImages.ran.length}: ${newImages.output.slice(-300)}`);

  // a change after build passed and before build-test is admitted: a fake git
  // first in PATH changes source.txt on the first listing of the files after
  // the journal shows build passed, which is the measurement build-test is
  // admitted on; build-test must not start on the prerequisite of other files,
  // and the resumed run builds again before build-test
  const build = scriptOf("build");
  const buildTest = scriptOf("build-test");
  const SECOND = join(ROOT, "second");
  const GIT_BIN = join(ROOT, "git-bin");
  const ARMED = join(ROOT, "armed");
  const CHANGED = join(ROOT, "changed");
  const FAILING = join(ROOT, "failing");
  const realGit = spawnSync("bash", ["-c", "command -v git"], { encoding: "utf8" }).stdout.trim();
  mkdirSync(SECOND);
  mkdirSync(GIT_BIN);
  spawnSync("git", ["init", "-q"], { cwd: SECOND });
  writeFileSync(join(SECOND, "source.txt"), "state A\n");
  writeFileSync(join(GIT_BIN, "git"), `#!/usr/bin/env node
const { existsSync, readFileSync, writeFileSync } = require("node:fs");
const { spawnSync } = require("node:child_process");
const buildPassed = () => {
  try {
    const journal = JSON.parse(readFileSync(process.env.REGRESSION_JOURNAL, "utf8"));
    return Boolean(journal.last && journal.last.build && journal.last.build.outcome === "passed");
  } catch {
    return false;
  }
};
if (process.argv[2] === "ls-files" && existsSync(${JSON.stringify(FAILING)}) && buildPassed()) {
  process.stderr.write("fatal: the listing failed on purpose\\n");
  process.exit(128);
}
if (process.argv[2] === "ls-files" && existsSync(${JSON.stringify(ARMED)}) && !existsSync(${JSON.stringify(CHANGED)})) {
  try {
    const journal = JSON.parse(readFileSync(process.env.REGRESSION_JOURNAL, "utf8"));
    if (journal.last && journal.last.build && journal.last.build.outcome === "passed") {
      writeFileSync("source.txt", "state B\\n");
      writeFileSync(${JSON.stringify(CHANGED)}, "1");
    }
  } catch {}
}
const result = spawnSync(${JSON.stringify(realGit)}, process.argv.slice(2), { stdio: "inherit" });
process.exit(result.status ?? 1);
`);
  chmodSync(join(GIT_BIN, "git"), 0o755);
  const secondEnv = { ...env, PATH: `${GIT_BIN}:${env.PATH}`, REGRESSION_JOURNAL: join(ROOT, "second-journal", "regression.json") };
  const second = (name, armed) => {
    writeFileSync(CONTROL, "{}");
    writeFileSync(RECORD, "");
    if (armed) writeFileSync(ARMED, "1"); else rmSync(ARMED, { force: true });
    const result = spawnSync("node", [REGRESSION, "--only", "build-test"], { cwd: SECOND, env: secondEnv, encoding: "utf8" });
    const output = `${result.stdout}${result.stderr}`;
    const run = { status: result.status, output, ran: readFileSync(RECORD, "utf8").split("\n").filter(Boolean),
      journal: JSON.parse(readFileSync(secondEnv.REGRESSION_JOURNAL, "utf8")) };
    evidence.push(`--- ${name}: exit ${run.status}, ran ${run.ran.join(" ") || "nothing"}\n${output.match(/regression: files .*/)?.[0] ?? ""}\n`
      + `build: ${JSON.stringify(run.journal.last.build ?? null)}\nbuild-test: ${JSON.stringify(run.journal.last["build-test"] ?? null)}`);
    return run;
  };
  const gap = second("a change after build passed, before build-test is admitted", true);
  check("dependent_does_not_start_on_a_prerequisite_of_other_files",
    existsSync(CHANGED) && gap.status !== 0 && same(gap.ran, [build]) && gap.journal.last["build-test"] === undefined,
    `exit ${gap.status}, ran ${gap.ran.join(" ")}, build-test ${JSON.stringify(gap.journal.last["build-test"])}`);
  const rebuilt = second("resume after the change", false);
  check("resume_builds_again_before_the_dependent",
    rebuilt.status === 0 && same(rebuilt.ran, [build, buildTest]) && rebuilt.journal.last["build-test"].source === rebuilt.journal.last.build.source,
    `exit ${rebuilt.status}, ran ${rebuilt.ran.join(" ")}`);

  // the files cannot be observed: in a directory git does not know, no group
  // starts and nothing is approved; the same directory as a git checkout passes
  const PLAIN = join(ROOT, "plain");
  mkdirSync(PLAIN);
  writeFileSync(join(PLAIN, "source.txt"), "state A\n");
  const plainEnv = { ...env, REGRESSION_JOURNAL: join(ROOT, "plain-journal", "regression.json") };
  const plain = (name) => {
    writeFileSync(CONTROL, "{}");
    writeFileSync(RECORD, "");
    const result = spawnSync("node", [REGRESSION], { cwd: PLAIN, env: plainEnv, encoding: "utf8" });
    const run = { status: result.status, output: `${result.stdout}${result.stderr}`, ran: readFileSync(RECORD, "utf8").split("\n").filter(Boolean) };
    evidence.push(`--- ${name}: exit ${run.status}, ran ${run.ran.length} groups\n${run.output.split("\n").filter((l) => /could not|APPROVED|NOT approved|regression: files/.test(l)).join("\n")}`);
    return run;
  };
  const unlisted = plain("a directory git does not know");
  check("unobserved_files_start_no_group", unlisted.status === 2 && unlisted.output.includes("could not list the files") && same(unlisted.ran, []) && !approved(unlisted),
    `exit ${unlisted.status}, ran ${unlisted.ran.join(" ")}: ${unlisted.output}`);
  spawnSync("git", ["init", "-q"], { cwd: PLAIN });
  const listed = plain("the same directory as a git checkout");
  check("observed_files_of_the_same_directory_pass", listed.status === 0 && approved(listed) && same([...listed.ran].sort(), [...all].sort()),
    `exit ${listed.status}, ran ${listed.ran.join(" ")}`);

  // the observation fails during the run, after build passed: build-test does
  // not start, and the run is not approved
  // an empty journal, so build passes in this run before the listing fails
  rmSync(join(ROOT, "second-journal"), { recursive: true, force: true });
  writeFileSync(join(SECOND, "source.txt"), "state C\n");
  writeFileSync(FAILING, "1");
  const broken = second("the listing fails after build passed", false);
  rmSync(FAILING, { force: true });
  check("failed_observation_during_the_run_starts_nothing_more_and_approves_nothing",
    broken.status === 1 && same(broken.ran, [build]) && !approved(broken) && broken.output.includes("could not be observed"),
    `exit ${broken.status}, ran ${broken.ran.join(" ")}: ${broken.output}`);
} finally {
  rmSync(ROOT, { recursive: true, force: true });
}

if (EVIDENCE) writeFileSync(EVIDENCE, `${evidence.join("\n")}\n`);
console.log(`\n==> Source contract results: ${passed} passed, ${failed.length} failed`);
if (failed.length) {
  console.log(`==> Failed contracts: ${failed.join(" ")}`);
  process.exit(1);
}
