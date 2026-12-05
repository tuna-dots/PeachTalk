import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:peachtalk/data/llm/secure_credential_store.dart';
import 'package:peachtalk/data/sync/adapters/supabase_sync_adapter.dart';

void main() {
  test(
    'registers a device token and sends message and read push events',
    () async {
      final requests = <http.Request>[];
      final adapter = SupabaseSyncAdapter(
        secretStore: InMemorySecureKeyValueStore({
          'peachtalk_sync_supabase_access_token': 'access-token',
          'peachtalk_sync_supabase_user_id': 'user-1',
        }),
        supabaseUrl: 'https://example.supabase.co',
        supabaseAnonKey: 'anon-key',
        httpClient: MockClient((request) async {
          requests.add(request);
          return http.Response('', 201);
        }),
      );

      await adapter.registerDevicePushToken(
        deviceId: 'device-1',
        token: 'fcm-token',
      );
      await adapter.sendPushEvent(
        action: 'message',
        studentId: 'student-1',
        title: '아로나',
        body: '메시지가 도착했어요.',
      );
      await adapter.sendPushEvent(action: 'read', studentId: 'student-1');

      expect(requests, hasLength(3));
      expect(requests[0].url.path, '/rest/v1/device_push_tokens');
      expect(requests[0].url.queryParameters['on_conflict'], 'id');
      expect(jsonDecode(requests[0].body), containsPair('id', 'device-1'));
      expect(jsonDecode(requests[0].body), containsPair('user_id', 'user-1'));
      expect(jsonDecode(requests[0].body), containsPair('token', 'fcm-token'));
      expect(jsonDecode(requests[0].body), containsPair('platform', 'android'));

      expect(requests[1].url.path, '/functions/v1/send-push');
      expect(jsonDecode(requests[1].body), {
        'action': 'message',
        'studentId': 'student-1',
        'title': '아로나',
        'body': '메시지가 도착했어요.',
      });
      expect(jsonDecode(requests[2].body), {
        'action': 'read',
        'studentId': 'student-1',
      });
    },
  );
}
