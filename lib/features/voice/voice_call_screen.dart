import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/local/app_database.dart';
import '../../data/local/local_providers.dart';
import '../../data/voice/voice_settings.dart';
import '../settings/settings_providers.dart';
import 'voice_call_controller.dart';
import 'voice_providers.dart';

class VoiceCallScreen extends ConsumerStatefulWidget {
  const VoiceCallScreen({
    super.key,
    required this.student,
    this.startMuted = false,
  });

  final Student student;
  final bool startMuted;

  @override
  ConsumerState<VoiceCallScreen> createState() => _VoiceCallScreenState();
}

class _VoiceCallScreenState extends ConsumerState<VoiceCallScreen> {
  static const _pink = Color(0xFFFA7A9B);
  static const _slate = Color(0xFF4C5B70);
  static const _blue = Color(0xFF4A8FE7);
  static const _background = Color(0xFFF3F6FA);

  late final VoiceCallController _controller;
  final _textController = TextEditingController();
  final _scrollController = ScrollController();
  final _inputFocusNode = FocusNode();
  bool _closing = false;
  int _lastTranscriptSignature = 0;

  @override
  void initState() {
    super.initState();
    _controller = VoiceCallController(
      student: widget.student,
      chatRepository: ref.read(driftRepositoryProvider),
      credentialStore: ref.read(secureCredentialStoreProvider),
      bridge: ref.read(dotsVoiceBridgeProvider),
      audioService: ref.read(voiceAudioServiceProvider),
      tts: ref.read(fishAudioLiveTtsProvider),
      sttService: ref.read(voiceSttServiceProvider),
      llmStreamer: ref.read(voiceLlmStreamerProvider),
      memorySummarizer: ref.read(memorySummarizerProvider),
    )..addListener(_handleControllerChanged);
    unawaited(_controller.startCall(startMuted: widget.startMuted));
  }

