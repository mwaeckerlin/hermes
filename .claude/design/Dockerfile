# the webdesign-scanner with the login of the hermes dashboard baked in
FROM mwaeckerlin/webdesign-scanner
USER root
COPY workflow.yaml /etc/webdesign-scanner/
RUN ${ALLOW_USER} /etc/webdesign-scanner
USER ${RUN_USER}
ENV WORKFLOW_FILE="/etc/webdesign-scanner/workflow.yaml"
