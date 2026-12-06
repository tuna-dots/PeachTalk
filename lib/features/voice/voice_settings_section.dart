import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/platform/voice_audio_service.dart';
import '../../core/theme/peachtalk_theme.dart';
import '../../data/voice/dots_voice_bridge.dart';
import '../../data/voice/fish_audio_live_tts.dart';
import '../../data/voice/voice_settings.dart';
import '../chat/chat_providers.dart';
import '../settings/settings_providers.dart';
import 'voice_providers.dart';

class VoiceSettingsSection extends ConsumerStatefulWidget {
  const VoiceSettingsSection({super.key});

  @override
  ConsumerState<VoiceSettingsSection> createState() =>
      _VoiceSettingsSectionState();
}

class _VoiceSettingsSectionState extends ConsumerState<VoiceSettingsSection> {
  final _dotsDirController = TextEditingController();
  final _fishKeyController = TextEditingController();
  final _fishModelController = TextEditingController();
  bool _initialized = false;
  bool _saving = false;
  bool _testing = false;
  VoiceLanguage _language = VoiceLanguage.jp;
  VoiceSttBackend _sttBackend = VoiceSttBackend.auto;
  bool _bargeIn = true;
  double _sensitivity = 0.55;
  int _silenceEndMs = 550;
  bool _saveHistory = true;
  String _inputDeviceId = '';
  String _outputDeviceId = '';

  @override
  void dispose() {
    _dotsDirController.dispose();
    _fishKeyController.dispose();
    _fishModelController.dispose();
    super.dispose();
  }

  void _load(VoiceCallSettings settings) {
    if (_initialized) return;
    _initialized = true;
    _dotsDirController.text = settings.customDotsVoiceDir;
    _fishKeyController.text = settings.fishApiKey;
    _fishModelController.text = settings.fishModel;
    _language = settings.preferredLanguage;
    _sttBackend = settings.sttBackend;
    _bargeIn = settings.bargeInEnabled;
    _sensitivity = settings.bargeInSensitivity;
    _silenceEndMs = settings.silenceEndMs;
    _saveHistory = settings.saveCallToChatHistory;
    _inputDeviceId = settings.inputDeviceId;
    _outputDeviceId = settings.outputDeviceId;
  }

  VoiceCallSettings _settings() => VoiceCallSettings(
    customDotsVoiceDir: _dotsDirController.text.trim(),
    fishApiKey: _fishKeyController.text.trim(),
    fishModel: _fishModelController.text.trim(),
    preferredLanguage: _language,
    sttBackend: _sttBackend,
    bargeInEnabled: _bargeIn,
    bargeInSensitivity: _sensitivity,
    silenceEndMs: _silenceEndMs,
    saveCallToChatHistory: _saveHistory,
    inputDeviceId: _inputDeviceId,
    outputDeviceId: _outputDeviceId,
  );

