import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/theme/peachtalk_theme.dart';
import '../../core/widgets/prompt_symbol_bar.dart';
import '../../data/local/local_providers.dart';
import '../../data/local/models/local_models.dart';

Future<void> showTeacherProfileSheet(BuildContext context) {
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
    builder: (_) => const TeacherProfileSheet(),
  );
}

class TeacherProfileSheet extends ConsumerStatefulWidget {
  const TeacherProfileSheet({super.key});

  @override
  ConsumerState<TeacherProfileSheet> createState() =>
      _TeacherProfileSheetState();
}

class _TeacherProfileSheetState extends ConsumerState<TeacherProfileSheet> {
  final _scrollController = ScrollController();
  final _displayNameController = TextEditingController(text: '선생님');
  final _sharedNotesController = TextEditingController();
  bool _initialized = false;
  bool _saving = false;

  @override
  void dispose() {
    _scrollController.dispose();
    _displayNameController.dispose();
    _sharedNotesController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final profile = ref.read(teacherProfileProvider).value;
    final displayName = _displayNameController.text.trim();
    setState(() => _saving = true);
    await ref.read(driftRepositoryProvider).upsertTeacherProfile(
          TeacherProfileDraft(
            id: profile?.id,
            displayName: displayName.isEmpty ? '선생님' : displayName,
            sharedNotes: _sharedNotesController.text.trim(),
          ),
        );
    if (!mounted) return;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final profileAsync = ref.watch(teacherProfileProvider);
    final profile = profileAsync.value;
    if (!_initialized && profileAsync.hasValue) {
      _initialized = true;
      _displayNameController.text = profile?.displayName ?? '선생님';
      _sharedNotesController.text = profile?.sharedNotes ?? '';
    }

    if (profileAsync.isLoading && !profileAsync.hasValue) {
      return const SafeArea(
        child: SizedBox(
          height: 240,
          child: Center(child: CircularProgressIndicator()),
        ),
      );
    }

    return SafeArea(
      child: Scrollbar(
        thumbVisibility: true,
        controller: _scrollController,
        child: SingleChildScrollView(
          controller: _scrollController,
        padding: EdgeInsets.fromLTRB(
          24,
          24,
          24,
          24 + MediaQuery.viewInsetsOf(context).bottom,
        ),
          child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '선생님 소개 설정',
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                ),
                IconButton(
                  tooltip: '닫기',
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
            const SizedBox(height: 8),
            const Text(
              '모든 학생의 대화에서 이 소개를 참고합니다. 학생들이 선생님을 자연스럽게 알고 대화할 수 있도록 작성해 주세요.',
            ),
            const SizedBox(height: 24),
            TextField(
              controller: _displayNameController,
              decoration: const InputDecoration(
                labelText: '불리는 이름 (호칭)',
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _sharedNotesController,
              minLines: 6,
              maxLines: 8,
              keyboardType: TextInputType.multiline,
              decoration: const InputDecoration(
                labelText: '선생님 소개 (신상 / 페르소나)',
                hintText: '예: 평소 성격, 취미, 좋아하는 음식, 학생들과의 관계나 역할극 설정 등을 자유롭게 적어 주세요.',
                alignLabelWithHint: true,
              ),
            ),
            PromptSymbolBar(controller: _sharedNotesController),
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
          ],
        ),
        ),
      ),
    );
  }
}
