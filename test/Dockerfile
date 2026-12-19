# Python tests against the built images. The gateway image carries the hermes
# virtualenv, the config renderer and its templates; the dashboard plugins are
# taken from the dashboard image. Every file under test is copied out of the
# image that ships it, into the layout of this repository, so the tests read
# what is deployed and not the working tree. GATEWAY_IMAGE and DASHBOARD_IMAGE
# name the images of this checkout that `npm run build:check` built.
ARG GATEWAY_IMAGE
ARG DASHBOARD_IMAGE
FROM ${DASHBOARD_IMAGE} AS dashboard
FROM ${GATEWAY_IMAGE}
USER root
RUN mkdir -p /work/files/todo-plugin /work/files/pairing-plugin /work/files/subscription-login-plugin /work/files/sandbox-paths-plugin /work/home \
 && cp /render-config.py /work/files/render-config.py \
 && cp /config.yaml.j2.default /work/files/config.yaml.j2 \
 && cp /hindsight-config.json.j2 /work/files/hindsight-config.json.j2 \
 && cp /check-isolation.py /work/files/check-isolation.py \
 && cp /opt/hermes/plugins/subscription-login/__init__.py /opt/hermes/plugins/subscription-login/plugin.yaml /work/files/subscription-login-plugin/ \
 && cp /opt/hermes/plugins/sandbox-paths/__init__.py /opt/hermes/plugins/sandbox-paths/plugin.yaml /work/files/sandbox-paths-plugin/ \
 && cp /usr/local/share/hermes/agent-state-folders /work/files/agent-state-folders
COPY --from=dashboard /opt/hermes/plugins/todo/dashboard/api.py /opt/hermes/plugins/todo/dashboard/storage.py /work/files/todo-plugin/
COPY --from=dashboard /opt/hermes/plugins/pairing/dashboard/api.py /work/files/pairing-plugin/
COPY --from=dashboard /opt/hermes/plugins/subscriptions/dashboard/api.py /work/files/subscriptions-plugin/
COPY --from=dashboard /opt/hermes-subscription-login/hermes_subscription_login_url.py /opt/hermes-subscription-login/install.py /work/files/subscription-login/
COPY --from=dashboard /opt/hermes-base-path/hermes_base_path.py /opt/hermes-base-path/install-hook.py /work/files/base-path/
COPY --from=dashboard /opt/hermes-dashboard-oidc/hermes_dashboard_oidc.py /opt/hermes-dashboard-oidc/install.py /work/files/dashboard-oidc/
# the hermes virtualenv carries no pip, and uv is a package of hermes' own
# package manager, off the PATH; pm.uv_launcher names its binary
RUN cd /opt/hermes \
 && "$(/opt/hermes/.venv/bin/python3 -c 'from pm import uv_launcher; print(uv_launcher("uv"))')" \
    pip install --no-cache --python /opt/hermes/.venv/bin/python3 pytest httpx
COPY tests/ /work/tests/
# /records holds what the scripted model of the isolation test records; a fresh
# volume mounted there, and on /opt/data, the home of hermes since the base
# image, takes over the owner hermes, so the test needs no root step
RUN chown -R hermes:hermes /work \
 && mkdir -p /records \
 && chown hermes:hermes /records
USER hermes
WORKDIR /work
ENV PYTHONPATH=/opt/hermes
# the Hindsight memory provider, installed the way the gateway entrypoint does
# on its first start; /opt/data is a volume, whose build-time content Docker
# drops, so the test home lies beside the tests
ENV HERMES_HOME=/work/home
RUN /opt/hermes/.venv/bin/hermes plugins install hindsight --yes-deps --enable
# the pytest plugin of the anyio that hermes ships imports CallSpec2, which
# pytest 9 marks as removed in 10, and «-W error» turns that into a failure
# before any test runs; no test here is asynchronous, so the plugin stays out
ENTRYPOINT ["/opt/hermes/.venv/bin/python3", "-m", "pytest", "-p", "no:cacheprovider", "-p", "no:anyio", "-W", "error"]