  void _handleControllerChanged() {
    final state = _controller.state;
    final signature = Object.hash(
      state.entries.length,
      state.streamingSpoken,
      state.streamingSubtitle,
    );
    if (signature == _lastTranscriptSignature) return;
    _lastTranscriptSignature = signature;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      );
    });
  }

  Future<void> _submitText() async {
    final text = _textController.text.trim();
    if (text.isEmpty) return;
    _textController.clear();
    _inputFocusNode.requestFocus();
    await _controller.sendTextTurn(text);
  }

  Future<void> _retry() async {
    await _controller.endCall();
    if (!mounted) return;
    await _controller.startCall(startMuted: _controller.state.micMuted);
  }

  Future<void> _finishAndPop() async {
    if (_closing) return;
    _closing = true;
    await _controller.endCall();
    if (mounted) Navigator.of(context).pop();
  }

  @override
  void dispose() {
    _controller.removeListener(_handleControllerChanged);
    if (!_closing) unawaited(_controller.endCall());
    _controller.dispose();
    _textController.dispose();
    _scrollController.dispose();
    _inputFocusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_finishAndPop());
      },
      child: Scaffold(
        backgroundColor: _background,
        body: SafeArea(
          child: AnimatedBuilder(
            animation: _controller,
            builder: (context, _) {
              final state = _controller.state;
              return Column(
                children: [
                  _TopHeader(
                    studentName: widget.student.name,
                    packName: state.resolvedPackName ?? '보이스 팩 확인 중',
                    language: state.language,
                    bargeInEnabled: state.bargeInEnabled,
                    hasEntries: state.entries.isNotEmpty,
                    onBack: _finishAndPop,
                    onLanguageChanged: _controller.setLanguage,
                    onBargeInChanged: _controller.setBargeInEnabled,
                    onClearLog: _controller.clearCallLog,
                  ),
                  if (state.errorMessage != null)
                    _ErrorBanner(message: state.errorMessage!, onRetry: _retry),
                  _VoiceHero(student: widget.student, state: state),
                  Expanded(
                    child: _TranscriptList(
                      controller: _scrollController,
                      entries: state.entries,
                      streamingSpoken: state.streamingSpoken,
                      streamingSubtitle: state.streamingSubtitle,
                    ),
                  ),
                  _BottomControls(
                    textController: _textController,
                    focusNode: _inputFocusNode,
                    state: state,
                    closing: _closing,
                    onSubmit: _submitText,
                    onToggleMic: _controller.toggleMicMute,
                    onToggleSpeakerphone: _controller.toggleSpeakerphone,
                    onRecognizeNativeSpeech:
                        _controller.recognizeWithAndroidNativeSpeech,
                    onInterrupt: _controller.interruptNow,
                    onEnd: _finishAndPop,
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _TopHeader extends StatelessWidget {
  const _TopHeader({
    required this.studentName,
    required this.packName,
    required this.language,
    required this.bargeInEnabled,
    required this.hasEntries,
    required this.onBack,
    required this.onLanguageChanged,
    required this.onBargeInChanged,
    required this.onClearLog,
  });

  final String studentName;
  final String packName;
  final VoiceLanguage language;
  final bool bargeInEnabled;
  final bool hasEntries;
  final Future<void> Function() onBack;
  final Future<void> Function(VoiceLanguage) onLanguageChanged;
  final Future<void> Function(bool) onBargeInChanged;
  final Future<void> Function() onClearLog;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(4, 6, 6, 8),
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(bottom: BorderSide(color: Color(0xFFE3E8EF))),
      ),
      child: Row(
        children: [
          IconButton(
            tooltip: '뒤로',
            onPressed: onBack,
            icon: const Icon(Icons.arrow_back_rounded, color: _VoiceCallScreenState._slate),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(studentName, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: _VoiceCallScreenState._slate)),
                const SizedBox(height: 3),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(color: const Color(0xFFFFEAF0), borderRadius: BorderRadius.circular(20)),
                  child: Text(packName, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11, color: Color(0xFF9A4960), fontWeight: FontWeight.w600)),
                ),
              ],
            ),
          ),
          if (hasEntries)
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: '통화 기록 비우기',
              onPressed: onClearLog,
              icon: const Icon(
                Icons.delete_sweep_outlined,
                color: Color(0xFF8995A5),
              ),
            ),
          _LanguagePill(label: 'JP', selected: language == VoiceLanguage.jp, onTap: () => onLanguageChanged(VoiceLanguage.jp)),
          const SizedBox(width: 4),
          _LanguagePill(label: 'KR', selected: language == VoiceLanguage.kr, onTap: () => onLanguageChanged(VoiceLanguage.kr)),
          const SizedBox(width: 3),
          FilterChip(
            selected: bargeInEnabled,
            onSelected: onBargeInChanged,
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            labelPadding: const EdgeInsets.symmetric(horizontal: 1),
            label: const Text('말 끊기', style: TextStyle(fontSize: 10)),
            avatar: Icon(Icons.pan_tool_rounded, size: 13, color: bargeInEnabled ? _VoiceCallScreenState._pink : Colors.grey),
            selectedColor: const Color(0xFFFFE5EC),
            side: BorderSide(color: bargeInEnabled ? _VoiceCallScreenState._pink : const Color(0xFFD9E0E8)),
          ),
        ],
      ),
    );
  }
}

class _LanguagePill extends StatelessWidget {
  const _LanguagePill({required this.label, required this.selected, required this.onTap});
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
          decoration: BoxDecoration(
            color: selected ? _VoiceCallScreenState._slate : Colors.transparent,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: selected ? _VoiceCallScreenState._slate : const Color(0xFFD5DDE7)),
          ),
          child: Text(label, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: selected ? Colors.white : _VoiceCallScreenState._slate)),
        ),
      );
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message, required this.onRetry});
  final String message;
  final Future<void> Function() onRetry;

  String get guidance {
    final lower = message.toLowerCase();
    if (lower.contains('api') || lower.contains('fish')) return '$message\n설정에서 Fish Audio API 키를 확인해 주세요.';
    if (lower.contains('음성 팩') || lower.contains('dots')) return '$message\n설정에서 DotsVoice 폴더 연결과 학생 음성 팩을 확인해 주세요.';
    return '$message\n설정을 확인한 뒤 다시 연결해 주세요.';
  }

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: const Color(0xFFFFF2F4), borderRadius: BorderRadius.circular(14), border: Border.all(color: const Color(0xFFFFC7D3))),
        child: Row(children: [
          const Icon(Icons.info_outline_rounded, color: Color(0xFFD94B6B)),
          const SizedBox(width: 10),
          Expanded(child: Text(guidance, style: const TextStyle(fontSize: 12, height: 1.45, color: Color(0xFF75394A)))),
          const SizedBox(width: 8),
          TextButton(onPressed: onRetry, child: const Text('다시 연결')),
        ]),
      );
}

