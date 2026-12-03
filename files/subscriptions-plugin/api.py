"""Subscription login API for the Hermes dashboard plugin.

Exposes one endpoint mounted at /api/plugins/subscriptions/:
  GET /login-url — {"url": LITELLM_SUBSCRIPTION_LOGIN_URL}, "" when unset

The dashboard serves it behind its login. The start of the dashboard has
already refused a malformed value (hermes_subscription_login_url.install).
"""

from fastapi import APIRouter

from hermes_subscription_login_url import login_url

router = APIRouter()


@router.get("/login-url")
async def get_login_url():
    """The address where the operator signs in to the model subscriptions."""
    return {"url": login_url()}
