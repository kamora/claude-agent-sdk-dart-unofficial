# claude_agent_sdk_unofficial

> **Unofficial.** This package is not affiliated with, endorsed by or supported by Anthropic. It is a community port
> of Anthropic's MIT-licensed [Claude Agent SDK for Python](https://github.com/anthropics/claude-agent-sdk-python) to
> Dart. "Claude" and "Claude Code" are Anthropic's names; they are used here only to say what this package works with.

A Dart library that drives an installed **Claude Code** CLI as an agent: it starts `claude`, talks to it over its
stream-json protocol, and gives you typed messages, tools that run in your own process, hooks and permission
callbacks.

## How it works

Like the official SDKs, this package does not contain the agent. The agent loop, the built-in tools, compaction,
settings and sign-in all live in the Claude Code CLI, which this package starts as a child process:

```
your Dart code  ──  this package  ──  stdin/stdout, JSON lines  ──  claude (Claude Code CLI)  ──  Claude
```

The package adds what runs on your side of that pipe: starting the process, mapping options to CLI flags, parsing
messages, the control protocol, and the callbacks the CLI makes into your process (permission checks, hooks, and
in-process MCP tools). It also reads the session transcripts Claude Code saves.

## Requirements

- **Claude Code**, installed separately and signed in. This package does not bundle it and has no sign-in of its own:
  the CLI authenticates however you set it up.
- macOS, Linux or Windows: somewhere a Dart program can start a process. Not iOS, Android or the web.
- Dart 3.8 or later.

## Install

Not on pub.dev yet; depend on the repository:

```yaml
dependencies:
  claude_agent_sdk_unofficial:
    git: https://github.com/hacpaka/claude-agent-sdk-dart-unofficial.git
```

## One prompt

```dart
import 'package:claude_agent_sdk_unofficial/claude_agent_sdk_unofficial.dart';

Future<void> main() async {
  await for (final m in query('What does this folder contain?', options: const ClaudeAgentOptions(maxTurns: 3))) {
    if (m is AssistantMessage) {
      print(m.text);
    }

    if (m is ResultMessage) {
      print('${m.subtype}, \$${m.totalCostUsd}');
    }
  }
}
```

As in the official SDKs, the system prompt is empty unless you set one. `PresetPrompt()` keeps Claude Code's own
prompt; `PresetPrompt(append: '...')` adds to it; `CustomPrompt('...')` replaces it.

## A conversation

```dart
final c = ClaudeSdkClient(options: const ClaudeAgentOptions(model: 'sonnet'));
await c.connect();
await c.query('Remember the number 42.');
await c.receiveResponse().drain<void>();
await c.query('Which number?');
await for (final m in c.receiveResponse()) {
  print(m);
}

await c.interrupt();          // stops a running turn
await c.setModel('haiku');    // and setPermissionMode, mcpStatus, contextUsage, control(...)
await c.disconnect();
```

## Tools in your process

```dart
final add = SdkMcpTool(
  name: 'add',
  description: 'Adds two numbers',
  inputSchema: schemaOf({'a': num, 'b': num}),
  handler: (args) async {
    return ToolResult.text('${(args['a'] as num) + (args['b'] as num)}');
  },
);

final options = ClaudeAgentOptions(
  mcpServers: {'calc': SdkServer(SdkMcpServer(name: 'calc', tools: [add]))},
  allowedTools: const ['mcp__calc__add'],
);
```

The CLI sees an MCP server named `calc`; its calls arrive over the control channel and run in your Dart process.
External servers work too: `StdioServer('npx', args: [...])` and `HttpServer(url)`.

## Hooks and permissions

```dart
final options = ClaudeAgentOptions(
  hooks: {
    'PreToolUse': [
      HookMatcher(
        matcher: 'Bash',
        hooks: [
          (input, toolUseId) async {
            print('about to run: ${input['tool_input']}');
            return {};
          },
        ],
      ),
    ],
  },
  canUseTool: (tool, input, context) async {
    if (tool == 'Bash') {
      return const PermissionDeny(message: 'No shell in this app.');
    }

    return const PermissionAllow();
  },
);
```

A hook returns its output in the CLI's own format (`continue`, `decision`, `hookSpecificOutput` and so on); an empty
map lets the run go on.

## Saved sessions

```dart
for (final s in listSessions(dir: '/path/to/project', limit: 10)) {
  print('${s.id} ${s.modified} ${s.prompt}');
}

final messages = sessionMessages(sessionId, dir: '/path/to/project');
```

These read the transcripts Claude Code keeps under `~/.claude/projects` (or `CLAUDE_CONFIG_DIR`) directly, without
starting the CLI.

## What is ported, and what is not yet

Ported from the Python SDK: `query()`, the stateful client, the subprocess transport (replaceable through the
`Transport` interface), message parsing, the control protocol (`initialize`, `interrupt`, `set_model`,
`set_permission_mode`, `mcp_status`, `get_context_usage`, and `control()` for the rest), permission callbacks, hooks,
in-process MCP tools, subagent definitions, structured output (`jsonSchema`), and reading saved sessions.

Not yet: the session store and transcript mirror, renaming, tagging and forking saved sessions, typed sandbox and
thinking settings (`extraArgs` and `settings` reach them meanwhile), skills filtering, file checkpointing, and the
typed task events. Unknown message types are skipped, and unknown content blocks arrive as `UnknownBlock`, so a newer
CLI does not break this package.

## Limits to know

- The stream-json control protocol is Claude Code's, and it is not a published, stable specification. The Python SDK
  itself calls its transport "a low-level internal API". A new Claude Code release may change it; this package was
  tested against Claude Code 2.1.341.
- `query()` closes the CLI's input after the first result when callbacks are involved. A run whose background tasks go
  on past that result needs `ClaudeSdkClient`.
- Each session is a separate `claude` process, with its start-up time and memory.

## Terms

The package itself is MIT-licensed. Claude Code, which it runs, is Anthropic's proprietary software and is used under
Anthropic's terms. Anthropic's Agent SDK documentation says: "Unless previously approved, Anthropic does not allow
third party developers to offer claude.ai login or rate limits for their products, including agents built on the
Claude Agent SDK." This package offers no sign-in of any kind; if you build a product on it, how it authenticates, and
following Anthropic's terms and branding guidelines, is up to you.

## Tests

```
dart test                          # unit and protocol tests, no CLI needed
CLAUDE_E2E=1 dart test -t e2e      # against the real, signed-in Claude Code; uses a little of its usage
```

## Licence

MIT. See [LICENSE](LICENSE), which keeps the Python SDK's copyright notice, as its licence requires.
