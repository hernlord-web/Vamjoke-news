import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

/// On-device SQLite database with versioned, additive migrations.
///
/// The schema is tracked in `PRAGMA user_version`. Every migration is backed up
/// first; a corrupted database is preserved as `*.corrupt-<stamp>` and a recent
/// backup is restored automatically when one exists. User data is never
/// deleted silently.
class VamjokeDatabase {
  VamjokeDatabase(this.path);
  final String path;

  Database? _db;
  bool _inTx = false;
  bool recoveredFromBackup = false;

  int userVersion = 0;
  bool fts5 = false;
  String sqliteVersion = '';
  String status = 'closed';
  String? lastError;

  /// Latest schema version.
  static const schemaVersion = 2;

  static const List<Migration> migrations = [
    Migration(1, 'Base schema (v1.5 compatible)', [
      'CREATE TABLE IF NOT EXISTS settings (k TEXT PRIMARY KEY, v TEXT NOT NULL)',
      'CREATE TABLE IF NOT EXISTS articles (id TEXT PRIMARY KEY, url TEXT UNIQUE NOT NULL, title TEXT NOT NULL, source TEXT, published INTEGER, created INTEGER, topic TEXT, summary TEXT, saved INTEGER DEFAULT 0)',
      'CREATE TABLE IF NOT EXISTS topics (name TEXT PRIMARY KEY, query TEXT, icon TEXT, enabled INTEGER)',
      'CREATE TABLE IF NOT EXISTS feeds (url TEXT PRIMARY KEY, name TEXT, topic TEXT, enabled INTEGER)',
      'CREATE TABLE IF NOT EXISTS messages (id INTEGER PRIMARY KEY, role TEXT, content TEXT, created INTEGER)',
      'CREATE TABLE IF NOT EXISTS briefs (id TEXT PRIMARY KEY, text TEXT NOT NULL, created INTEGER)',
      'CREATE TABLE IF NOT EXISTS cache (key TEXT PRIMARY KEY, body TEXT, expires INTEGER, used INTEGER)',
      'CREATE INDEX IF NOT EXISTS article_expiry ON articles(created)',
    ]),
    Migration(2, 'Local-first platform tables', [
      'ALTER TABLE articles ADD COLUMN author TEXT',
      'ALTER TABLE articles ADD COLUMN image_url TEXT',
      'ALTER TABLE articles ADD COLUMN language TEXT',
      'ALTER TABLE articles ADD COLUMN tags TEXT',
      'ALTER TABLE articles ADD COLUMN content_hash TEXT',
      'ALTER TABLE articles ADD COLUMN importance REAL DEFAULT 0',
      'ALTER TABLE articles ADD COLUMN cluster_id TEXT',
      'ALTER TABLE articles ADD COLUMN feed_url TEXT',
      'ALTER TABLE articles ADD COLUMN content TEXT',
      'ALTER TABLE articles ADD COLUMN retrieved INTEGER',
      'CREATE INDEX IF NOT EXISTS article_created ON articles(created)',
      'CREATE INDEX IF NOT EXISTS article_topic ON articles(topic)',
      'CREATE INDEX IF NOT EXISTS article_cluster ON articles(cluster_id)',
      'CREATE INDEX IF NOT EXISTS article_source ON articles(source)',
      'ALTER TABLE feeds ADD COLUMN category TEXT',
      'ALTER TABLE feeds ADD COLUMN priority INTEGER DEFAULT 1',
      'ALTER TABLE feeds ADD COLUMN interval_minutes INTEGER DEFAULT 120',
      'ALTER TABLE feeds ADD COLUMN last_ok INTEGER',
      'ALTER TABLE feeds ADD COLUMN last_error TEXT',
      'ALTER TABLE feeds ADD COLUMN reliability REAL DEFAULT 0.5',
      'ALTER TABLE feeds ADD COLUMN kind TEXT DEFAULT \'rss\'',
      'CREATE TABLE IF NOT EXISTS conversations (id TEXT PRIMARY KEY, title TEXT NOT NULL, model TEXT, created INTEGER, updated INTEGER, summary TEXT)',
      'ALTER TABLE messages ADD COLUMN conversation_id TEXT',
      'ALTER TABLE messages ADD COLUMN model TEXT',
      'ALTER TABLE messages ADD COLUMN provider TEXT',
      'ALTER TABLE messages ADD COLUMN tokens INTEGER',
      'CREATE INDEX IF NOT EXISTS message_conversation ON messages(conversation_id, id)',
      'CREATE TABLE IF NOT EXISTS conversation_summaries (id INTEGER PRIMARY KEY, conversation_id TEXT, summary TEXT, covers_until INTEGER, created INTEGER)',
      'CREATE TABLE IF NOT EXISTS briefings (id TEXT PRIMARY KEY, text TEXT, generated_at INTEGER, model TEXT, mode TEXT, category TEXT)',
      'CREATE TABLE IF NOT EXISTS bookmarks (article_id TEXT PRIMARY KEY, created INTEGER)',
      'CREATE TABLE IF NOT EXISTS article_notes (article_id TEXT PRIMARY KEY, note TEXT, updated INTEGER)',
      'CREATE TABLE IF NOT EXISTS story_clusters (id TEXT PRIMARY KEY, title TEXT, created INTEGER, updated INTEGER, article_count INTEGER DEFAULT 0)',
      'CREATE TABLE IF NOT EXISTS sync_history (id INTEGER PRIMARY KEY, at INTEGER, source TEXT, added INTEGER, found INTEGER, failed INTEGER, ok INTEGER)',
      'CREATE TABLE IF NOT EXISTS search_history (id INTEGER PRIMARY KEY, query TEXT, at INTEGER, kind TEXT)',
      'CREATE TABLE IF NOT EXISTS model_metadata (path TEXT PRIMARY KEY, name TEXT, architecture TEXT, quant TEXT, size INTEGER, context INTEGER, last_used INTEGER)',
      'CREATE TABLE IF NOT EXISTS user_preferences (k TEXT PRIMARY KEY, v TEXT NOT NULL)',
      'CREATE TABLE IF NOT EXISTS article_keys (key TEXT PRIMARY KEY, article_id TEXT NOT NULL)',
      'CREATE INDEX IF NOT EXISTS article_keys_article ON article_keys(article_id)',
    ]),
  ];

