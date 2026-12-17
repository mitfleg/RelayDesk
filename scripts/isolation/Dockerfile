FROM node:22-bookworm-slim@sha256:bb1bfa8eeb0ecbb463fc52f1b689d147b73f53cc57ab6cf0d22eb27504e27070
ARG AGENT_PACKAGE=@anthropic-ai/claude-code@2.1.348
ARG AGENT_KIND=claude
RUN if [ -n "$AGENT_PACKAGE" ] && [ "$AGENT_KIND" != "bash" ]; then \
      npm install -g --ignore-scripts --no-fund --no-audit "$AGENT_PACKAGE" && npm cache clean --force; \
    fi
USER node
WORKDIR /home/node
ENV DISABLE_AUTOUPDATER=1 CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 DISABLE_TELEMETRY=1 DISABLE_ERROR_REPORTING=1 NODE_USE_ENV_PROXY=1
