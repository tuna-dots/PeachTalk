import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/theme/peachtalk_theme.dart';
import '../../data/local/app_database.dart';
import '../../data/local/group_chat_store.dart';
import '../../data/local/local_providers.dart';
import '../students/widgets/student_avatar.dart';
import 'group_chat_providers.dart';
import 'group_relationship_presets.dart';

Future<GroupChatRoom?> showCreateGroupChatDialog(
  BuildContext context,
  WidgetRef ref,
) => showDialog<GroupChatRoom>(
  context: context,
  builder: (_) => const _GroupEditorDialog(),
);

Future<void> showEditGroupRoomDialog(
  BuildContext context,
  WidgetRef ref,
  GroupChatRoom room,
) => showDialog<void>(
  context: context,
  builder: (_) => _GroupEditorDialog(room: room),
);

class _ClubGroup {
  const _ClubGroup(this.school, this.club, this.students);
  final String school;
  final String club;
  final List<Student> students;
}

class _GroupEditorDialog extends ConsumerStatefulWidget {
  const _GroupEditorDialog({this.room});
  final GroupChatRoom? room;

  @override
  ConsumerState<_GroupEditorDialog> createState() => _GroupEditorDialogState();
}

class _GroupEditorDialogState extends ConsumerState<_GroupEditorDialog>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;
  late final TextEditingController _title;
  final _search = TextEditingController();
  final _selected = <String>{};
  String? _school;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: widget.room == null ? 2 : 1, vsync: this);
    _title = TextEditingController(text: widget.room?.title ?? '');
    _selected.addAll(widget.room?.memberStudentIds ?? const []);
    loadStudentHonorifics()
        .then((_) {
          if (mounted) setState(() {});
        })
        .onError((_, _) {});
  }

  @override
  void dispose() {
    _tabs.dispose();
    _title.dispose();
    _search.dispose();
    super.dispose();
  }

  Future<void> _createClub(_ClubGroup group) async {
    if (_saving) return;
    setState(() => _saving = true);
    await loadStudentHonorifics();
    final room = await ref.read(groupChatStoreProvider).createRoom(
      title: '${group.club} 단톡방',
      clubLabel: '${group.school} · ${group.club}',
      memberStudentIds: group.students.map((e) => e.id).toList(),
      relationshipNotes: buildDefaultRelationshipNotesForStudents(
        group.students,
      ),
    );
    if (mounted) Navigator.pop(context, room);
  }

  String _suggestedTitle(List<Student> students) {
    final chosen = students.where((s) => _selected.contains(s.id)).toList();
    if (chosen.isEmpty) return '새 단톡방';
    if (chosen.length == 1) return chosen.first.name;
    if (chosen.length == 2) return '${chosen[0].name}, ${chosen[1].name}';
    return '${chosen[0].name}, ${chosen[1].name} 외 ${chosen.length - 2}명';
  }

  Future<void> _save(List<Student> students) async {
    if (_selected.length < 2 || _selected.length > 8 || _saving) return;
    setState(() => _saving = true);
    await loadStudentHonorifics();
    final store = ref.read(groupChatStoreProvider);
    final title = _title.text.trim().isEmpty
        ? _suggestedTitle(students)
        : _title.text.trim();
    if (widget.room == null) {
      final chosenStudents =
          students.where((s) => _selected.contains(s.id)).toList();
      final room = await store.createRoom(
        title: title,
        memberStudentIds: _selected.toList(),
        relationshipNotes: buildDefaultRelationshipNotesForStudents(
          chosenStudents,
        ),
      );
      if (mounted) Navigator.pop(context, room);
    } else {
      await store.renameRoom(widget.room!.id, title);
      await store.updateMembers(widget.room!.id, _selected.toList());
      if (mounted) Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final summaries = ref.watch(studentSummariesProvider);
    return AlertDialog(
      insetPadding: const EdgeInsets.all(20),
      titlePadding: const EdgeInsets.fromLTRB(24, 20, 12, 0),
      contentPadding: const EdgeInsets.fromLTRB(20, 12, 20, 18),
      title: Row(children: [
        Expanded(child: Text(widget.room == null ? '단톡방 만들기' : '방 이름·멤버 편집')),
        IconButton(
          tooltip: '닫기',
          onPressed: () => Navigator.pop(context),
          icon: const Icon(Icons.close),
        ),
      ]),
      content: SizedBox(
        width: (MediaQuery.sizeOf(context).width - 48).clamp(280.0, 680.0),
        height: (MediaQuery.sizeOf(context).height - 140).clamp(320.0, 610.0),
        child: summaries.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (_, _) => const Center(child: Text('학생 목록을 불러오지 못했습니다.')),
          data: (items) {
            final students = items.map((e) => e.student).toList()
              ..sort((a, b) => a.name.compareTo(b.name));
            return Column(children: [
              if (widget.room == null)
                TabBar(
                  controller: _tabs,
                  tabs: const [Tab(text: '동아리로 만들기'), Tab(text: '멤버 직접 모으기')],
                ),
              const SizedBox(height: 12),
              Expanded(
                child: widget.room == null
                    ? TabBarView(
                        controller: _tabs,
                        children: [_clubTab(students), _membersTab(students)],
                      )
                    : _membersTab(students),
              ),
            ]);
          },
        ),
      ),
    );
  }

  Widget _searchField(String hint) => TextField(
    controller: _search,
    onChanged: (_) => setState(() {}),
    decoration: InputDecoration(
      hintText: hint,
      prefixIcon: const Icon(Icons.search),
      suffixIcon: _search.text.isEmpty
          ? null
          : IconButton(
              icon: const Icon(Icons.close),
              onPressed: () => setState(_search.clear),
            ),
    ),
  );

  Widget _clubTab(List<Student> students) {
    final grouped = <String, List<Student>>{};
    for (final student in students) {
      if (student.school.trim().isEmpty || student.club.trim().isEmpty) continue;
      grouped.putIfAbsent('${student.school}\u0000${student.club}', () => []).add(student);
    }
    final query = _search.text.trim().toLowerCase();
    final groups = grouped.entries
        .where((e) => e.value.length >= 2)
        .map((e) => _ClubGroup(e.value.first.school, e.value.first.club, e.value))
        .where((g) => query.isEmpty || '${g.school} ${g.club} ${g.students.map((e) => e.name).join(' ')}'.toLowerCase().contains(query))
        .toList()
      ..sort((a, b) {
        final school = a.school.compareTo(b.school);
        return school != 0 ? school : b.students.length.compareTo(a.students.length);
      });
    return Column(children: [
      _searchField('학교, 동아리 또는 멤버 검색'),
      const SizedBox(height: 10),
      Expanded(
        child: ListView.separated(
          itemCount: groups.length,
          separatorBuilder: (_, _) => const Divider(height: 1),
          itemBuilder: (_, i) {
            final group = groups[i];
            return ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 7),
              leading: _AvatarStack(students: group.students),
              title: Row(children: [
                Flexible(child: Text(group.club, style: const TextStyle(fontWeight: FontWeight.w700))),
                const SizedBox(width: 8),
                _Badge(group.school),
              ]),
              subtitle: Text('${group.students.length}명 · ${group.students.map((e) => e.name).take(5).join(', ')}'),
              trailing: const Icon(Icons.chevron_right),
              onTap: _saving ? null : () => _createClub(group),
            );
          },
        ),
      ),
    ]);
  }

  Widget _membersTab(List<Student> students) {
    final schools = students.map((e) => e.school).where((e) => e.isNotEmpty).toSet().toList()..sort();
    final query = _search.text.trim().toLowerCase();
    final filtered = students.where((s) =>
      (_school == null || s.school == _school) &&
      (query.isEmpty || '${s.name} ${s.school} ${s.club}'.toLowerCase().contains(query))).toList();
    final chosen = students.where((s) => _selected.contains(s.id)).toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      TextField(controller: _title, decoration: InputDecoration(labelText: '방 이름', hintText: _suggestedTitle(students))),
      const SizedBox(height: 10),
      _searchField('이름, 학교 또는 동아리 검색'),
      const SizedBox(height: 8),
      SizedBox(height: 36, child: ListView(scrollDirection: Axis.horizontal, children: [
        ChoiceChip(label: const Text('전체'), selected: _school == null, onSelected: (_) => setState(() => _school = null)),
        for (final school in schools) Padding(
          padding: const EdgeInsets.only(left: 6),
          child: ChoiceChip(label: Text(school), selected: _school == school, onSelected: (_) => setState(() => _school = school)),
        ),
      ])),
      if (chosen.isNotEmpty) ...[
        const SizedBox(height: 8),
        SizedBox(height: 36, child: ListView(scrollDirection: Axis.horizontal, children: [
          for (final student in chosen) Padding(
            padding: const EdgeInsets.only(right: 6),
            child: InputChip(
              avatar: StudentAvatar(name: student.name, avatarPath: student.avatarPath, radius: 11),
              label: Text(student.name),
              onDeleted: () => setState(() => _selected.remove(student.id)),
            ),
          ),
        ])),
      ],
      const SizedBox(height: 6),
      Expanded(child: Scrollbar(
        thumbVisibility: true,
        child: ListView.builder(
          itemCount: filtered.length,
          itemBuilder: (_, i) {
            final student = filtered[i];
            final selected = _selected.contains(student.id);
            return CheckboxListTile(
              value: selected,
              controlAffinity: ListTileControlAffinity.leading,
              secondary: StudentAvatar(name: student.name, avatarPath: student.avatarPath, radius: 19),
              title: Text(student.name),
              subtitle: Text([student.school, student.club].where((e) => e.isNotEmpty).join(' · ')),
              onChanged: (value) {
                if (value == true && _selected.length >= 8) return;
                setState(() => value == true ? _selected.add(student.id) : _selected.remove(student.id));
              },
            );
          },
        ),
      )),
      const SizedBox(height: 8),
      FilledButton.icon(
        onPressed: _selected.length >= 2 && _selected.length <= 8 && !_saving ? () => _save(students) : null,
        icon: _saving ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.group_add_outlined),
        label: Text(widget.room == null ? '단톡방 만들기 (${_selected.length}/8)' : '저장 (${_selected.length}/8)'),
      ),
    ]);
  }
}

class _Badge extends StatelessWidget {
  const _Badge(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
    decoration: BoxDecoration(color: PeachTalkColors.pinkSoft, borderRadius: BorderRadius.circular(20)),
    child: Text(text, style: const TextStyle(fontSize: 11, color: PeachTalkColors.pinkDeep)),
  );
}

class _AvatarStack extends StatelessWidget {
  const _AvatarStack({required this.students});
  final List<Student> students;
  @override
  Widget build(BuildContext context) => SizedBox(
    width: 70,
    height: 42,
    child: Stack(children: [
      for (var i = 0; i < students.take(3).length; i++)
        Positioned(left: i * 17, child: StudentAvatar(name: students[i].name, avatarPath: students[i].avatarPath, radius: 18)),
    ]),
  );
}
