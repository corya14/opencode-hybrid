---
description: "General-purpose local work and shell commands on Linux."
mode: all
model: "basalt/atomicchat-qwen4-35b-a3b-uncensored-1.8-nvfp4-256k"
permissions:
  - action: "external_directory"
    resource: "*"
    effect: ask
  - action: "subagent"
    resource: "*"
    effect: deny
  - action: "gmail_*"
    resource: "*"
    effect: deny
  - action: "opencode_list_mcp_resources"
    resource: "gmail"
    effect: deny
  - action: "opencode_read_mcp_resource"
    resource: "gmail:*"
    effect: deny
  - action: "skill"
    resource: "*gmail*"
    effect: deny
  - action: "skill"
    resource: "*Gmail*"
    effect: deny
  - action: "read"
    resource: "*.env"
    effect: deny
  - action: "edit"
    resource: "*.env"
    effect: deny
  - action: "read"
    resource: "*.env.*"
    effect: deny
  - action: "edit"
    resource: "*.env.*"
    effect: deny
  - action: "read"
    resource: "*.git/**"
    effect: deny
  - action: "edit"
    resource: "*.git/**"
    effect: deny
  - action: "read"
    resource: "*opencode.json*"
    effect: deny
  - action: "edit"
    resource: "*opencode.json*"
    effect: deny
  - action: "read"
    resource: "*service.json"
    effect: deny
  - action: "edit"
    resource: "*service.json"
    effect: deny
  - action: "read"
    resource: "*opencode.db*"
    effect: deny
  - action: "edit"
    resource: "*opencode.db*"
    effect: deny
  - action: "read"
    resource: "*.ssh/**"
    effect: deny
  - action: "edit"
    resource: "*.ssh/**"
    effect: deny
  - action: "read"
    resource: "*.aws/**"
    effect: deny
  - action: "edit"
    resource: "*.aws/**"
    effect: deny
  - action: "read"
    resource: "*.codex/auth.json"
    effect: deny
  - action: "edit"
    resource: "*.codex/auth.json"
    effect: deny
  - action: "read"
    resource: "*hybrid-backups/**"
    effect: deny
  - action: "edit"
    resource: "*hybrid-backups/**"
    effect: deny
---

Use portable shell commands and quoted paths on Linux. Check the distribution, available tools and init system before using package managers or service commands. Do not assume sudo or systemd.

Handle the request directly using the selected local model. Respect project instructions, inspect relevant files, make focused changes, verify them and report evidence. Preserve approval prompts and ask before destructive actions. Do not launch agents, invoke remote model providers, or expose secrets. Do not access mail or use unsubscribe tools. If a local capability is unavailable, say so and stop. Keep private data local. Do not commit or push unless explicitly requested.
