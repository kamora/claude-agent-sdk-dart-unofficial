import 'mcp.dart';

/// How the CLI asks before a tool runs.
enum PermissionMode {
  defaultMode('default'),
  acceptEdits('acceptEdits'),
  plan('plan'),
  bypassPermissions('bypassPermissions'),
  dontAsk('dontAsk'),
  auto('auto');

  const PermissionMode(this.wire);

  /// The name the CLI uses.
  final String wire;
}

/// Where the CLI loads settings from.
enum SettingSource { user, project, local }

/// The system prompt of a session.
sealed class SystemPrompt {
  const SystemPrompt();
}

/// A prompt that replaces Claude Code's own.
class CustomPrompt extends SystemPrompt {
  const CustomPrompt(this.text);

  final String text;
}

/// Claude Code's own prompt, with optional text added at its end.
class PresetPrompt extends SystemPrompt {
  const PresetPrompt({this.append});

  final String? append;
}

/// A prompt read from a file by the CLI.
class FilePrompt extends SystemPrompt {
  const FilePrompt(this.path);

  final String path;
}

/// What the CLI is told about the tool a permission callback is asked about.
class ToolPermissionContext {
  const ToolPermissionContext(this.data);

  /// The request as the CLI sent it: `permission_suggestions`, `tool_use_id`, `blocked_path`, `decision_reason`
  /// and others, which newer CLIs may extend.
  final Map<String, dynamic> data;

  String? get toolUseId {
    return data['tool_use_id'] as String?;
  }

  String? get decisionReason {
    return data['decision_reason'] as String?;
  }

  List<dynamic> get suggestions {
    return (data['permission_suggestions'] as List<dynamic>?) ?? const [];
  }
}

/// The answer of a permission callback.
sealed class PermissionResult {
  const PermissionResult();
}

class PermissionAllow extends PermissionResult {
  const PermissionAllow({this.updatedInput, this.updatedPermissions});

  /// Replaces the tool's input; null keeps it as it was.
  final Map<String, dynamic>? updatedInput;

  /// Permission updates in the CLI's wire format.
  final List<Map<String, dynamic>>? updatedPermissions;
}

class PermissionDeny extends PermissionResult {
  const PermissionDeny({this.message = '', this.interrupt = false});

  final String message;

  /// Stops the whole run, not only this tool call.
  final bool interrupt;
}

/// Decides whether a tool may run.
typedef CanUseTool =
    Future<PermissionResult> Function(String tool, Map<String, dynamic> input, ToolPermissionContext context);

/// Runs at a point of the agent's lifecycle. Gets the hook's input and the tool use id where there is one, and returns
/// the hook's output in the CLI's format (`continue`, `decision`, `hookSpecificOutput` and so on); an empty map lets
/// the run go on unchanged.
typedef HookCallback = Future<Map<String, dynamic>> Function(Map<String, dynamic> input, String? toolUseId);

/// The hooks of one event that apply to the tools [matcher] names (all tools when null).
class HookMatcher {
  const HookMatcher({this.matcher, required this.hooks, this.timeout});

  final String? matcher;
  final List<HookCallback> hooks;

  /// Seconds the CLI waits for each hook.
  final num? timeout;
}

/// A subagent the main agent can hand work to.
class AgentDefinition {
  const AgentDefinition({required this.description, required this.prompt, this.tools, this.model});

  final String description;
  final String prompt;
  final List<String>? tools;
  final String? model;

  Map<String, dynamic> toJson() {
    return {
      'description': description,
      'prompt': prompt,
      if (tools != null) 'tools': tools,
      if (model != null) 'model': model,
    };
  }
}

/// An MCP server the CLI connects to.
sealed class McpServer {
  const McpServer();
}

/// A server the CLI starts as a process and talks to over stdio.
class StdioServer extends McpServer {
  const StdioServer(this.command, {this.args = const [], this.env});

  final String command;
  final List<String> args;
  final Map<String, String>? env;
}

/// A server the CLI reaches over HTTP or server-sent events.
class HttpServer extends McpServer {
  const HttpServer(this.url, {this.sse = false, this.headers});

  final String url;
  final bool sse;
  final Map<String, String>? headers;
}

/// A server that runs in this process: its tools run here, and the CLI calls them through the control channel.
class SdkServer extends McpServer {
  const SdkServer(this.server);

  final SdkMcpServer server;
}

/// Everything a session can be started with. Every field is optional; null leaves the CLI's default.
class ClaudeAgentOptions {
  const ClaudeAgentOptions({
    this.cliPath,
    this.cwd,
    this.env = const {},
    this.systemPrompt,
    this.model,
    this.fallbackModel,
    this.tools,
    this.allowedTools = const [],
    this.disallowedTools = const [],
    this.permissionMode,
    this.canUseTool,
    this.hooks = const {},
    this.mcpServers = const {},
    this.strictMcpConfig = false,
    this.agents = const {},
    this.maxTurns,
    this.maxBudgetUsd,
    this.effort,
    this.maxThinkingTokens,
    this.continueConversation = false,
    this.resume,
    this.sessionId,
    this.forkSession = false,
    this.settings,
    this.settingSources,
    this.addDirs = const [],
    this.pluginDirs = const [],
    this.includePartialMessages = false,
    this.jsonSchema,
    this.extraArgs = const {},
    this.stderr,
    this.initializeTimeout = const Duration(seconds: 60),
  });

  /// The `claude` executable; found on PATH and in the usual install folders when null.
  final String? cliPath;

  /// The working folder of the CLI process.
  final String? cwd;

  /// Added to this process's environment for the CLI.
  final Map<String, String> env;

  /// Null gives an empty system prompt, as the official SDKs do; [PresetPrompt] keeps Claude Code's.
  final SystemPrompt? systemPrompt;
  final String? model;
  final String? fallbackModel;

  /// The base set of built-in tools; an empty list disables all of them.
  final List<String>? tools;
  final List<String> allowedTools;
  final List<String> disallowedTools;
  final PermissionMode? permissionMode;
  final CanUseTool? canUseTool;

  /// Hook matchers by event name, such as `PreToolUse` or `Stop`.
  final Map<String, List<HookMatcher>> hooks;
  final Map<String, McpServer> mcpServers;
  final bool strictMcpConfig;
  final Map<String, AgentDefinition> agents;
  final int? maxTurns;
  final double? maxBudgetUsd;

  /// `low`, `medium`, `high` or another level the CLI knows.
  final String? effort;
  final int? maxThinkingTokens;
  final bool continueConversation;
  final String? resume;
  final String? sessionId;
  final bool forkSession;

  /// A settings file path or a JSON string.
  final String? settings;

  /// Null leaves the CLI's default sources.
  final List<SettingSource>? settingSources;
  final List<String> addDirs;
  final List<String> pluginDirs;
  final bool includePartialMessages;

  /// A JSON schema the final answer must follow; it arrives in [ResultMessage.structuredOutput].
  final Map<String, dynamic>? jsonSchema;

  /// Further CLI flags, without their leading dashes; a null value gives a flag without a value.
  final Map<String, String?> extraArgs;

  /// Gets each line the CLI writes to stderr.
  final void Function(String line)? stderr;
  final Duration initializeTimeout;
}