  /// Opens (or creates) the database and brings the schema up to date.
  Future<DatabaseInfo> open({Directory? backupDir}) async {
    await File(path).parent.create(recursive: true);
    try {
      _db = sqlite3.open(path);
      _configure();
      _checkIntegrity();
    } catch (e) {
      lastError = '$e';
      await _recover(e, backupDir);
    }
    final db = _db!;
    sqliteVersion = db.select('SELECT sqlite_version() AS v').first['v'] as String;
    fts5 = _detectFts5(db);
    userVersion = (db.select('PRAGMA user_version').first.values.first as int?) ?? 0;
    await _migrate(backupDir);
    _createFts5();
    status = recoveredFromBackup ? 'recovered from backup' : 'ok';
    return info();
  }

  void _configure() {
    final db = _db!;
    db.execute('PRAGMA journal_mode=WAL');
    db.execute('PRAGMA synchronous=NORMAL');
    db.execute('PRAGMA busy_timeout=5000');
    db.execute('PRAGMA foreign_keys=ON');
  }

  DatabaseInfo info() => DatabaseInfo(
        path: path,
        sqliteVersion: sqliteVersion,
        userVersion: userVersion,
        fts5: fts5,
        status: status,
        recoveredFromBackup: recoveredFromBackup,
      );

  void _checkIntegrity() {
    final rows = _db!.select('PRAGMA integrity_check');
    if (rows.isNotEmpty) {
      final value = rows.first.values.first;
      if (value is String && value.toLowerCase() != 'ok') {
        throw DatabaseException('integrity_check failed: $value');
      }
    }
  }

