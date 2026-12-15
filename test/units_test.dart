import 'dart:convert';
import 'dart:io';

import 'package:claude_agent_sdk_unofficial/claude_agent_sdk_unofficial.dart';
import 'package:test/test.dart';

import 'fake.dart';

void main() {
  group('parseMessage', () {
    test('reads an assistant message with every block type', () {
      final m =
          parseMessage({
                'type': 'assistant',
                'message': {
                  'model': 'm',
                  'content': [
                    {'type': 'text', 'text': 'a'},
                    {'type': 'thinking', 'thinking': 't', 'signature': 's'},
                    {
                      'type': 'tool_use',
                      'id': 'i',
                      'name': 'Bash',
                      'input': {'command': 'ls'},
                    },
                    {'type': 'tool_result', 'tool_use_id': 'i', 'content': 'out', 'is_error': false},
                    {'type': 'new_block_kind', 'x': 1},
                  ],
                },
              })
              as AssistantMessage;

      expect(m.content.map((b) => b.runtimeType), [
        TextBlock,
        ThinkingBlock,
        ToolUseBlock,
        ToolResultBlock,
        UnknownBlock,
      ]);
      expect((m.content[2] as ToolUseBlock).input, {'command': 'ls'});
      expect(m.text, 'a');
    });

    test('reads a result and a user message with plain text', () {
      expect((parseMessage(result(text: 'ok')) as ResultMessage).totalCostUsd, 0.001);
      expect(
        (parseMessage({
                  'type': 'user',
                  'message': {'role': 'user', 'content': 'hi'},
                })
                as UserMessage)
            .content,
        'hi',
      );
    });

    test('skips an unknown type, and refuses a message without a required field', () {
      expect(parseMessage({'type': 'brand_new'}), isNull);
      expect(() => parseMessage({'type': 'result', 'subtype': 'success'}), throwsA(isA<MessageParseError>()));
    });
  });

  group('buildArgs', () {
    test('defaults to an empty system prompt and stream-json both ways', () {
      expect(buildArgs(const ClaudeAgentOptions()), [
        '--output-format',
        'stream-json',
        '--verbose',
        '--system-prompt=',
        '--input-format',
        'stream-json',
      ]);
    });

    test('maps options to the CLI flags the Python SDK uses', () {
      final args = buildArgs(
        ClaudeAgentOptions(
          systemPrompt: const PresetPrompt(append: 'Be terse.'),
          model: 'claude-x',
          tools: const [],
          allowedTools: const ['Read', 'Grep'],
          permissionMode: PermissionMode.acceptEdits,
          canUseTool: (tool, input, context) async {
            return const PermissionAllow();
          },
          maxTurns: 3,
          resume: 'abc',
          settingSources: const [SettingSource.user, SettingSource.project],
          jsonSchema: const {'type': 'object'},
          extraArgs: const {'debug': null, 'betas': 'x'},
        ),
      );

      expect(
        args,
        containsAll([
          '--append-system-prompt=Be terse.',
          '--model=claude-x',
          '--tools=',
          '--allowedTools=Read,Grep',
          '--permission-mode=acceptEdits',
          '--permission-prompt-tool=stdio',
          '--max-turns=3',
          '--resume=abc',
          '--setting-sources=user,project',
          '--json-schema={"type":"object"}',
          '--debug',
        ]),
      );
      expect(args.contains('--system-prompt='), isFalse);
      expect(args.sublist(args.indexOf('--betas'), args.indexOf('--betas') + 2), ['--betas', 'x']);
    });

    test('names a server of this process, without its tools, in --mcp-config', () {
      final args = buildArgs(
        ClaudeAgentOptions(
          mcpServers: {
            'calc': SdkServer(SdkMcpServer(name: 'calc')),
            'files': const StdioServer('npx', args: ['server']),
            'web': const HttpServer('https://example.com/mcp'),
          },
        ),
      );

      expect(jsonDecode(args[args.indexOf('--mcp-config') + 1]), {
        'mcpServers': {
          'calc': {'type': 'sdk', 'name': 'calc'},
          'files': {
            'type': 'stdio',
            'command': 'npx',
            'args': ['server'],
          },
          'web': {'type': 'http', 'url': 'https://example.com/mcp'},
        },
      });
    });
  });

  group('SdkMcpServer', () {
    final server = SdkMcpServer(
      name: 'calc',
      version: '2.0.0',
      tools: [
        SdkMcpTool(
          name: 'div',
          description: 'Divides',
          inputSchema: schemaOf({'a': num, 'b': num}),
          handler: (args) async {
            if (args['b'] == 0) {
              throw ArgumentError('division by zero');
            }

            return ToolResult.text('${(args['a'] as num) / (args['b'] as num)}');
          },
        ),
      ],
    );

    test('answers initialize with the client\'s protocol version and lists its tools', () async {
      final init = await server.handle({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'initialize',
        'params': {'protocolVersion': '2024-11-05'},
      });
      final list = await server.handle({'jsonrpc': '2.0', 'id': 2, 'method': 'tools/list'});

      expect((init!['result'] as Map)['protocolVersion'], '2024-11-05');
      expect((init['result'] as Map)['serverInfo'], {'name': 'calc', 'version': '2.0.0'});
      expect(((list!['result'] as Map)['tools'] as List).single, {
        'name': 'div',
        'description': 'Divides',
        'inputSchema': {
          'type': 'object',
          'properties': {
            'a': {'type': 'number'},
            'b': {'type': 'number'},
          },
          'required': ['a', 'b'],
        },
      });
    });

    test('turns a throwing tool into an error result, and an unknown method into a JSON-RPC error', () async {
      final bad = await server.handle({
        'jsonrpc': '2.0',
        'id': 3,
        'method': 'tools/call',
        'params': {
          'name': 'div',
          'arguments': {'a': 1, 'b': 0},
        },
      });

      expect((bad!['result'] as Map)['isError'], isTrue);
      expect('${(bad['result'] as Map)['content']}', contains('division by zero'));
      expect(
        ((await server.handle({'jsonrpc': '2.0', 'id': 4, 'method': 'resources/list'}))!['error'] as Map)['code'],
        -32601,
      );
      expect(await server.handle({'jsonrpc': '2.0', 'method': 'notifications/initialized'}), isNull);
    });
  });

  group('sessions', () {
    test('projectKey matches the CLI, hash included (values from the Python SDK\'s own functions)', () {
      expect(projectKey('/Users/foo/my-project'), '-Users-foo-my-project');
      expect(projectKey('plugin:name:server'), 'plugin-name-server');
      expect(projectKey('/x' * 150), '${'-x' * 100}-4y6yx2');
      expect(projectKey('/très/ünï/${'b' * 200}').endsWith('bbbbbbb-yox0jb'), isTrue);
    });

    test('lists a project\'s sessions and follows the chain of its last message', () {
      final root = Directory.systemTemp.createTempSync('sdk_sessions_');
      addTearDown(() {
        root.deleteSync(recursive: true);
      });
      final dir = Directory('${root.path}/projects/${projectKey('/work/app')}')..createSync(recursive: true);
      File('${dir.path}/s1.jsonl').writeAsStringSync(
        [
          {'type': 'summary', 'summary': 'x'},
          {
            'type': 'user',
            'uuid': 'a',
            'parentUuid': null,
            'message': {'role': 'user', 'content': 'first question'},
          },
          {
            'type': 'assistant',
            'uuid': 'b',
            'parentUuid': 'a',
            'message': {'role': 'assistant', 'content': 'left branch'},
          },
          {
            'type': 'assistant',
            'uuid': 'c',
            'parentUuid': 'a',
            'message': {'role': 'assistant', 'content': 'kept branch'},
          },
          {
            'type': 'user',
            'uuid': 'd',
            'parentUuid': 'c',
            'message': {'role': 'user', 'content': 'second'},
          },
        ].map(jsonEncode).join('\n'),
      );

      final list = listSessions(dir: '/work/app', root: root.path);
      expect(list.single.id, 's1');
      expect(list.single.prompt, 'first question');
      expect(sessionMessages('s1', dir: '/work/app', root: root.path).map((m) => m.uuid), ['a', 'c', 'd']);
      expect(listSessions(dir: '/elsewhere', root: root.path), isEmpty);
    });
  });
}
