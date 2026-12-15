import 'dart:convert';
import 'dart:io';

/// The longest folder name the CLI gives a project before it shortens it and adds a hash.
const _maxKey = 200;

/// The CLI's 32-bit string hash, in base 36, as it names a project folder whose path is too long.
String _hash(String s) {
  var h = 0;
  for (final c in s.runes) {
    h = ((h << 5) - h + c).toSigned(32);
  }

  return h.abs().toRadixString(36);
}

/// The name of the folder under `~/.claude/projects` that holds the sessions of [dir]: every character other than a
/// letter or digit becomes `-`.
String projectKey(String dir) {
  final key = dir.replaceAll(RegExp(r'[^a-zA-Z0-9]', unicode: true), '-');
  if (key.length <= _maxKey) {
    return key;
  }

  return '${key.substring(0, _maxKey)}-${_hash(dir)}';
}

/// The CLI's config folder: `CLAUDE_CONFIG_DIR`, or `~/.claude`.
String configDir() {
  final dir = Platform.environment['CLAUDE_CONFIG_DIR'];
  if (dir != null) {
    return dir;
  }

  return '${Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '.'}/.claude';
}

/// One session the CLI saved.
class SessionInfo {
  const SessionInfo({required this.id, required this.path, required this.modified, required this.size, this.prompt});

  final String id;
  final String path;
  final DateTime modified;

  /// The transcript's size in bytes.
  final int size;

  /// The first prompt the user typed, when there is one.
  final String? prompt;
}

/// One user or assistant message of a saved session.
class SessionMessage {
  const SessionMessage({required this.type, required this.uuid, required this.message, this.parentUuid});

  /// `user` or `assistant`.
  final String type;
  final String uuid;
  final String? parentUuid;

  /// The API message: its `role` and `content`.
  final Map<String, dynamic> message;
}

List<Map<String, dynamic>> _entries(File f) {
  return [
    for (final line in f.readAsLinesSync())
      if (line.trim().startsWith('{'))
        if (_decode(line) case final Map<String, dynamic> e) e,
  ];
}

Object? _decode(String line) {
  try {
    return jsonDecode(line);
  } on FormatException {
    return null;
  }
}

/// The text of a user entry's prompt, or null when it is not one the user typed.
String? _prompt(Map<String, dynamic> e) {
  if (e['type'] != 'user') {
    return null;
  }

  if (e['isMeta'] == true) {
    return null;
  }

  final content = (e['message'] as Map<String, dynamic>?)?['content'];
  if (content is String) {
    return content;
  }

  if (content is! List) {
    return null;
  }

  for (final b in content) {
    if (b is! Map) {
      continue;
    }

    if (b['type'] == 'text') {
      return '${b['text']}';
    }
  }

  return null;
}

/// The sessions saved for the project in [dir] (all projects when null), newest first.
List<SessionInfo> listSessions({String? dir, int? limit, String? root}) {
  final base = Directory('${root ?? configDir()}/projects');
  if (!base.existsSync()) {
    return [];
  }

  final all = <SessionInfo>[
    for (final folder
        in dir == null ? base.listSync().whereType<Directory>() : [Directory('${base.path}/${projectKey(dir)}')])
      if (folder.existsSync())
        for (final f in folder.listSync().whereType<File>())
          if (f.path.endsWith('.jsonl')) _info(f),
  ]..sort((a, b) => b.modified.compareTo(a.modified));
  if (limit == null) {
    return all;
  }

  return all.take(limit).toList();
}

SessionInfo _info(File f) {
  final stat = f.statSync();
  final name = f.uri.pathSegments.last;
  return SessionInfo(
    id: name.substring(0, name.length - '.jsonl'.length),
    path: f.path,
    modified: stat.modified,
    size: stat.size,
    prompt: _entries(f).map(_prompt).nonNulls.firstOrNull,
  );
}

/// The conversation of session [id] in [dir], oldest first: the chain of `parentUuid` links that ends at its last
/// message, so a branch that was left is not included.
List<SessionMessage> sessionMessages(String id, {required String dir, String? root}) {
  final f = File('${root ?? configDir()}/projects/${projectKey(dir)}/$id.jsonl');
  if (!f.existsSync()) {
    return [];
  }

  final byId = <String, Map<String, dynamic>>{};
  Map<String, dynamic>? last;
  for (final e in _entries(f)) {
    if (e['uuid'] is! String) {
      continue;
    }

    byId[e['uuid'] as String] = e;
    if (e['type'] == 'user' || e['type'] == 'assistant') {
      last = e;
    }
  }

  final chain = <SessionMessage>[];
  final seen = <String>{};
  for (var e = last; e != null; e = byId[e['parentUuid']]) {
    if (!seen.add(e['uuid'] as String)) {
      break;
    }

    if (e['message'] is Map<String, dynamic>) {
      if (e['type'] == 'user' || e['type'] == 'assistant') {
        chain.add(
          SessionMessage(
            type: e['type'] as String,
            uuid: e['uuid'] as String,
            parentUuid: e['parentUuid'] as String?,
            message: e['message'] as Map<String, dynamic>,
          ),
        );
      }
    }
  }

  return chain.reversed.toList();
}
