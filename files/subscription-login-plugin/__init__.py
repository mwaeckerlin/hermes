"""Gateway plugin: posts the login link of the model subscriptions into the
conversation whose request to a subscription model failed.

hermes fires the hook `api_request_error` for every failed model request of a
turn (agent/turn_api_error.py), with the keywords task_id, turn_id,
api_request_id, session_id, platform, model, provider, base_url, api_mode,
api_call_count, api_duration, started_at, ended_at, status_code, retry_count,
max_retries, retryable, reason, error={"type", "message"} and request. The
error text LiteLLM returns for a subscription whose login expired is not
fixed, so the plugin recognises a subscription model by its name, the prefix
HERMES_SUBSCRIPTION_MODEL_PREFIX (default "mysubs/"), and posts once per turn,
however often hermes retries in it.

The hook runs on a worker thread that carries the session of the turn, so
ctx.post_message reaches that conversation and no other.
"""
import asyncio
import logging
import os
import threading
from collections import OrderedDict

from hermes_subscription_login_url import login_url

logger = logging.getLogger(__name__)

PREFIX_VARIABLE = "HERMES_SUBSCRIPTION_MODEL_PREFIX"
DEFAULT_PREFIX = "mysubs/"
# turns already answered with the link; one entry per failed turn, a few
# dozen bytes each
REMEMBERED_TURNS = 1000


def model_prefix(environ=None):
    environ = os.environ if environ is None else environ
    return environ.get(PREFIX_VARIABLE, "").strip() or DEFAULT_PREFIX


def notice(model, status_code, url):
    status = f" with HTTP {status_code}" if status_code else ""
    return f"The model {model} failed{status}. Its subscription may need a new login: {url}"


class LoginNotice:
    """The callback of the hook api_request_error."""

    def __init__(self, ctx, url, prefix):
        self.ctx, self.url, self.prefix = ctx, url, prefix
        self._posted = OrderedDict()
        self._lock = threading.Lock()

    def _first_in_turn(self, key):
        with self._lock:
            if key in self._posted:
                return False
            self._posted[key] = True
            while len(self._posted) > REMEMBERED_TURNS:
                self._posted.popitem(last=False)
            return True

    def __call__(self, model="", status_code=None, session_id="", turn_id="", task_id="", api_request_id="", **_):
        if not str(model or "").startswith(self.prefix):
            return
        # every retry of a turn carries its own request id: the turn, else the
        # task of the turn names it
        turn = turn_id or task_id
        if not self._first_in_turn((session_id, turn or api_request_id)):
            return
        text = notice(model, status_code, self.url)
        try:
            loop = asyncio.get_running_loop()
        except RuntimeError:
            loop = None
        if loop is not None:
            loop.create_task(self._apost(text, session_id))
            return
        self._report(self.ctx.post_message(text), session_id)

    async def _apost(self, text, session_id):
        self._report(await self.ctx.apost_message(text), session_id)

    def _report(self, handle, session_id):
        if handle.ok:
            logger.info("subscription-login: login link posted into session %s", session_id)
        else:
            logger.warning("subscription-login: the login link did not reach session %s: %s",
                           session_id, handle.error)


def register(ctx):
    url = login_url()
    if not url:
        logger.info("subscription-login: %s is unset, no login link is posted", "LITELLM_SUBSCRIPTION_LOGIN_URL")
        return
    ctx.register_hook("api_request_error", LoginNotice(ctx, url, model_prefix()))
