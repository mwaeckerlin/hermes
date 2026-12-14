# pytest with Playwright, Chromium and Firefox, run as an unprivileged user,
# with the Python packages of the browser suite of tests/base-path, which
# tests/audit.sh audits
FROM python:slim
ENV PLAYWRIGHT_BROWSERS_PATH=/opt/playwright
# pip installs as root into the image, which python:slim lets it warn about
ENV PIP_ROOT_USER_ACTION=ignore
WORKDIR /tests
# the Node.js driver of Playwright needs libatomic, which python:slim no longer carries
RUN apt-get update && apt-get install -y --no-install-recommends libatomic1 && rm -rf /var/lib/apt/lists/*
COPY --from=base-path-browser requirements.txt ./
RUN pip install --no-cache-dir -r requirements.txt
RUN playwright install --with-deps chromium firefox
RUN useradd --create-home tester
# the browser state that test_oidc_restart.py keeps across the restart of the
# dashboard; a new volume takes over the owner of this directory
RUN mkdir /state && chown tester:tester /state
COPY conftest.py test_*.py ./
USER tester
CMD ["pytest", "-v", "--tb=short", "-W", "error", "-p", "no:cacheprovider"]