  bool _detectFts5(Database db) {
    try {
      db.execute('CREATE VIRTUAL TABLE IF NOT EXISTS _fts5_probe USING fts5(x)');
      db.execute('DROP TABLE IF EXISTS _fts5_probe');
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _migrate(Directory? backupDir) async {
    for (final m in migrations) {
      if (m.version <= userVersion) continue;
      await _backup('pre-v${m.version}', backupDir);
      _db!.execute('BEGIN IMMEDIATE');
      try {
        for (final s in m.statements) {
          try {
            _db!.execute(s);
          } catch (e) {
            // ALTER TABLE ... ADD COLUMN is not idempotent: a half-applied
            // migration may already contain the column.
            if (!e.toString().toLowerCase().contains('duplicate column name')) {
              rethrow;
            }
          }
        }
        _db!.execute('PRAGMA user_version = ${m.version}');
        _db!.execute('COMMIT');
        userVersion = m.version;
      } catch (e) {
        try {
          _db!.execute('ROLLBACK');
        } catch (_) {}
        status = 'migration failed at v${m.version}';
        throw DatabaseException('Migration v${m.version} (${m.description}) failed: $e', e);
      }
    }
  }

  void _createFts5() {
    if (!fts5) return;
    final db = _db!;
    try {
      db.execute('''
        CREATE VIRTUAL TABLE IF NOT EXISTS articles_fts USING fts5(
          title, summary, content, source, topic,
          content='articles', content_rowid='rowid', tokenize='porter unicode61'
        )
      ''');
      db.execute('''
        CREATE TRIGGER IF NOT EXISTS articles_ai AFTER INSERT ON articles BEGIN
          INSERT INTO articles_fts(rowid, title, summary, content, source, topic)
          VALUES (new.rowid, new.title, new.summary, new.content, new.source, new.topic);
        END
      ''');
      db.execute('''
        CREATE TRIGGER IF NOT EXISTS articles_ad AFTER DELETE ON articles BEGIN
          INSERT INTO articles_fts(articles_fts, rowid, title, summary, content, source, topic)
          VALUES('delete', old.rowid, old.title, old.summary, old.content, old.source, old.topic);
        END
      ''');
      db.execute('''
        CREATE TRIGGER IF NOT EXISTS articles_au AFTER UPDATE ON articles BEGIN
          INSERT INTO articles_fts(articles_fts, rowid, title, summary, content, source, topic)
          VALUES('delete', old.rowid, old.title, old.summary, old.content, old.source, old.topic);
          INSERT INTO articles_fts(rowid, title, summary, content, source, topic)
          VALUES (new.rowid, new.title, new.summary, new.content, new.source, new.topic);
        END
      ''');
      final count = (db.select('SELECT count(*) AS c FROM articles').first['c'] as int?) ?? 0;
      final indexed = (db.select('SELECT count(*) AS c FROM articles_fts').first['c'] as int?) ?? 0;
      if (count > indexed) {
        db.execute("INSERT INTO articles_fts(articles_fts) VALUES('rebuild')");
      }
    } catch (_) {
      fts5 = false;
    }
  }

  Future<String?> _backup(String label, Directory? backupDir) async {
    if (!File(path).existsSync()) return null;
    try {
      final dir = backupDir ?? Directory('${File(path).parent.path}/backups');
      await dir.create(recursive: true);
      final stamp = DateTime.now().millisecondsSinceEpoch;
      final target = '${dir.path}/vamjoke-$label-$stamp.db';
      if (_db != null && status != 'closed') {
        try {
          _db!.execute("VACUUM INTO '${target.replaceAll("'", "''")}'");
        } catch (_) {
          await File(path).copy(target);
        }
      } else {
        await File(path).copy(target);
      }
      await _rotateBackups(dir, keep: 5);
      return target;
    } catch (_) {
      return null;
    }
  }

  /// Runs `PRAGMA integrity_check`; true when SQLite reports `ok`.
  bool checkIntegrity() {
    final db = _db;
    if (db == null) return false;
    try {
      final rows = db.select('PRAGMA integrity_check');
      return rows.isNotEmpty && '${rows.first.values.first}'.toLowerCase() == 'ok';
    } catch (_) {
      return false;
    }
  }

  /// Newest backup file in [dir], if any.
  static File? latestBackup(Directory dir) {
    if (!dir.existsSync()) return null;
    final files = dir.listSync().whereType<File>().where((f) => f.path.endsWith('.db') && f.uri.pathSegments.last.startsWith('vamjoke-')).toList()
      ..sort((a, b) => b.path.compareTo(a.path));
    return files.firstOrNull;
  }

  /// User-requested backup; returns the path of the snapshot.
  Future<String?> createBackup({Directory? backupDir}) => _backup('manual', backupDir);

  Future<void> _rotateBackups(Directory dir, {int keep = 5}) async {
    try {
      final files = dir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.db') && f.uri.pathSegments.last.startsWith('vamjoke-'))
          .toList()
        ..sort((a, b) => b.path.compareTo(a.path));
      for (final old in files.skip(keep)) {
        try {
          await old.delete();
        } catch (_) {}
      }
    } catch (_) {}
  }

  Future<void> _recover(Object error, Directory? backupDir) async {
    final stamp = DateTime.now().millisecondsSinceEpoch;
    try {
      _db?.dispose();
    } catch (_) {}
    _db = null;
    for (final suffix in ['', '-wal', '-shm']) {
      final f = File('$path$suffix');
      if (f.existsSync()) {
        try {
          await f.rename('$path.corrupt-$stamp$suffix');
        } catch (_) {}
      }
    }
    final dir = backupDir ?? Directory('${File(path).parent.path}/backups');
    File? latest;
    if (dir.existsSync()) {
      final candidates = dir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.db'))
          .toList()
        ..sort((a, b) => b.path.compareTo(a.path));
      if (candidates.isNotEmpty) latest = candidates.first;
    }
    if (latest != null) {
      try {
        await latest.copy(path);
        _db = sqlite3.open(path);
        _configure();
        _checkIntegrity();
        recoveredFromBackup = true;
        return;
      } catch (_) {
        try {
          _db?.dispose();
        } catch (_) {}
        _db = null;
      }
    }
    // Nothing usable to restore: start a fresh database, keeping the damaged
    // file aside (never a silent delete).
    _db = sqlite3.open(path);
    _configure();
    status = 'recreated after failure: $error';
  }

  /// Replaces the live database with [backupPath]. The current file is backed
  /// up first. Closes nothing: callers should reopen through [open].
  Future<void> restoreFrom(String backupPath) async {
    final src = File(backupPath);
    if (!src.existsSync()) throw DatabaseException('Backup not found: $backupPath');
    await _backup('before-restore', null);
    try {
      _db?.dispose();
    } catch (_) {}
    _db = null;
    status = 'closed';
    for (final suffix in ['', '-wal', '-shm']) {
      final f = File('$path$suffix');
      if (f.existsSync()) await f.delete();
    }
    await src.copy(path);
  }

  void close() {
    try {
      _db?.dispose();
    } catch (_) {}
    _db = null;
    status = 'closed';
  }

  // --------------------------------------------------------------------------
  // Access helpers
  // --------------------------------------------------------------------------

  Database get db => _db ?? (throw DatabaseException('Database is not open'));

  ResultSet select(String sql, [List<Object?>? args]) => db.select(sql, args ?? const []);
  void execute(String sql, [List<Object?>? args]) => db.execute(sql, args ?? const []);
  ResultSet query(String sql, [List<Object?>? args]) => db.select(sql, args ?? const []);

  /// Runs [body] inside a transaction; nested calls join the outer one.
  T transaction<T>(T Function() body) {
    if (_inTx) return body();
    _inTx = true;
    db.execute('BEGIN IMMEDIATE');
    try {
      final result = body();
      db.execute('COMMIT');
      return result;
    } catch (_) {
      try {
        db.execute('ROLLBACK');
      } catch (_) {}
      rethrow;
    } finally {
      _inTx = false;
    }
  }

  String? getSetting(String key) =>
      select('SELECT v FROM settings WHERE k=?', [key]).firstOrNull?['v'] as String?;

  void setSetting(String key, String value) =>
      execute('INSERT OR REPLACE INTO settings(k,v) VALUES(?,?)', [key, value]);

  String? getPref(String key) =>
      select('SELECT v FROM user_preferences WHERE k=?', [key]).firstOrNull?['v'] as String?;

  void setPref(String key, Object? value) {
    if (value == null) {
      execute('DELETE FROM user_preferences WHERE k=?', [key]);
      return;
    }
    execute('INSERT OR REPLACE INTO user_preferences(k,v) VALUES(?,?)', [
      key,
      value is String ? value : value.toString(),
    ]);
  }
}

class Migration {
  const Migration(this.version, this.description, this.statements);
  final int version;
  final String description;
  final List<String> statements;
}

class DatabaseInfo {
  const DatabaseInfo({
    required this.path,
    required this.sqliteVersion,
    required this.userVersion,
    required this.fts5,
    required this.status,
    this.recoveredFromBackup = false,
  });
  final String path;
  final String sqliteVersion;
  final int userVersion;
  final bool fts5;
  final String status;
  final bool recoveredFromBackup;
}

class DatabaseException implements Exception {
  DatabaseException(this.message, [this.cause]);
  final String message;
  final Object? cause;
  @override
  String toString() => 'DatabaseException: $message';
}
