# The real model of the OpenCode server in tests/opencode-delegation.sh:
# qwen3:0.6b on the CPU, pulled when the image is built, and from it the model
# delegation-model of the Modelfile, which samples with seed 7 at temperature
# 0, so the answer of a prompt stays the same from run to run. Ollama serves
# both through its OpenAI-compatible API under /v1. The context of 32768 tokens
# holds the system prompt and the tools OpenCode sends with each step.
FROM ollama/ollama:latest
ENV HOME=/var/lib/ollama \
    OLLAMA_MODELS=/var/lib/ollama/models \
    OLLAMA_HOST=0.0.0.0:11434 \
    OLLAMA_CONTEXT_LENGTH=32768
RUN install -d -o 65534 -g 65534 /var/lib/ollama
USER 65534:65534
COPY Modelfile /var/lib/ollama/Modelfile
# the server of the build step ends with the step; the key pair it creates
# stays out of the image, the server of the container creates its own
RUN ollama serve & \
    for attempt in $(seq 60); do ollama list > /dev/null 2>&1 && break; sleep 1; done; \
    ollama pull qwen3:0.6b && ollama create delegation-model -f /var/lib/ollama/Modelfile \
    && rm -f /var/lib/ollama/.ollama/id_ed25519 /var/lib/ollama/.ollama/id_ed25519.pub
EXPOSE 11434
HEALTHCHECK --interval=5s --timeout=5s --retries=60 CMD ["ollama", "list"]