  void _message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      await ref.read(secureCredentialStoreProvider).saveVoiceSettings(_settings());
      ref.invalidate(voiceCallSettingsProvider);
      ref.invalidate(dotsVoiceDiscoveryProvider);
      _message('음성 설정을 저장했습니다.');
    } catch (error) {
      _message('음성 설정을 저장하지 못했습니다: $error');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _sync(DotsVoiceDiscoveryResult discovery) async {
    try {
      final count = await ref
          .read(dotsVoiceBridgeProvider)
          .syncPacksToRelayFolder(discovery);
      ref.invalidate(dotsVoiceDiscoveryProvider);
      _message('내 문서 중계 폴더에 $count개 팩을 동기화했습니다.');
    } catch (error) {
      _message('음성 팩을 동기화하지 못했습니다: $error');
    }
  }

  Future<void> _exportModule(DotsVoiceDiscoveryResult discovery) async {
    if (!discovery.hasVoicePacks) {
      _message('내보낼 음성 팩이 없습니다.');
      return;
    }
    try {
      final path = await ref
          .read(dotsVoiceBridgeProvider)
          .exportVoiceModuleZip(discovery);
      _message('음성 팩 모듈을 저장했습니다: $path');
    } catch (error) {
      _message('음성 팩 모듈을 내보내지 못했습니다: $error');
    }
  }

  Future<void> _importModule() async {
    try {
      final result = await ref
          .read(voiceAudioServiceProvider)
          .importVoicePackModule();
      if (result == null) return;
      ref.invalidate(dotsVoiceDiscoveryProvider);
      _message('${result.importedCount}개 음성 팩을 가져왔습니다.');
    } catch (error) {
      _message('음성 팩 모듈을 가져오지 못했습니다: $error');
    }
  }

  Future<void> _clearModule() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('음성 팩 모듈 삭제'),
        content: const Text('가져온 음성 팩 모듈을 삭제하시겠습니까?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('취소'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('삭제'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await ref.read(voiceAudioServiceProvider).clearVoicePackModule();
      ref.invalidate(dotsVoiceDiscoveryProvider);
      _message('음성 팩 모듈을 삭제했습니다.');
    } catch (error) {
      _message('음성 팩 모듈을 삭제하지 못했습니다: $error');
    }
  }

  Future<void> _testVoice(DotsVoiceDiscoveryResult discovery) async {
    if (_testing) return;
    setState(() => _testing = true);
    final settings = _settings();
    final preferred = settings.preferredLanguage == VoiceLanguage.jp
        ? discovery.jpPacks
        : discovery.krPacks;
    final fallback = settings.preferredLanguage == VoiceLanguage.jp
        ? discovery.krPacks
        : discovery.jpPacks;
    final packs = preferred.isNotEmpty ? preferred : fallback;
    final entry = packs.entries
        .where((item) => item.key.toLowerCase().contains('asuna'))
        .firstOrNull ??
        packs.entries.firstOrNull;
    if (entry == null) {
      _message('테스트할 DotsVoice 음성 팩을 찾지 못했습니다.');
      setState(() => _testing = false);
      return;
    }
    final language = discovery.jpPacks.containsKey(entry.key)
        ? VoiceLanguage.jp
        : VoiceLanguage.kr;
    final apiKey = settings.fishApiKey.isNotEmpty
        ? settings.fishApiKey
        : discovery.autoFishApiKey;
    if (apiKey.isEmpty) {
      _message('Fish Audio API 키를 입력하거나 DotsVoice 설정에 저장해 주세요.');
      setState(() => _testing = false);
      return;
    }
    final audio = ref.read(voiceAudioServiceProvider);
    try {
      await audio.startSession(
        captureMic: false,
        bargeInEnabled: false,
        bargeInSensitivity: settings.bargeInSensitivity,
        silenceEndMs: settings.silenceEndMs,
        outputDeviceId: settings.outputDeviceId,
      );
      final model = settings.fishModel.isNotEmpty
          ? settings.fishModel
          : discovery.autoFishModel.isNotEmpty
          ? discovery.autoFishModel
          : 's2.1-pro-free';
      final text = language == VoiceLanguage.jp
          ? '先生、音声テストは正常です。'
          : '선생님, 음성 테스트가 정상이에요.';
      await for (final pcm in ref.read(fishAudioLiveTtsProvider).synthesizeText(
        text,
        FishAudioVoiceRequest(
          apiKey: apiKey,
          model: model,
          packFilePath: entry.value,
          voiceDirection:
              discovery.directionFor(entry.key, language) ?? '',
          pronunciations: discovery.pronunciations,
        ),
      )) {
        await audio.pushPcm(pcm);
      }
      await audio.finishPlayback();
      _message('목소리 테스트를 재생했습니다.');
    } catch (error) {
      _message('목소리 테스트에 실패했습니다: $error');
    } finally {
      await audio.stopSession();
      if (mounted) setState(() => _testing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Keep this dependency explicit: chat playback and this tester share the
    // same provider-backed voice pipeline.
    ref.read(chatAutoVoicePlayerProvider);
    ref.read(activeChatStudentIdProvider);
    final settingsAsync = ref.watch(voiceCallSettingsProvider);
    final discoveryAsync = ref.watch(dotsVoiceDiscoveryProvider);
    final devicesAsync = ref.watch(voiceAudioDevicesProvider);
    final settings = settingsAsync.value;
    if (settings != null) _load(settings);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              '음성 통화 (음성 팩 모듈)',
              style: TextStyle(
                color: PeachTalkColors.textPrimary,
                fontSize: 16,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 14),
            discoveryAsync.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (error, _) => Text('DotsVoice 탐색 실패: $error'),
              data: (discovery) => _DiscoveryStatus(
                discovery: discovery,
                onRefresh: () => ref.invalidate(dotsVoiceDiscoveryProvider),
                onSync: () => _sync(discovery),
                onExport: () => _exportModule(discovery),
                onImport: _importModule,
                onClear: _clearModule,
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _dotsDirController,
              decoration: const InputDecoration(
                labelText: 'DotsVoice 폴더 직접 지정 (선택)',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _fishKeyController,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'Fish Audio API 키',
                hintText: '비워 두면 DotsVoice 설정에서 자동 불러옴',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _fishModelController,
              decoration: const InputDecoration(
                labelText: 'Fish Audio 모델',
                hintText: '비워 두면 DotsVoice 모델 자동 사용 (s2.1-pro-free)',
              ),
            ),
            const SizedBox(height: 16),
            _label('기본 언어'),
            _chips<VoiceLanguage>(
              values: VoiceLanguage.values,
              selected: _language,
              label: (value) => value == VoiceLanguage.jp ? '일본어 (추천)' : '한국어',
              onSelected: (value) => setState(() => _language = value),
            ),
            const SizedBox(height: 14),
            _label('STT 백엔드'),
            _chips<VoiceSttBackend>(
              values: [
                VoiceSttBackend.auto,
                VoiceSttBackend.gemini,
                VoiceSttBackend.openai,
                if (Platform.isWindows) VoiceSttBackend.localWhisper,
                if (Platform.isWindows) VoiceSttBackend.windows,
              ],
              selected: _sttBackend,
              label: (value) => switch (value) {
                VoiceSttBackend.auto => '자동 (추천)',
                VoiceSttBackend.gemini => 'Gemini Flash',
                VoiceSttBackend.openai => 'OpenAI Transcribe',
                VoiceSttBackend.localWhisper => '로컬 Whisper (무료·오프라인)',
                VoiceSttBackend.windows => 'Windows 내장',
              },
              onSelected: (value) => setState(() => _sttBackend = value),
            ),
            const SizedBox(height: 14),
            devicesAsync.when(
              loading: () => const LinearProgressIndicator(),
              error: (error, _) => Text('오디오 장치를 불러오지 못했습니다: $error'),
              data: (devices) {
                final inputId = _availableDeviceId(
                  _inputDeviceId,
                  devices.inputs,
                );
                final outputId = _availableDeviceId(
                  _outputDeviceId,
                  devices.outputs,
                );
                if (inputId != _inputDeviceId || outputId != _outputDeviceId) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (!mounted) return;
                    setState(() {
                      _inputDeviceId = inputId;
                      _outputDeviceId = outputId;
                    });
                  });
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _deviceDropdown(
                      label: '마이크 장치',
                      value: inputId,
                      devices: devices.inputs,
                      onChanged: (value) =>
                          setState(() => _inputDeviceId = value ?? ''),
                    ),
                    const SizedBox(height: 12),
                    if (Platform.isAndroid)
                      const Text(
                        '기본 출력: 수화기 (기본) · 스피커폰 전환 가능 · 이어폰 연결 시 자동 전환',
                      )
                    else
                      _deviceDropdown(
                        label: '스피커/헤드폰 장치',
                        value: outputId,
                        devices: devices.outputs,
                        onChanged: (value) =>
                            setState(() => _outputDeviceId = value ?? ''),
                      ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () => ref.invalidate(voiceAudioDevicesProvider),
                        icon: const Icon(Icons.refresh_rounded),
                        label: const Text('장치 새로고침'),
                      ),
                    ),
                  ],
                );
              },
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('실시간 말 끊기 (Barge-in)'),
              value: _bargeIn,
              onChanged: (value) => setState(() => _bargeIn = value),
            ),
            Text('민감도 ${_sensitivity.toStringAsFixed(1)}'),
            Slider(
              value: _sensitivity,
              min: 0.1,
              max: 1,
              divisions: 9,
              onChanged: _bargeIn
                  ? (value) => setState(() => _sensitivity = value)
                  : null,
            ),
            _label('말 끝난 뒤 대기'),
            _chips<int>(
              values: const [450, 550, 800],
              selected: _silenceEndMs,
              label: (value) => switch (value) {
                450 => '빠름 450ms',
                550 => '보통 550ms',
                _ => '여유 800ms',
              },
              onSelected: (value) => setState(() => _silenceEndMs = value),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('통화 기록 별도 저장 및 기억 메모 반영'),
              subtitle: const Text(
                '채팅방에는 섞지 않고 통화창에만 따로 남기며, 통화 종료 후 학생 기억 메모에 반영합니다.',
              ),
              value: _saveHistory,
              onChanged: (value) => setState(() => _saveHistory = value),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: PeachTalkColors.pinkPrimary,
                    foregroundColor: Colors.white,
                    minimumSize: const Size(0, 48),
                  ),
                  onPressed: settings == null || _saving ? null : _save,
                  icon: const Icon(Icons.save_outlined),
                  label: const Text('음성 설정 저장'),
                ),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 48),
                  ),
                  onPressed: _testing
                      ? null
                      : discoveryAsync.value == null
                      ? null
                      : () => _testVoice(discoveryAsync.value!),
                  icon: const Icon(Icons.volume_up_outlined),
                  label: const Text('목소리 테스트'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _label(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(text, style: const TextStyle(fontWeight: FontWeight.w700)),
  );

  String _availableDeviceId(String saved, List<VoiceAudioDevice> devices) =>
      saved.isNotEmpty && devices.any((device) => device.id == saved)
      ? saved
      : '';

  Widget _deviceDropdown({
    required String label,
    required String value,
    required List<VoiceAudioDevice> devices,
    required ValueChanged<String?> onChanged,
  }) => DropdownButtonFormField<String>(
    initialValue: value,
    isExpanded: true,
    decoration: InputDecoration(labelText: label),
    items: <DropdownMenuItem<String>>[
      const DropdownMenuItem(
        value: '',
        child: Text('시스템 기본 장치 (자동)'),
      ),
      ...devices.map(
        (device) => DropdownMenuItem(
          value: device.id,
          child: Text(device.name, overflow: TextOverflow.ellipsis),
        ),
      ),
    ],
    onChanged: onChanged,
  );

  Widget _chips<T>({
    required List<T> values,
    required T selected,
    required String Function(T) label,
    required ValueChanged<T> onSelected,
  }) => Wrap(
    spacing: 8,
    runSpacing: 8,
    children: values
        .map(
          (value) => ChoiceChip(
            label: Text(label(value)),
            selected: value == selected,
            selectedColor: PeachTalkColors.pinkSoft,
            onSelected: (_) => onSelected(value),
          ),
        )
        .toList(growable: false),
  );
}

