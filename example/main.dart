import 'dart:io';

import 'package:claude_agent_sdk_unofficial/claude_agent_sdk_unofficial.dart';

/// Asks Claude Code one question, with one tool of this process and a hook that logs every tool call. Needs the
/// `claude` CLI installed and signed in.
Future<void> main(List<String> args) async {
  final add = SdkMcpTool(
    name: 'add',
    description: 'Adds two numbers',
    inputSchema: schemaOf({'a': num, 'b': num}),
    handler: (args) async {
      return ToolResult.text('${(args['a'] as num) + (args['b'] as num)}');
    },
  );

  final options = ClaudeAgentOptions(
    systemPrompt: const CustomPrompt('Be brief. Use the add tool for arithmetic.'),
    tools: const [],
    mcpServers: {
      'calc': SdkServer(SdkMcpServer(name: 'calc', tools: [add])),
    },
    allowedTools: const ['mcp__calc__add'],
    hooks: {
      'PreToolUse': [
        HookMatcher(
          hooks: [
            (input, id) async {
              stderr.writeln('tool: ${input['tool_name']} ${input['tool_input']}');
              return {};
            },
          ],
        ),
      ],
    },
    maxTurns: 4,
  );

  await for (final m in query(args.isEmpty ? 'What is 1234 + 5678?' : args.join(' '), options: options)) {
    switch (m) {
      case AssistantMessage():
        if (m.text.isNotEmpty) {
          print(m.text);
        }
      case ResultMessage():
        print('-- ${m.subtype}, ${m.numTurns} turns, \$${m.totalCostUsd?.toStringAsFixed(4)}');
      default:
        break;
    }
  }
}