class _VoiceHero extends StatelessWidget {
  const _VoiceHero({required this.student, required this.state});
  final Student student;
  final VoiceCallState state;

  String get status {
    if (state.micMuted && state.phase != VoiceCallPhase.speaking && state.phase != VoiceCallPhase.thinking) return '마이크 꺼짐 · 채팅으로 대화 가능';
    return switch (state.phase) {
      VoiceCallPhase.connecting => '연결 중…',
      VoiceCallPhase.listening => '듣고 있어요',
      VoiceCallPhase.thinking => '생각 중…',
      VoiceCallPhase.speaking => '말하는 중 (언제든 말을 끊을 수 있습니다)',
      VoiceCallPhase.error => state.statusMessage.isEmpty ? '연결을 확인해 주세요' : state.statusMessage,
      VoiceCallPhase.idle => state.statusMessage.isEmpty ? '통화 준비 중' : state.statusMessage,
    };
  }

  @override
  Widget build(BuildContext context) {
    final speaking = state.phase == VoiceCallPhase.speaking;
    final level = (speaking ? state.playbackLevel : state.micLevel).clamp(0.0, 1.0);
    final color = speaking ? _VoiceCallScreenState._pink : _VoiceCallScreenState._blue;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 10),
      child: Column(children: [
        SizedBox(
          width: 150,
          height: 150,
          child: Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              curve: Curves.easeOut,
              width: 116 + level * 28,
              height: 116 + level * 28,
              decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: color.withValues(alpha: 0.3 + level * 0.45), width: 3 + level * 5), boxShadow: [BoxShadow(color: color.withValues(alpha: 0.12 + level * 0.3), blurRadius: 16 + level * 28, spreadRadius: level * 8)]),
              padding: const EdgeInsets.all(8),
              child: ClipOval(
                child: Container(
                  color: Colors.white,
                  child: Image.asset(student.avatarPath, fit: BoxFit.cover, errorBuilder: (_, _, _) => const Icon(Icons.person_rounded, size: 58, color: Color(0xFFB7C0CC))),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          decoration: BoxDecoration(color: color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(24)),
          child: Text(status, textAlign: TextAlign.center, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: color)),
        ),
        if (state.statusMessage.isNotEmpty && state.statusMessage != status) ...[
          const SizedBox(height: 5),
          Text(state.statusMessage, style: const TextStyle(fontSize: 11, color: Color(0xFF7A8798))),
        ],
        if (state.activeOutputName.isNotEmpty) ...[
          const SizedBox(height: 6),
          _AudioRoutePill(name: state.activeOutputName),
        ],
        if (!state.micMuted && state.hasMic) ...[
          const SizedBox(height: 8),
          SizedBox(
            width: 300,
            child: Row(
              children: [
                const Icon(Icons.mic_rounded, size: 15, color: Color(0xFF6F7E91)),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    state.activeInputName.isEmpty
                        ? '기본 마이크'
                        : state.activeInputName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11, color: Color(0xFF6F7E91)),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: LinearProgressIndicator(
                    value: state.micLevel <= 0.0002
                        ? 0.0
                        : ((20 * (math.log(state.micLevel) / math.ln10) + 58) / 48)
                            .clamp(0.0, 1.0),
                    minHeight: 5,
                    borderRadius: BorderRadius.circular(4),
                    color: _VoiceCallScreenState._blue,
                    backgroundColor: const Color(0xFFDDE5EF),
                  ),
                ),
              ],
            ),
          ),
        ],
      ]),
    );
  }
}

