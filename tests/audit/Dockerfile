# pip-audit for tests/audit.sh: the requirements of the browser suite of
# tests/base-path. pip-audit resolves them when a container of this image
# starts, so its advisories are those of that moment; it runs as an
# unprivileged user.
FROM python:slim
# pip installs as root into the image, which python:slim lets it warn about
ENV PIP_ROOT_USER_ACTION=ignore
RUN pip install --no-cache-dir pip-audit
RUN useradd --create-home auditor
USER auditor
WORKDIR /audit
COPY --from=browser requirements.txt browser.txt
