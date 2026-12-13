import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite/sqflite.dart';
import 'wire.dart';

abstract interface class LocalStore {
  Future<List<Json>> list();
  Future<Json?> device(String id);
  Future<void> save(String id, Json patch);
  Future<void> forget(String id);
  Future<String?> key(String id);
  Future<void> setKey(String id, String key);
  Future<String?> theme();
  Future<void> setTheme(String mode);
}

class SqliteStore implements LocalStore {
  final _secrets = const FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );
  late final Future<Database> _db = _open();
  Future<Database> _open() async => openDatabase(
    path.join(await getDatabasesPath(), 'pinlink.sqlite'),
    version: 1,
    onCreate: (db, _) async {
      await db.execute(
        'CREATE TABLE devices(id TEXT PRIMARY KEY, data TEXT NOT NULL)',
      );
      await db.execute(
        'CREATE TABLE preferences(key TEXT PRIMARY KEY, value TEXT NOT NULL)',
      );
    },
  );

  @override
  Future<List<Json>> list() async => (await (await _db).query(
    'devices',
    orderBy: 'id',
  )).map((row) => object(jsonDecode(row['data'] as String))).toList();

  @override
  Future<Json?> device(String id) async {
    final rows = await (await _db).query(
      'devices',
      where: 'id = ?',
      whereArgs: [id],
    );
    return rows.isEmpty
        ? null
        : object(jsonDecode(rows.single['data'] as String));
  }

  @override
  Future<void> save(String id, Json patch) async {
    await (await _db).transaction((txn) async {
      final rows = await txn.query('devices', where: 'id = ?', whereArgs: [id]);
      final existing = rows.isEmpty
          ? <String, dynamic>{}
          : object(jsonDecode(rows.single['data'] as String));
      await txn.insert('devices', {
        'id': id,
        'data': jsonEncode({...existing, ...patch, 'id': id}),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    });
  }

  @override
  Future<void> forget(String id) async {
    await _secrets.delete(key: id);
    await (await _db).delete('devices', where: 'id = ?', whereArgs: [id]);
  }

  @override
  Future<String?> key(String id) => _secrets.read(key: id);
  @override
  Future<void> setKey(String id, String key) =>
      _secrets.write(key: id, value: key);

  @override
  Future<String?> theme() async {
    final rows = await (await _db).query(
      'preferences',
      where: 'key = ?',
      whereArgs: ['theme'],
    );
    return rows.isEmpty ? null : rows.single['value'] as String;
  }

  @override
  Future<void> setTheme(String mode) async {
    await (await _db).insert('preferences', {
      'key': 'theme',
      'value': mode,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }
}