class _DiscoveryStatus extends StatelessWidget {
  const _DiscoveryStatus({
    required this.discovery,
    required this.onRefresh,
    required this.onSync,
    required this.onExport,
    required this.onImport,
    required this.onClear,
  });

  final DotsVoiceDiscoveryResult discovery;
  final VoidCallback onRefresh;
  final VoidCallback onSync;
  final VoidCallback onExport;
  final VoidCallback onImport;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: PeachTalkColors.pinkSoft,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: PeachTalkColors.borderSubtle),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          discovery.hasVoicePacks
              ? '모듈 활성화됨 (JP ${discovery.jpPacks.length}개 · KR ${discovery.krPacks.length}개)'
              : '음성 팩 모듈 미설치 — 모듈을 불러오면 통화가 활성화됩니다',
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 6),
        Text(
          discovery.voicePackDirs.isEmpty
              ? '발견된 폴더: 없음'
              : '발견된 폴더:\n${discovery.voicePackDirs.join('\n')}',
          style: const TextStyle(color: PeachTalkColors.textSecondary),
        ),
        if (Platform.isWindows) ...[
          const SizedBox(height: 4),
          Text(
            'Documents 중계: ${discovery.relayDirPath}',
            style: const TextStyle(color: PeachTalkColors.textSecondary),
          ),
        ],
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (Platform.isWindows) OutlinedButton.icon(
              onPressed: onRefresh,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('자동 재탐색'),
            ),
            if (Platform.isWindows) OutlinedButton.icon(
              onPressed: onSync,
              icon: const Icon(Icons.sync_rounded),
              label: const Text('내 문서 중계 폴더에 동기화'),
            ),
            if (Platform.isWindows)
              OutlinedButton.icon(
                onPressed: onExport,
                icon: const Icon(Icons.archive_outlined),
                label: const Text('폰 전송용 모듈 ZIP 내보내기'),
              ),
            if (Platform.isAndroid)
              FilledButton.icon(
                onPressed: onImport,
                icon: const Icon(Icons.file_download_outlined),
                label: const Text('음성 팩 모듈 가져오기 (.zip / .msgpack)'),
              ),
            if (Platform.isAndroid && discovery.hasVoicePacks)
              OutlinedButton.icon(
                onPressed: onClear,
                icon: const Icon(Icons.delete_outline_rounded),
                label: const Text('모듈 삭제'),
              ),
          ],
        ),
      ],
    ),
  );
}
