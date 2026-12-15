import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'errors.dart';
import 'types.dart';

/// Carries JSON lines between this process and an agent. [SubprocessTransport] runs the Claude Code CLI; tests can
/// put a fake in its place.
abstract class Transport {
  Future<void> connect();

  /// Messages from the agent, one JSON object each. Ends when the agent's output ends; carries an error when it
  /// failed.
  Stream<Map<String, dynamic>> get messages;

  /// Sends one line, which must end with a newline.
  Future<void> write(String line);

  /// Closes the agent's input, which ends its run once it has answered.
  Future<void> endInput();

  Future<void> close();
}

/// Finds the `claude` executable: [path] when given, else PATH, else the usual install folders.
String findCli([String? path]) {
  if (path != null) {
    return path;
  }

  final name = Platform.isWindows ? 'claude.exe' : 'claude';
  for (final dir in (Platform.environment['PATH'] ?? '').split(Platform.isWindows ? ';' : ':')) {
    if (dir.isEmpty) {
      continue;
    }

    final file = File('$dir${Platform.pathSeparator}$name');
    if (file.existsSync()) {
      return file.path;
    }
  }

  for (final dir in ['.local/bin', '.claude/local', '.npm-global/bin', 'node_modules/.bin', '.yarn/bin']) {
    final file = File('${Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? ''}/$dir/$name');
    if (file.existsSync()) {
      return file.path;
    }
  }

  for (final dir in ['/usr/local/bin', '/opt/homebrew/bin']) {
    final file = File('$dir/$name');
    if (file.existsSync()) {
      return file.path;
    }
  }

  throw CliNotFoundError(
    'Claude Code not found. Install it (see https://docs.claude.com/en/docs/claude-code), '
    'or give its path in ClaudeAgentOptions(cliPath: ...).',
  );
}

String _flag(String name, Object value) {
  return '--$name=$value';
}

/// The arguments the CLI is started with, after its path.
List<String> buildArgs(ClaudeAgentOptions o) {
  final args = ['--output-format', 'stream-json', '--verbose'];
  switch (o.systemPrompt) {
    case null:
      args.add(_flag('system-prompt', ''));
    case CustomPrompt(:final text):
      args.add(_flag('system-prompt', text));
    case PresetPrompt(:final append):
      if (append != null) {
        args.add(_flag('append-system-prompt', append));
      }
    case FilePrompt(:final path):
      args.add(_flag('system-prompt-file', path));
  }

  if (o.tools != null) {
    args.add(_flag('tools', o.tools!.join(',')));
  }

  if (o.allowedTools.isNotEmpty) {
    args.add(_flag('allowedTools', o.allowedTools.join(',')));
  }

  if (o.disallowedTools.isNotEmpty) {
    args.add(_flag('disallowedTools', o.disallowedTools.join(',')));
  }

  if (o.maxTurns != null) {
    args.add(_flag('max-turns', o.maxTurns!));
  }

  if (o.maxBudgetUsd != null) {
    args.add(_flag('max-budget-usd', o.maxBudgetUsd!));
  }

  if (o.model != null) {
    args.add(_flag('model', o.model!));
  }

  if (o.fallbackModel != null) {
    args.add(_flag('fallback-model', o.fallbackModel!));
  }

  // The CLI asks this process before a tool runs only when it is told to send its permission prompts over stdio.
  if (o.canUseTool != null) {
    args.add(_flag('permission-prompt-tool', 'stdio'));
  }

  if (o.permissionMode != null) {
    args.add(_flag('permission-mode', o.permissionMode!.wire));
  }

  if (o.continueConversation) {
    args.add('--continue');
  }

  if (o.resume != null) {
    args.add(_flag('resume', o.resume!));
  }

  if (o.sessionId != null) {
    args.add(_flag('session-id', o.sessionId!));
  }

  if (o.settings != null) {
    args.addAll(['--settings', o.settings!]);
  }

  for (final dir in o.addDirs) {
    args.add(_flag('add-dir', dir));
  }

  if (o.mcpServers.isNotEmpty) {
    args.addAll([
      '--mcp-config',
      jsonEncode({'mcpServers': mcpConfig(o.mcpServers)}),
    ]);
  }

  if (o.includePartialMessages) {
    args.add('--include-partial-messages');
  }

  if (o.strictMcpConfig) {
    args.add('--strict-mcp-config');
  }

  if (o.forkSession) {
    args.add('--fork-session');
  }

  if (o.settingSources != null) {
    args.add(_flag('setting-sources', o.settingSources!.map((s) => s.name).join(',')));
  }

  for (final dir in o.pluginDirs) {
    args.add(_flag('plugin-dir', dir));
  }

  if (o.maxThinkingTokens != null) {
    args.add(_flag('max-thinking-tokens', o.maxThinkingTokens!));
  }

  if (o.effort != null) {
    args.add(_flag('effort', o.effort!));
  }

  if (o.jsonSchema != null) {
    args.add(_flag('json-schema', jsonEncode(o.jsonSchema)));
  }

  for (final e in o.extraArgs.entries) {
    if (e.value == null) {
      args.add('--${e.key}');
    } else {
      args.addAll(['--${e.key}', e.value!]);
    }
  }

  args.addAll(['--input-format', 'stream-json']);
  return args;
}