class _AudioRoutePill extends StatelessWidget {
  const _AudioRoutePill({required this.name});

  final String name;

  @override
  Widget build(BuildContext context) {
    final lower = name.toLowerCase();
    final icon = lower.contains('이어') || lower.contains('head')
        ? Icons.headphones_rounded
        : lower.contains('스피커') || lower.contains('speaker')
            ? Icons.volume_up_rounded
            : Icons.hearing_rounded;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: const Color(0xFFE9EEF5),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 14, color: const Color(0xFF647286)),
        const SizedBox(width: 4),
        Text(name, style: const TextStyle(fontSize: 11, color: Color(0xFF647286))),
      ]),
    );
  }
}

class _TranscriptList extends StatelessWidget {
  const _TranscriptList({required this.controller, required this.entries, required this.streamingSpoken, required this.streamingSubtitle});
  final ScrollController controller;
  final List<VoiceTurnEntry> entries;
  final String streamingSpoken;
  final String streamingSubtitle;

  @override
  Widget build(BuildContext context) {
    final hasStreaming = streamingSpoken.trim().isNotEmpty || streamingSubtitle.trim().isNotEmpty;
    if (entries.isEmpty && !hasStreaming) {
      return const Center(child: Text('대화를 시작해 보세요', style: TextStyle(fontSize: 13, color: Color(0xFF8995A5))));
    }
    return ListView.builder(
      controller: controller,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      itemCount: entries.length + (hasStreaming ? 1 : 0),
      itemBuilder: (context, index) {
        if (index == entries.length) return _TranscriptBubble(isTeacher: false, spoken: streamingSpoken, subtitle: streamingSubtitle, streaming: true);
        final entry = entries[index];
        return _TranscriptBubble(isTeacher: entry.sender == 'teacher', spoken: entry.spokenText, subtitle: entry.subtitleText);
      },
    );
  }
}

class _TranscriptBubble extends StatelessWidget {
  const _TranscriptBubble({required this.isTeacher, required this.spoken, required this.subtitle, this.streaming = false});
  final bool isTeacher;
  final String spoken;
  final String subtitle;
  final bool streaming;

  @override
  Widget build(BuildContext context) {
    final trimmedSubtitle = subtitle.trim();
    final trimmedSpoken = spoken.trim();
    final primaryText = isTeacher
        ? (trimmedSpoken.isEmpty ? trimmedSubtitle : trimmedSpoken)
        : (trimmedSubtitle.isNotEmpty
            ? trimmedSubtitle
            : (streaming ? '말하는 중…' : trimmedSpoken));
    return Align(
      alignment: isTeacher ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 520),
        margin: const EdgeInsets.only(bottom: 9),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: isTeacher ? _VoiceCallScreenState._blue : _VoiceCallScreenState._slate,
          borderRadius: BorderRadius.only(topLeft: const Radius.circular(16), topRight: const Radius.circular(16), bottomLeft: Radius.circular(isTeacher ? 16 : 4), bottomRight: Radius.circular(isTeacher ? 4 : 16)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(primaryText, style: const TextStyle(color: Colors.white, fontSize: 14, height: 1.4)),
          if (streaming && trimmedSubtitle.isNotEmpty) const Padding(padding: EdgeInsets.only(top: 5), child: Text('응답 중…', style: TextStyle(color: Color(0xFFCFD6DF), fontSize: 10))),
        ]),
      ),
    );
  }
}

class _BottomControls extends StatelessWidget {
  const _BottomControls({required this.textController, required this.focusNode, required this.state, required this.closing, required this.onSubmit, required this.onToggleMic, required this.onToggleSpeakerphone, required this.onRecognizeNativeSpeech, required this.onInterrupt, required this.onEnd});
  final TextEditingController textController;
  final FocusNode focusNode;
  final VoiceCallState state;
  final bool closing;
  final Future<void> Function() onSubmit;
  final Future<void> Function() onToggleMic;
  final Future<void> Function() onToggleSpeakerphone;
  final Future<void> Function() onRecognizeNativeSpeech;
  final Future<void> Function() onInterrupt;
  final Future<void> Function() onEnd;

