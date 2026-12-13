#!/usr/bin/env bash
# Pipeline contract: the caller workflow .github/workflows/docker.yml gives the
# reusable workflow of mwaeckerlin/scratch the input test-jobs, so the pipeline
# runs the tests in one job per range and architecture beside the build:
#
#   - test-jobs is a JSON list of `npm run <script>` commands, and every script
#     exists in package.json
#   - every listed script runs tests/regression.mjs with --only on the images
#     the build job pushed (HERMES_PRODUCT_IMAGES), and the ranges together
#     hold every group of `npm test` exactly once; a prerequisite such as the
#     build runs in each range that needs it
#
# Usage: tests/pipeline-contract.sh
set -uo pipefail
cd "$(dirname "$0")/.."

echo "==> Pipeline contract"
node --input-type=module - << 'CHECK'
import { execFileSync } from "node:child_process"
import { readFileSync } from "node:fs"

let failed = 0
const pass = (name) => console.log(`  PASS  ${name}`)
const fail = (name, reason) => { failed++; console.log(`  FAIL  ${name}: ${reason}`) }

const workflow = readFileSync(".github/workflows/docker.yml", "utf8")
const line = workflow.split("\n").find((text) => /^\s+test-jobs:\s/.test(text))
let commands = []
try {
  commands = JSON.parse(line.replace(/^\s+test-jobs:\s*'(.*)'\s*$/, "$1"))
} catch {}
if (Array.isArray(commands) && commands.length > 1 && commands.every((c) => typeof c === "string")) pass("workflow_sets_test_jobs")
else fail("workflow_sets_test_jobs", `.github/workflows/docker.yml gives no JSON list of several commands as test-jobs: ${line ?? "no line"}`)

const scripts = JSON.parse(readFileSync("package.json", "utf8")).scripts
// the groups of `npm test` with their prerequisites, as tests/regression.mjs --list names them
const groups = execFileSync("node", ["tests/regression.mjs", "--list"], { encoding: "utf8" })
  .split("\n").filter(Boolean).map((text) => {
    const requires = text.match(/requires: ([^;]*);/)?.[1] ?? "none"
    return { id: text.split(" ")[1], requires: requires === "none" ? [] : requires.split(", ") }
  })
const ids = groups.map((group) => group.id)
const prerequisites = new Set(groups.flatMap((group) => group.requires))
const covered = []
for (const command of commands) {
  const name = command.match(/^npm run (\S+)$/)?.[1]
  const script = name && scripts[name]
  const only = script?.match(/^HERMES_PRODUCT_IMAGES=\S+ REGRESSION_JOURNAL=\S+ node tests\/regression\.mjs --only (\S+)$/)?.[1]
  if (!script) fail("test_job_is_an_npm_script", `${command} names no script of package.json`)
  else if (!only) fail("test_job_tests_the_pushed_images", `${name} is not «HERMES_PRODUCT_IMAGES=… REGRESSION_JOURNAL=… node tests/regression.mjs --only …»: ${script}`)
  else covered.push(...only.split(","))
}
if (!failed) pass("test_jobs_are_npm_scripts_on_the_pushed_images")
// a prerequisite such as the build runs in every range that needs it
const missing = ids.filter((id) => !covered.includes(id) && !prerequisites.has(id))
const twice = covered.filter((id, at) => covered.indexOf(id) !== at)
const unknown = covered.filter((id) => !ids.includes(id))
if (ids.length && !missing.length && !twice.length && !unknown.length) pass("ranges_hold_every_group_once")
else fail("ranges_hold_every_group_once", `missing: ${missing.join(", ") || "none"}; twice: ${twice.join(", ") || "none"}; unknown: ${unknown.join(", ") || "none"}`)

console.log(`\n==> Pipeline contract results: ${failed ? "failed" : "passed"}`)
process.exit(failed ? 1 : 0)
CHECK
