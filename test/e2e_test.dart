@Tags(['e2e'])
library;

import 'dart:io';

import 'package:claude_agent_sdk_unofficial/claude_agent_sdk_unofficial.dart';
import 'package:test/test.dart';

/// Runs against the real Claude Code CLI, signed in, and spends a little of its usage. Off unless `CLAUDE_E2E=1`:
///
///     CLAUDE_E2E=1 dart test -t e2e
///
/// No settings are loaded (`settingSources: []`), so the user's own hooks, plugins and CLAUDE.md stay out of the run.
void main() {
  final skip = Platform.environment['CLAUDE_E2E'] == '1' ? false : 'set CLAUDE_E2E=1 to run against Claude Code';

  test(
    'a tool of this process, a hook and a permission callback in one run',
    () async {
      final hooked = <String>[];
      final asked = <String>[];
      final got = await query(
        'What is 1234 + 5678? Use the add tool, then answer with the number only.',
        options: ClaudeAgentOptions(
          model: 'haiku',
          tools: const [],
          settingSources: const [],
          maxTurns: 4,
          mcpServers: {
            'calc': SdkServer(
              SdkMcpServer(
                name: 'calc',
                tools: [
                  SdkMcpTool(
                    name: 'add',
                    description: 'Adds two numbers',
                    inputSchema: schemaOf({'a': num, 'b': num}),
                    handler: (args) async {
                      return ToolResult.text('${(args['a'] as num) + (args['b'] as num)}');
                    },
                  ),
                ],
              ),
            ),
          },
          hooks: {
            'PreToolUse': [
              HookMatcher(
                hooks: [
                  (input, id) async {
                    hooked.add('${input['tool_name']}');
                    return {};
                  },
                ],
              ),
            ],
          },
          canUseTool: (tool, input, context) async {
            asked.add(tool);
            return const PermissionAllow();
          },
        ),
      ).toList();

      final end = got.whereType<ResultMessage>().single;
      expect(end.isError, isFalse, reason: '${end.data}');
      expect(end.result, contains('6912'));
      expect(hooked, contains('mcp__calc__add'));
      expect(asked, contains('mcp__calc__add'));
      expect(got.whereType<AssistantMessage>().expand((m) => m.content).whereType<ToolUseBlock>(), isNotEmpty);
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'a client keeps context across turns',
    () async {
      final c = ClaudeSdkClient(
        options: const ClaudeAgentOptions(model: 'haiku', tools: [], settingSources: [], maxTurns: 1),
      );
      await c.connect();
      try {
        await c.query('Remember the word "olive". Reply with OK only.');
        await c.receiveResponse().drain<void>();
        await c.query('Which word did I ask you to remember? Reply with the word only.');

        expect(
          (await c.receiveResponse().toList()).whereType<ResultMessage>().single.result?.toLowerCase(),
          contains('olive'),
        );
        expect(c.serverInfo, isNotNull);
      } finally {
        await c.disconnect();
      }
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