  @override
  Widget build(BuildContext context) {
    final canInterrupt = state.phase == VoiceCallPhase.speaking || state.phase == VoiceCallPhase.thinking;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
      decoration: const BoxDecoration(color: Colors.white, border: Border(top: BorderSide(color: Color(0xFFE0E6ED)))),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(
          controller: textController,
          focusNode: focusNode,
          textInputAction: TextInputAction.send,
          onSubmitted: (_) => unawaited(onSubmit()),
          inputFormatters: [LengthLimitingTextInputFormatter(1000)],
          decoration: InputDecoration(
            hintText: '말하기 어려우면 채팅으로 입력하세요 (Enter 전송)',
            hintStyle: const TextStyle(fontSize: 12, color: Color(0xFF8A96A5)),
            filled: true,
            fillColor: _VoiceCallScreenState._background,
            contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
            suffixIcon: Row(mainAxisSize: MainAxisSize.min, children: [
              if (Platform.isAndroid)
                IconButton(
                  tooltip: '안드로이드 음성 인식',
                  onPressed: () => unawaited(onRecognizeNativeSpeech()),
                  icon: const Icon(Icons.keyboard_voice_rounded),
                ),
              IconButton(tooltip: '전송', onPressed: onSubmit, icon: const Icon(Icons.send_rounded, color: _VoiceCallScreenState._pink)),
            ]),
          ),
        ),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(child: _ControlButton(icon: state.micMuted ? Icons.mic_off_rounded : Icons.mic_rounded, label: state.micMuted ? '채팅 전용' : '마이크 켜짐', color: state.micMuted ? const Color(0xFF7B8796) : _VoiceCallScreenState._blue, onPressed: closing ? null : onToggleMic)),
          if (Platform.isAndroid) ...[
            const SizedBox(width: 6),
            Expanded(child: _ControlButton(icon: state.speakerphoneEnabled ? Icons.volume_up_rounded : Icons.phone_in_talk_rounded, label: state.speakerphoneEnabled ? '스피커폰' : '수화기', color: _VoiceCallScreenState._blue, filled: state.speakerphoneEnabled, onPressed: closing ? null : onToggleSpeakerphone)),
          ],
          const SizedBox(width: 6),
          Expanded(child: _ControlButton(icon: Icons.pan_tool_rounded, label: '말 끊기', color: canInterrupt ? _VoiceCallScreenState._pink : const Color(0xFFADB6C2), onPressed: canInterrupt && !closing ? onInterrupt : null)),
          const SizedBox(width: 6),
          Expanded(child: _ControlButton(icon: Icons.call_end_rounded, label: '통화 종료', color: const Color(0xFFE34F5F), filled: true, onPressed: closing ? null : onEnd)),
        ]),
      ]),
    );
  }
}

class _ControlButton extends StatelessWidget {
  const _ControlButton({required this.icon, required this.label, required this.color, required this.onPressed, this.filled = false});
  final IconData icon;
  final String label;
  final Color color;
  final Future<void> Function()? onPressed;
  final bool filled;

  @override
  Widget build(BuildContext context) => SizedBox(
        height: 46,
        child: OutlinedButton.icon(
          onPressed: onPressed == null ? null : () => unawaited(onPressed!()),
          icon: Icon(icon, size: 17),
          label: Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.fade, softWrap: false, style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700))),
          style: OutlinedButton.styleFrom(
            foregroundColor: filled ? Colors.white : color,
            backgroundColor: filled ? color : color.withValues(alpha: 0.08),
            disabledForegroundColor: const Color(0xFFADB6C2),
            side: BorderSide(color: filled ? color : color.withValues(alpha: 0.35)),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          ),
        ),
      );
}
