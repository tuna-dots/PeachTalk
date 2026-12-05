import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:peachtalk/data/llm/secure_credential_store.dart';
import 'package:peachtalk/data/local/app_database.dart';
import 'package:peachtalk/data/local/drift_repository.dart';
import 'package:peachtalk/data/local/models/local_models.dart';
import 'package:peachtalk/data/sync/adapters/noop_sync_adapter.dart';
import 'package:peachtalk/data/sync/adapters/supabase_sync_adapter.dart';
import 'package:peachtalk/data/sync/sync_adapter.dart';
import 'package:peachtalk/data/sync/sync_engine.dart';

const _jsonHeaders = <String, String>{
  'content-type': 'application/json; charset=utf-8',
};

void main() {
  group('SyncEngine', () {
    test(
      'NoopSyncAdapter stays fully offline and leaves local data untouched',
      () async {
        final database = AppDatabase.inMemory();
        addTearDown(database.close);
        final repository = DriftRepository(database);
        final student = await repository.upsertStudent(
          const StudentDraft(
            id: 'offline-student',
            name: '오프라인 학생',
            systemPrompt: '오프라인 전용',
          ),
        );
        final before = await repository.fetchPendingOutbox();
        final engine = SyncEngine(
          repository: repository,
          adapter: NoopSyncAdapter(),
          cursorStore: InMemorySecureKeyValueStore(),
        );

        final result = await engine.syncNow();

        expect(result.ran, isFalse);
        expect(result.pushedCount, 0);
        expect(result.pulledCount, 0);
        expect(
          (await repository.watchStudent(student.id).first)?.name,
          '오프라인 학생',
        );
        expect(
          (await repository.fetchPendingOutbox()).map((entry) => entry.seq),
          before.map((entry) => entry.seq),
        );
      },
    );

    test('pushes, acknowledges, pulls LWW delta, persists cursor, and never echoes', () async {
      final database = AppDatabase.inMemory();
      addTearDown(database.close);
      final repository = DriftRepository(database);
      await repository.upsertStudent(
        const StudentDraft(
          id: 'student-1',
          name: '로컬 학생',
          systemPrompt: '로컬 설정',
        ),
      );
      await repository.appendMessage(
        const MessageDraft(
          id: 'message-1',
          studentId: 'student-1',
          sender: MessageSender.teacher,
          content: '로컬 메시지',
        ),
      );
      final pending = await repository.fetchPendingOutbox();
      final remoteTime = DateTime.utc(2030, 1, 2, 3, 4, 5);
      final adapter = _RecordingSyncAdapter(
        SyncDeltaBatch(
          students: [
            {
              'id': 'student-1',
              'name': '원격 최신 학생',
              'status_message': '원격 상태',
              'avatar_path': '',
              'system_prompt': '원격 설정',
              'typing_style': '',
              'updated_at': remoteTime.toIso8601String(),
              'is_deleted': false,
            },
          ],
          messages: [
            {
              'id': 'message-1',
              'student_id': 'student-1',
              'sender': 'student',
              'content': '원격 최신 메시지',
              'choices_json': null,
              'is_read': false,
              'created_at': remoteTime.toIso8601String(),
              'updated_at': remoteTime.toIso8601String(),
              'is_deleted': false,
            },
          ],
          cursor: remoteTime.toIso8601String(),
        ),
      );
      final cursorStore = InMemorySecureKeyValueStore();
      final engine = SyncEngine(
        repository: repository,
        adapter: adapter,
        cursorStore: cursorStore,
      );

      final first = await engine.syncNow();

      expect(first.ran, isTrue);
      expect(first.pushedCount, pending.length);
      expect(adapter.pushed.single.map((entry) => entry.entity), [
        OutboxEntity.students,
        OutboxEntity.messages,
      ]);
      expect(await repository.fetchPendingOutbox(), isEmpty);
      expect(
        (await repository.watchStudent('student-1').first)?.name,
        '원격 최신 학생',
      );
      expect(
        (await repository.watchMessages('student-1').first).single.content,
        '원격 최신 메시지',
      );
      expect(await repository.fetchPendingOutbox(), isEmpty);
      expect(
        await cursorStore.read('peachtalk_sync_cursor_fake'),
        remoteTime.toIso8601String(),
      );

      await engine.syncNow();
      expect(adapter.receivedCursors, [null, remoteTime.toIso8601String()]);
      expect(await repository.fetchPendingOutbox(), isEmpty);
    });

    test(
      'first sync pulls before push and merges a seeded duplicate student',
      () async {
        final database = AppDatabase.inMemory();
        addTearDown(database.close);
        final repository = DriftRepository(database);
        await repository.upsertStudent(
          const StudentDraft(
            id: 'local-seed-asuna',
            name: '아스나',
            systemPrompt: '로컬 시드',
          ),
        );
        final remoteTime = DateTime.utc(2030, 1, 2, 3, 4, 5);
        final adapter = _RecordingSyncAdapter(
          SyncDeltaBatch(
            students: [
              {
                'id': 'remote-pc-asuna',
                'name': '아스나',
                'system_prompt': '원격 정본',
                'updated_at': remoteTime.toIso8601String(),
                'is_deleted': false,
              },
            ],
            cursor: remoteTime.toIso8601String(),
          ),
        );
        final engine = SyncEngine(
          repository: repository,
          adapter: adapter,
          cursorStore: InMemorySecureKeyValueStore(),
        );

        await engine.syncNow();

        final students = await repository.watchStudentSummaries().first;
        expect(students, hasLength(1));
        expect(students.single.student.name, '아스나');
        expect(students.single.student.id, 'remote-pc-asuna');
        expect(
          adapter.pushed.expand((batch) => batch),
          isNot(
            contains(
              predicate<SyncOutboxEntry>(
                (entry) =>
                    entry.entity == OutboxEntity.students &&
                    entry.entityId == 'local-seed-asuna',
              ),
            ),
          ),
        );
        expect(await repository.fetchPendingOutbox(), isEmpty);
      },
    );
  });

  group('SupabaseSyncAdapter', () {
    test(
      'signInWithPassword posts credentials and stores both tokens',
      () async {
        final store = InMemorySecureKeyValueStore();
        late http.Request request;
        final adapter = SupabaseSyncAdapter(
          secretStore: store,
          supabaseUrl: 'https://example.supabase.co',
          supabaseAnonKey: 'anon-key',
          httpClient: MockClient((incoming) async {
            request = incoming;
            return http.Response(
              jsonEncode({
                'access_token': 'access-token',
                'refresh_token': 'refresh-token',
                'expires_in': 3600,
                'user': {'email': 'teacher@example.com'},
              }),
              200,
              headers: _jsonHeaders,
            );
          }),
        );

        await adapter.signInWithPassword(
          email: 'teacher@example.com',
          password: '비밀번호',
        );

        expect(request.method, 'POST');
        expect(request.url.path, '/auth/v1/token');
        expect(request.url.queryParameters['grant_type'], 'password');
        expect(request.headers['apikey'], 'anon-key');
        expect(jsonDecode(request.body), {
          'email': 'teacher@example.com',
          'password': '비밀번호',
        });
        expect(
          await store.read('peachtalk_sync_supabase_access_token'),
          'access-token',
        );
        expect(
          await store.read('peachtalk_sync_supabase_refresh_token'),
          'refresh-token',
        );
      },
    );

    test(
      'signUpWithPassword posts signup and stores returned tokens',
      () async {
        final store = InMemorySecureKeyValueStore();
        late http.Request request;
        final adapter = SupabaseSyncAdapter(
          secretStore: store,
          supabaseUrl: 'https://example.supabase.co',
          supabaseAnonKey: 'anon-key',
          httpClient: MockClient((incoming) async {
            request = incoming;
            return http.Response(
              jsonEncode({
                'access_token': 'signup-access-token',
                'refresh_token': 'signup-refresh-token',
                'expires_in': 3600,
                'user': {'email': 'teacher@example.com'},
              }),
              200,
              headers: _jsonHeaders,
            );
          }),
        );

        final signedIn = await adapter.signUpWithPassword(
          email: 'teacher@example.com',
          password: '비밀번호',
        );

        expect(signedIn, isTrue);
        expect(request.method, 'POST');
        expect(request.url.path, '/auth/v1/signup');
        expect(request.headers['apikey'], 'anon-key');
        expect(jsonDecode(request.body), {
          'email': 'teacher@example.com',
          'password': '비밀번호',
        });
        expect(
          await store.read('peachtalk_sync_supabase_access_token'),
          'signup-access-token',
        );
        expect(
          await store.read('peachtalk_sync_supabase_refresh_token'),
          'signup-refresh-token',
        );
      },
    );

    test(
      'signUpWithPassword returns false while email confirmation is pending',
      () async {
        final store = InMemorySecureKeyValueStore();
        late http.Request request;
        final adapter = SupabaseSyncAdapter(
          secretStore: store,
          supabaseUrl: 'https://example.supabase.co',
          supabaseAnonKey: 'anon-key',
          httpClient: MockClient((incoming) async {
            request = incoming;
            return http.Response(
              jsonEncode({
                'user': {'email': 'teacher@example.com'},
              }),
              200,
              headers: _jsonHeaders,
            );
          }),
        );

        final signedIn = await adapter.signUpWithPassword(
          email: 'teacher@example.com',
          password: '비밀번호',
        );

        expect(signedIn, isFalse);
        expect(request.method, 'POST');
        expect(request.url.path, '/auth/v1/signup');
        expect(
          await store.read('peachtalk_sync_supabase_access_token'),
          isNull,
        );
        expect(
          await store.read('peachtalk_sync_supabase_refresh_token'),
          isNull,
        );
      },
    );

    test(
      'pushOutbox upserts students before messages with authenticated headers',
      () async {
        final requests = <http.Request>[];
        final adapter = SupabaseSyncAdapter(
          secretStore: InMemorySecureKeyValueStore({
            'peachtalk_sync_supabase_access_token': 'access-token',
          }),
          supabaseUrl: 'https://example.supabase.co',
          supabaseAnonKey: 'anon-key',
          httpClient: MockClient((request) async {
            requests.add(request);
            return http.Response('', 201);
          }),
        );
        final now = DateTime.utc(2026, 12, 4);
        final result = await adapter.pushOutbox([
          SyncOutboxEntry(
            seq: 1,
            entity: OutboxEntity.messages,
            entityId: 'message-1',
            op: OutboxOp.upsert,
            payloadJson: jsonEncode({
              'id': 'message-1',
              'student_id': 'student-1',
            }),
            createdAt: now,
          ),
          SyncOutboxEntry(
            seq: 2,
            entity: OutboxEntity.students,
            entityId: 'student-1',
            op: OutboxOp.upsert,
            payloadJson: jsonEncode({'id': 'student-1', 'name': '학생'}),
            createdAt: now,
          ),
        ]);

        expect(requests.map((request) => request.url.path), [
          '/rest/v1/students',
          '/rest/v1/messages',
        ]);
        for (final request in requests) {
          expect(request.headers['apikey'], 'anon-key');
          expect(request.headers['authorization'], 'Bearer access-token');
          expect(
            request.headers['prefer'],
            'resolution=merge-duplicates,return=minimal',
          );
        }
        expect(result.maxAcknowledgedSeq, 2);
      },
    );

    test('pushOutbox normalizes mixed student payload schemas', () async {
      late http.Request request;
      final adapter = SupabaseSyncAdapter(
        secretStore: InMemorySecureKeyValueStore({
          'peachtalk_sync_supabase_access_token': 'access-token',
        }),
        supabaseUrl: 'https://example.supabase.co',
        supabaseAnonKey: 'anon-key',
        httpClient: MockClient((incoming) async {
          request = incoming;
          return http.Response('', 201);
        }),
      );
      final now = DateTime.utc(2026, 12, 4);

      await adapter.pushOutbox([
        SyncOutboxEntry(
          seq: 1,
          entity: OutboxEntity.students,
          entityId: 'student-v1',
          op: OutboxOp.upsert,
          payloadJson: jsonEncode({'id': 'student-v1', 'name': 'v1'}),
          createdAt: now,
        ),
        SyncOutboxEntry(
          seq: 2,
          entity: OutboxEntity.students,
          entityId: 'student-v2',
          op: OutboxOp.upsert,
          payloadJson: jsonEncode({
            'id': 'student-v2',
            'name': 'v2',
            'school': '밀레니엄',
            'club': '베리타스',
          }),
          createdAt: now,
        ),
        SyncOutboxEntry(
          seq: 3,
          entity: OutboxEntity.students,
          entityId: 'student-v4',
          op: OutboxOp.upsert,
          payloadJson: jsonEncode({
            'id': 'student-v4',
            'name': 'v4',
            'is_pinned': true,
            'mood_state': '기쁨',
            'mood_note': '테스트',
            'custom_v4_field': 'value',
          }),
          createdAt: now,
        ),
      ]);

      final rows = (jsonDecode(request.body) as List)
          .cast<Map<String, Object?>>();
      final expectedKeys = rows.first.keys.toSet();
      expect(rows, hasLength(3));
      for (final row in rows) {
        expect(row.keys.toSet(), expectedKeys);
      }
      expect(rows[0]['is_pinned'], isFalse);
      expect(rows[0]['mood_state'], '평온');
      expect(rows[0]['mood_note'], '');
      expect(rows[0]['custom_v4_field'], isNull);
      expect(rows[1]['is_pinned'], isFalse);
      expect(rows[1]['mood_state'], '평온');
      expect(rows[1]['mood_note'], '');
      expect(rows[2]['is_pinned'], isTrue);
      expect(rows[2]['mood_state'], '기쁨');
      expect(rows[2]['mood_note'], '테스트');
    });

    test('pushOutbox normalizes missing teacher profile preferences', () async {
      late http.Request request;
      final adapter = SupabaseSyncAdapter(
        secretStore: InMemorySecureKeyValueStore({
          'peachtalk_sync_supabase_access_token': 'access-token',
        }),
        supabaseUrl: 'https://example.supabase.co',
        supabaseAnonKey: 'anon-key',
        httpClient: MockClient((incoming) async {
          request = incoming;
          return http.Response('', 201);
        }),
      );

      await adapter.pushOutbox([
        SyncOutboxEntry(
          seq: 1,
          entity: OutboxEntity.teacherProfile,
          entityId: 'teacher-1',
          op: OutboxOp.upsert,
          payloadJson: jsonEncode({
            'id': 'teacher-1',
            'display_name': '선생님',
            'updated_at': DateTime.utc(2026, 12, 4).toIso8601String(),
          }),
          createdAt: DateTime.utc(2026, 12, 4),
        ),
      ]);

      final rows = (jsonDecode(request.body) as List)
          .cast<Map<String, Object?>>();
      expect(rows.single['preferences_json'], '{}');
      expect(rows.single['shared_notes'], '');
    });

    test(
      'pullDelta filters every table by cursor and returns newest timestamp',
      () async {
        const cursor = '2026-12-01T00:00:00.000Z';
        final requested = <Uri>[];
        final adapter = SupabaseSyncAdapter(
          secretStore: InMemorySecureKeyValueStore({
            'peachtalk_sync_supabase_access_token': 'access-token',
          }),
          supabaseUrl: 'https://example.supabase.co',
          supabaseAnonKey: 'anon-key',
          httpClient: MockClient((request) async {
            requested.add(request.url);
            final rows = switch (request.url.pathSegments.last) {
              'students' => [
                {
                  'id': 'student-1',
                  'name': '한국어 학생',
                  'updated_at': '2026-12-02T00:00:00.000Z',
                },
              ],
              'messages' => [
                {
                  'id': 'message-1',
                  'content': '한국어 메시지',
                  'updated_at': '2026-12-03T00:00:00.000Z',
                },
              ],
              _ => <Map<String, Object?>>[],
            };
            return http.Response(jsonEncode(rows), 200, headers: _jsonHeaders);
          }),
        );

        final batch = await adapter.pullDelta(cursor: cursor);

        expect(requested, hasLength(4));
        for (final uri in requested) {
          expect(uri.queryParameters['updated_at'], 'gt.$cursor');
          expect(uri.queryParameters['select'], '*');
        }
        expect(batch.students.single['name'], '한국어 학생');
        expect(batch.messages.single['content'], '한국어 메시지');
        expect(batch.cursor, '2026-12-03T00:00:00.000Z');
      },
    );
  });
}

final class _RecordingSyncAdapter implements SyncAdapter {
  _RecordingSyncAdapter(this.delta);

  final SyncDeltaBatch delta;
  final List<List<SyncOutboxEntry>> pushed = [];
  final List<String?> receivedCursors = [];

  @override
  String get backendId => 'fake';

  @override
  Future<bool> isAuthenticated() async => true;

  @override
  Future<SyncPushResult> pushOutbox(List<SyncOutboxEntry> entries) async {
    pushed.add(List<SyncOutboxEntry>.of(entries));
    return SyncPushResult(maxAcknowledgedSeq: entries.last.seq);
  }

  @override
  Future<SyncDeltaBatch> pullDelta({String? cursor}) async {
    receivedCursors.add(cursor);
    return delta;
  }
}
