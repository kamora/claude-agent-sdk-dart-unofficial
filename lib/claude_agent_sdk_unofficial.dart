/// Unofficial Dart port of the Claude Agent SDK for Python. It drives an installed Claude Code CLI over its stream-json
/// protocol. Not affiliated with or endorsed by Anthropic.
library;

export 'src/client.dart' show ClaudeSdkClient, query, userLine;
export 'src/errors.dart';
export 'src/mcp.dart';
export 'src/messages.dart';
export 'src/protocol.dart' show Protocol;
export 'src/sessions.dart' show SessionInfo, SessionMessage, listSessions, projectKey, sessionMessages, configDir;
export 'src/transport.dart';
export 'src/types.dart';
