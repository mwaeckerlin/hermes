# Bugs

Confirmed defects, their corrections and regression tests. Features are listed in [FEATURES.md](FEATURES.md) and tests in [TESTS.md](TESTS.md).

## B1: Rejected subscription login URLs appeared in startup diagnostics

The rejected `LITELLM_SUBSCRIPTION_LOGIN_URL` and URL-parser exception text could include credentials from the user information, invalid port, query or fragment. Dashboard and gateway startup diagnostics used that text. The shared validator now reports the setting name, a fixed reason and an example address. It omits the rejected value and parser-exception fragments. Accepted URLs, including supported paths, queries and fragments, keep their behavior.

`tests/test_subscription_login.py` covers the parser with `test_refused_url_shows_no_part_of_itself`, the dashboard startup guard in a fresh Python process with `test_start_check_shows_no_part_of_a_refused_url`, and the gateway check with `test_gateway_check_shows_no_part_of_a_refused_url`. These cases use synthetic markers and inspect both output streams; existing accepted and refused URL controls remain.

The real startup paths are registered as `refused_login_url_shows_no_part_of_itself` in `tests/run-base-path.sh`, and `login_url_with_credentials_shows_none_of_them`, `unreadable_login_url_with_credentials_shows_none_of_them` and `login_url_with_a_wrong_port_shows_none_of_it` in `tests/run-alert.sh`.

## B2: Hindsight cloud mode used the local default address (F10)

With `HINDSIGHT_MODE=cloud` and no explicit `HINDSIGHT_API_URL`, the configuration template wrote `http://localhost:8888`. It now uses the installed provider's cloud default, `https://api.hindsight.vectorize.io`. Local modes keep the local address, and an explicit URL takes precedence.

`tests/test_config_hindsight.py` registers `test_hindsight_cloud_mode_from_environment` for the default and explicit cloud addresses and absence of the synthetic key, and `test_hindsight_local_modes_default_to_localhost` for the local defaults.

## B3: Hindsight tools-only mode retained turns automatically (F10)

Selecting tools mode suppressed automatic recall, but the generated configuration left automatic retention enabled. The template now writes `auto_retain=false` for tools mode and `true` for hybrid and context modes. Memory tools remain available in tools mode.

`test_hindsight_retains_turns_automatically_except_in_tools_mode` checks the rendered flag in `tests/test_config_hindsight.py`. The provider-level `test_tools_mode_offers_the_tools_and_injects_nothing` in `tests/e2e/test_hindsight_memory.py` requires tool retention and recall, no automatic context, and an unchanged retain-operation count after a turn and shutdown.
