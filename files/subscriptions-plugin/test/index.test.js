const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");
const vm = require("node:vm");
const { execFileSync } = require("node:child_process");

const root = path.join(__dirname, "..");
const bundlePath = path.join(root, "dist", "index.js");

execFileSync("npm", ["run", "build"], { cwd: root, stdio: "inherit" });

// Loads the bundle with the given login URL as the banner's state and returns
// the registrations, the rendered banner, every request it sent and every
// value it stored.
function load(url, answer = Promise.resolve({ url })) {
  const requests = [];
  const stored = [];
  const effects = [];
  const registered = {};
  const slots = {};
  const React = {
    createElement(type, props, ...children) {
      if (typeof type === "function") return type({ ...(props || {}), children });
      return { type, props: props || {}, children };
    },
    Fragment: Symbol("Fragment"),
  };
  const context = {
    window: {
      __HERMES_PLUGIN_SDK__: {
        React,
        hooks: {
          useState() {
            return [url, (value) => stored.push(value)];
          },
          useEffect(effect) {
            effects.push(effect);
          },
        },
        fetchJSON(requested) {
          requests.push(requested);
          return answer;
        },
      },
      __HERMES_PLUGINS__: {
        register(name, page) {
          registered[name] = page;
        },
        registerSlot(name, slot, component) {
          slots[`${name}:${slot}`] = component;
        },
      },
    },
  };
  context.React = React;
  vm.createContext(context);
  vm.runInContext(fs.readFileSync(bundlePath, "utf8"), context);
  const banner = slots["subscriptions:header-banner"];
  return { registered, slots, banner, tree: banner && banner(), effects, requests, stored };
}

function find(node, predicate, found = []) {
  if (Array.isArray(node)) node.forEach((child) => find(child, predicate, found));
  else if (node && typeof node === "object") {
    if (predicate(node)) found.push(node);
    find(node.children, predicate, found);
  }
  return found;
}

const LOGIN = "https://litellm.example.org/mysubs";

test("registers the banner below the navigation and no page of its own", () => {
  const { registered, slots } = load(LOGIN);
  assert.equal(typeof slots["subscriptions:header-banner"], "function");
  assert.deepEqual(Object.keys(slots), ["subscriptions:header-banner"]);
  assert.equal(registered.subscriptions(), null);
});

test("the banner links to the login URL in a new tab without the dashboard as opener", () => {
  const { tree } = load(LOGIN);
  const [link] = find(tree, (n) => n.type === "a");
  assert.equal(link.props.href, LOGIN);
  assert.equal(link.props.target, "_blank");
  assert.equal(link.props.rel, "noopener noreferrer");
  assert.equal(link.children.join(""), "Sign in");
  assert.equal(tree.props.className, "hermes-subscriptions-banner");
});

test("the banner asks the plugin API for the URL and keeps what it answers", async () => {
  const { effects, requests, stored } = load("");
  effects.forEach((effect) => effect());
  await new Promise((resolve) => setImmediate(resolve));
  assert.deepEqual(requests, ["/api/plugins/subscriptions/login-url"]);
  assert.deepEqual(stored, [""]);
  const answered = load("", Promise.resolve({ url: LOGIN }));
  answered.effects.forEach((effect) => effect());
  await new Promise((resolve) => setImmediate(resolve));
  assert.deepEqual(answered.stored, [LOGIN]);
});

test("without a URL, or when the API fails, nothing renders", async () => {
  assert.equal(load("").tree, null);
  const failed = load("", Promise.reject(new Error("401")));
  failed.effects.forEach((effect) => effect());
  await new Promise((resolve) => setImmediate(resolve));
  assert.deepEqual(failed.stored, [""]);
});