/// The MCP servers as the CLI's `--mcp-config` expects them. A server of this process is named only; its tools are
/// served over the control channel.
Map<String, dynamic> mcpConfig(Map<String, McpServer> servers) {
  return {
    for (final e in servers.entries)
      e.key: switch (e.value) {
        StdioServer s => {'type': 'stdio', 'command': s.command, 'args': s.args, if (s.env != null) 'env': s.env},
        HttpServer s => {'type': s.sse ? 'sse' : 'http', 'url': s.url, if (s.headers != null) 'headers': s.headers},
        SdkServer _ => {'type': 'sdk', 'name': e.key},
      },
  };
}

/// Runs the Claude Code CLI as a child process and talks to it over its stdin and stdout.
class SubprocessTransport implements Transport {
  SubprocessTransport(this.options);

  final ClaudeAgentOptions options;
  final _out = StreamController<Map<String, dynamic>>();

  /// The last lines of stderr, kept for the error of a failed run.
  final _tail = <String>[];
  Process? _process;
  bool _inputOpen = false;

  @override
  Stream<Map<String, dynamic>> get messages {
    return _out.stream;
  }

  @override
  Future<void> connect() async {
    final cli = findCli(options.cliPath);
    try {
      _process = await Process.start(
        cli,
        buildArgs(options),
        workingDirectory: options.cwd,
        environment: {'CLAUDE_CODE_ENTRYPOINT': 'sdk-dart', ...options.env},
      );
    } on ProcessException catch (e) {
      throw CliConnectionError('Failed to start Claude Code at $cli: ${e.message}');
    }

    _inputOpen = true;
    final p = _process!;
    p.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
      _tail.add(line);
      if (_tail.length > 50) {
        _tail.removeAt(0);
      }

      options.stderr?.call(line);
    });
    unawaited(
      _finish(
        p,
        p.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .listen(_line, onError: _out.addError)
            .asFuture(),
      ),
    );
  }

  void _line(String line) {
    final text = line.trim();
    if (text.isEmpty) {
      return;
    }

    // The CLI may print a plain warning line; only a line that starts like an object is a message.
    if (!text.startsWith('{')) {
      return;
    }

    try {
      final data = jsonDecode(text);
      if (data is Map<String, dynamic>) {
        _out.add(data);
      }
    } on FormatException catch (e) {
      _out.addError(CliJsonDecodeError(text, e));
    }
  }

  Future<void> _finish(Process p, Future<void> done) async {
    await done.catchError((Object _) {});
    final code = await p.exitCode;
    _inputOpen = false;
    if (code != 0) {
      _out.addError(ProcessError('Claude Code exited with code $code', exitCode: code, stderr: _tail.join('\n')));
    }

    await _out.close();
  }

  @override
  Future<void> write(String line) async {
    if (!_inputOpen) {
      throw CliConnectionError('Claude Code is not running, or its input is closed');
    }

    try {
      _process!.stdin.write(line);
      await _process!.stdin.flush();
    } on Object catch (e) {
      throw CliConnectionError('Failed to write to Claude Code: $e');
    }
  }

  @override
  Future<void> endInput() async {
    if (!_inputOpen) {
      return;
    }

    _inputOpen = false;
    await _process!.stdin.close();
  }

  @override
  Future<void> close() async {
    final p = _process;
    if (p == null) {
      return;
    }

    await endInput().catchError((Object _) {});

    // Closed input ends the CLI on its own; it is stopped only when it does not end in time.
    await p.exitCode.timeout(
      const Duration(seconds: 5),
      onTimeout: () {
        p.kill();
        return -1;
      },
    );
  }
}
