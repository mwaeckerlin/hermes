/**
 * Subscription login plugin for the Hermes dashboard.
 *
 * A banner below the navigation with the link where the operator signs in to
 * the model subscriptions of LiteLLM, from LITELLM_SUBSCRIPTION_LOGIN_URL of
 * the dashboard. Without the variable the banner does not render.
 *
 * Bundled as an IIFE by esbuild inside the Docker build — never committed as
 * a built artifact. Uses window.__HERMES_PLUGIN_SDK__ which the dashboard
 * exposes (React, hooks, fetch helper).
 */

/* eslint-disable no-undef */
const {
  React,
  hooks: { useState, useEffect },
  fetchJSON,
} = window.__HERMES_PLUGIN_SDK__;

function SubscriptionLoginBanner() {
  const [url, setUrl] = useState("");

  useEffect(() => {
    fetchJSON("/api/plugins/subscriptions/login-url")
      .then((d) => setUrl(d?.url || ""))
      .catch(() => setUrl(""));
  }, []);

  if (!url) return null;

  return (
    <div className="hermes-subscriptions-banner" role="note">
      <span>Model subscriptions</span>
      <a href={url} target="_blank" rel="noopener noreferrer">
        Sign in
      </a>
    </div>
  );
}

// the plugin has no page of its own; the banner is its work
window.__HERMES_PLUGINS__.register("subscriptions", () => null);
window.__HERMES_PLUGINS__.registerSlot("subscriptions", "header-banner", SubscriptionLoginBanner);
