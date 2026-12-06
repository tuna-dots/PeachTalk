import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/theme/peachtalk_theme.dart';
import '../../core/widgets/prompt_symbol_bar.dart';
import '../../data/local/local_providers.dart';
import '../../data/local/models/local_models.dart';
import '../chat/chat_providers.dart';
import '../proactive/proactive_models.dart';
import '../proactive/proactive_providers.dart';
import 'widgets/student_avatar.dart';

Future<void> showStudentProfileSheet(
  BuildContext context,
  String studentId,
) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    constraints: BoxConstraints(
      maxHeight: MediaQuery.sizeOf(context).height * 0.86,
    ),
    backgroundColor: PeachTalkColors.surfaceWhite,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    clipBehavior: Clip.antiAlias,
    builder: (_) => StudentProfileSheet(studentId: studentId),
  );
}

class StudentProfileSheet extends ConsumerStatefulWidget {
  const StudentProfileSheet({super.key, required this.studentId});

  final String studentId;

  @override
  ConsumerState<StudentProfileSheet> createState() =>
      _StudentProfileSheetState();
}

class _StudentProfileSheetState extends ConsumerState<StudentProfileSheet> {
  final _scrollController = ScrollController();
  final _nameController = TextEditingController();
  final _statusController = TextEditingController();
  final _avatarController = TextEditingController();
  final _systemPromptController = TextEditingController();
  final _typingStyleController = TextEditingController();
  final _fanonMemePromptController = TextEditingController();
  final _memoryController = TextEditingController();
  bool _studentInitialized = false;
  bool _isPinned = false;
  bool _memoryInitialized = false;
  bool _proactiveLevelInitialized = false;
  StudentProactiveLevel _selectedProactiveLevel = StudentProactiveLevel.normal;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _nameController.addListener(_refreshPreview);
    _avatarController.addListener(_refreshPreview);
    _memoryController.addListener(_refreshPreview);
  }

  void _refreshPreview() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _nameController.dispose();
    _statusController.dispose();
    _avatarController.dispose();
    _systemPromptController.dispose();
    _typingStyleController.dispose();
    _fanonMemePromptController.dispose();
    _memoryController.dispose();
    super.dispose();
  }

  int get _memoryLineCount => _memoryController.text
      .split(RegExp(r'\r?\n'))
      .where((line) => line.trim().isNotEmpty)
      .length;

  Future<void> _save() async {
    final student = ref.read(studentDetailProvider(widget.studentId)).value;
    final memory = ref.read(studentMemoryProvider(widget.studentId)).value;
    if (student == null || _saving) return;

    setState(() => _saving = true);
    final repository = ref.read(driftRepositoryProvider);
    await repository.upsertStudent(
      StudentDraft(
        id: student.id,
        name: _nameController.text.trim(),
        school: student.school,
        club: student.club,
        statusMessage: _statusController.text.trim(),
        avatarPath: _avatarController.text.trim(),
        systemPrompt: _systemPromptController.text.trim(),
        typingStyle: _typingStyleController.text.trim(),
        fanonMemePrompt: _fanonMemePromptController.text.trim(),
        moodState: student.moodState,
        moodNote: student.moodNote,
        isPinned: _isPinned,
      ),
    );
    if (!mounted) return;
    await repository.upsertStudentMemory(
      studentId: widget.studentId,
      memoryText: _memoryController.text,
      lastSummarizedMessageId: memory?.lastSummarizedMessageId,
    );
    if (!mounted) return;
    await ref
        .read(proactiveSettingsControllerProvider.notifier)
        .setStudentLevel(widget.studentId, _selectedProactiveLevel);
    if (!mounted) return;
    Navigator.of(context).pop();
  }

  Future<void> _confirmClearMessages() async {
    var resetMemory = false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('대화 내역 초기화'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '이 학생과의 모든 대화 내역을 삭제할까요? 초기화된 대화는 되돌릴 수 없습니다.',
              ),
              const SizedBox(height: 12),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('학생 기억 메모도 함께 초기화'),
                value: resetMemory,
                onChanged: (value) {
                  setDialogState(() => resetMemory = value ?? false);
                },
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('취소'),
            ),
            TextButton(
              style: TextButton.styleFrom(
                foregroundColor: Theme.of(context).colorScheme.error,
              ),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('초기화'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;

    await ref.read(driftRepositoryProvider).clearStudentMessages(
          widget.studentId,
          resetMemory: resetMemory,
        );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('대화 내역을 초기화했습니다.')),
    );
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final studentAsync = ref.watch(studentDetailProvider(widget.studentId));
    final memoryAsync = ref.watch(studentMemoryProvider(widget.studentId));
    final proactiveSettingsAsync = ref.watch(proactiveSettingsControllerProvider);
    final student = studentAsync.value;
    final memory = memoryAsync.value;

    if (!_studentInitialized && student != null) {
      _studentInitialized = true;
      _nameController.text = student.name;
      _statusController.text = student.statusMessage;
      _avatarController.text = student.avatarPath;
      _systemPromptController.text = student.systemPrompt;
      _typingStyleController.text = student.typingStyle;
      _fanonMemePromptController.text = student.fanonMemePrompt;
      _isPinned = student.isPinned;
    }
    if (!_memoryInitialized && memoryAsync.hasValue) {
      _memoryInitialized = true;
      _memoryController.text = memory?.memoryText ?? '';
    }
    if (!_proactiveLevelInitialized && proactiveSettingsAsync.value != null && student != null) {
      _proactiveLevelInitialized = true;
      _selectedProactiveLevel = proactiveSettingsAsync.value!.levelFor(
        student.id,
        student.name,
      );
    }

    if (studentAsync.isLoading && student == null) {
      return const SafeArea(
        child: SizedBox(
          height: 240,
          child: Center(child: CircularProgressIndicator()),
        ),
      );
    }

    if (student == null) {
      return const SafeArea(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Text('학생 정보를 불러오지 못했습니다.'),
        ),
      );
    }

    final lineCount = _memoryLineCount;
    final warning = lineCount > 15;
    return SafeArea(
      child: Scrollbar(
        thumbVisibility: true,
        controller: _scrollController,
        child: SingleChildScrollView(
          controller: _scrollController,
        padding: EdgeInsets.fromLTRB(
          24,
          20,
          24,
          24 + MediaQuery.viewInsetsOf(context).bottom,
        ),
          child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Stack(
              alignment: Alignment.center,
              children: [
                StudentAvatar(
                  name: _nameController.text,
                  avatarPath: _avatarController.text,
                  radius: 36,
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: IconButton(
                    tooltip: '닫기',
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ),
              ],
            ),
            if (student.school.isNotEmpty || student.club.isNotEmpty) ...[
              const SizedBox(height: 10),
              Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: PeachTalkColors.pinkSoft,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    [student.school, student.club]
                        .where((value) => value.isNotEmpty)
                        .join(' · '),
                    style: const TextStyle(
                      color: PeachTalkColors.textSecondary,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('상단 고정'),
              subtitle: const Text(
                '이 학생을 목록 맨 위에 고정하고 선톡 우선 대상으로 지정합니다.',
              ),
              value: _isPinned,
              onChanged: (value) => setState(() => _isPinned = value),
            ),
            _MoodStatusCard(
              moodState: student.moodState,
              moodNote: student.moodNote,
              onReset: () async {
                await ref.read(driftRepositoryProvider).updateStudentMood(
                      student.id,
                      moodState: '평온',
                      moodNote: '',
                    );
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('감정 상태를 평온으로 초기화했습니다.')),
                );
              },
            ),
            const SizedBox(height: 24),
            TextField(
              controller: _nameController,
              decoration: const InputDecoration(labelText: '이름'),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _statusController,
              decoration: const InputDecoration(labelText: '상태 메시지'),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _avatarController,
              decoration: const InputDecoration(
                labelText: '프로필 이미지 경로',
                helperText: '로컬 에셋 또는 PC/휴대전화의 이미지 파일 경로를 입력해 주세요.',
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _systemPromptController,
              minLines: 5,
              maxLines: 10,
              keyboardType: TextInputType.multiline,
              decoration: const InputDecoration(
                labelText: '캐릭터 설정 (System Prompt)',
                alignLabelWithHint: true,
              ),
            ),
            PromptSymbolBar(controller: _systemPromptController),
            const SizedBox(height: 16),
            TextField(
              controller: _typingStyleController,
              minLines: 3,
              maxLines: 6,
              keyboardType: TextInputType.multiline,
              decoration: const InputDecoration(
                labelText: '말투 스타일',
                alignLabelWithHint: true,
              ),
            ),
            PromptSymbolBar(controller: _typingStyleController),
            const SizedBox(height: 16),
            TextField(
              controller: _fanonMemePromptController,
              minLines: 3,
              maxLines: 6,
              keyboardType: TextInputType.multiline,
              decoration: const InputDecoration(
                labelText: '2차창작 밈 프롬프트 (설정에서 ON일 때만 반영)',
                hintText: '예: 팬덤에서 유명한 밈이나 개그 포인트를 적어 두세요.',
                alignLabelWithHint: true,
              ),
            ),
            PromptSymbolBar(controller: _fanonMemePromptController),
            const SizedBox(height: 24),
            Text(
              '선톡 성향',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            const Text(
              '이 학생이 먼저 톡을 보내거나 읽씹·안읽씹에 반응하는 빈도를 설정합니다.',
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: StudentProactiveLevel.values
                  .map(
                    (level) => ChoiceChip(
                      label: Text(level.label),
                      selected: _selectedProactiveLevel == level,
                      selectedColor: PeachTalkColors.pinkSoft,
                      onSelected: (_) {
                        setState(() => _selectedProactiveLevel = level);
                      },
                    ),
                  )
                  .toList(growable: false),
            ),
            const SizedBox(height: 24),
            Text(
              '학생 기억 메모',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            const Text(
              '학생이 기억하는 내용입니다. 최대 15줄까지 직접 수정할 수 있습니다.',
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _memoryController,
              minLines: 6,
              maxLines: 12,
              keyboardType: TextInputType.multiline,
              decoration: const InputDecoration(
                hintText: '- 기억할 내용을 한 줄씩 입력해 주세요.',
                alignLabelWithHint: true,
              ),
            ),
            PromptSymbolBar(controller: _memoryController),
            const SizedBox(height: 8),
            Text(
              '현재 $lineCount / 15줄',
              textAlign: TextAlign.end,
              style: TextStyle(
                color: warning
                    ? Theme.of(context).colorScheme.error
                    : PeachTalkColors.textSecondary,
                fontWeight: warning ? FontWeight.bold : FontWeight.normal,
              ),
            ),
            const SizedBox(height: 24),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: _saving
                        ? null
                        : () => Navigator.of(context).pop(),
                    child: const Text('취소'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    onPressed: _saving ? null : _save,
                    child: Text(_saving ? '저장 중...' : '저장'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('고급 설정'),
              childrenPadding: const EdgeInsets.only(bottom: 8),
              children: [
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Theme.of(context).colorScheme.error,
                      side: BorderSide(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                    onPressed: _confirmClearMessages,
                    child: const Text('대화 내역 초기화'),
                  ),
                ),
              ],
            ),
          ],
        ),
        ),
      ),
    );
  }
}

class _MoodStatusCard extends StatelessWidget {
  const _MoodStatusCard({
    required this.moodState,
    required this.moodNote,
    required this.onReset,
  });

  final String moodState;
  final String moodNote;
  final Future<void> Function() onReset;

  @override
  Widget build(BuildContext context) {
    final trimmedNote = moodNote.trim();
    final showReset = moodState != '평온' || trimmedNote.isNotEmpty;
    final color = switch (moodState) {
      '평온' => Colors.blueGrey,
      '기쁨' => Colors.green,
      '부끄러움' => Colors.pink,
      '서운함' => Colors.blue,
      '삐짐' => Colors.orange,
      '화남' => Colors.red,
      _ => Colors.blueGrey,
    };

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.18)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  '현재 감정 상태',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  moodState,
                  style: TextStyle(
                    color: color,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            trimmedNote.isEmpty
                ? '특별한 감정 변화가 없는 평온한 상태입니다.'
                : trimmedNote,
            style: const TextStyle(
              color: PeachTalkColors.textSecondary,
              height: 1.4,
            ),
          ),
          if (showReset) ...[
            const SizedBox(height: 4),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: onReset,
                child: const Text('평온으로 초기화'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
