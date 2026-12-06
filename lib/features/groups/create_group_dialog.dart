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
  final _clubScrollController = ScrollController();
  final _memberScrollController = ScrollController();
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
    _clubScrollController.dispose();
    _memberScrollController.dispose();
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
    final size = MediaQuery.sizeOf(context);
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.all(16),
      child: ConstrainedBox(
        constraints: BoxConstraints.tightFor(
          width: (size.width - 32).clamp(300.0, 560.0),
          height: (size.height - 80).clamp(360.0, 680.0),
        ),
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(24),
            boxShadow: const [
              BoxShadow(
                color: Color(0x240F172A),
                blurRadius: 28,
                offset: Offset(0, 10),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(24),
            child: ColoredBox(
              color: const Color(0xFFFAFBFE),
              child: Column(
                children: [
                  _header(),
                  if (widget.room == null) _tabStrip(),
                  Expanded(
                    child: summaries.when(
                      loading: () => const Center(
                        child: CircularProgressIndicator(),
                      ),
                      error: (_, _) => const Center(
                        child: Text('학생 목록을 불러오지 못했습니다.'),
                      ),
                      data: (items) {
                        final students = items.map((e) => e.student).toList()
                          ..sort((a, b) => a.name.compareTo(b.name));
                        return widget.room == null
                            ? TabBarView(
                                controller: _tabs,
                                children: [
                                  _clubTab(students),
                                  _membersTab(students),
                                ],
                              )
                            : _membersTab(students);
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _header() => Container(
    decoration: const BoxDecoration(
      gradient: LinearGradient(colors: [Color(0xFFFFF5F8), Colors.white]),
      border: Border(bottom: BorderSide(color: Color(0xFFF1DCE6))),
    ),
    padding: const EdgeInsets.fromLTRB(18, 14, 8, 13),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.room == null ? '단톡방 만들기' : '방 이름·멤버 편집',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Color(0xFF9D174D),
                  fontSize: 19,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 3),
              const Text(
                '동아리 원클릭 선택 · 최대 8명 자유 조합 · 공식 호칭 자동 반영',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: Color(0xFF64748B), fontSize: 11),
              ),
            ],
          ),
        ),
        IconButton(
          tooltip: '닫기',
          onPressed: () => Navigator.pop(context),
          icon: const Icon(Icons.close),
        ),
      ],
    ),
  );

  Widget _tabStrip() => Container(
    decoration: const BoxDecoration(
      color: Colors.white,
      border: Border(bottom: BorderSide(color: Color(0xFFEEF2F7))),
    ),
    child: TabBar(
      controller: _tabs,
      indicatorColor: const Color(0xFFFA7A9B),
      indicatorSize: TabBarIndicatorSize.tab,
      labelColor: const Color(0xFF9D174D),
      unselectedLabelColor: const Color(0xFF64748B),
      labelStyle: const TextStyle(fontWeight: FontWeight.w700),
      tabs: const [Tab(text: '동아리로 만들기'), Tab(text: '멤버 직접 모으기')],
    ),
  );

  Widget _sectionCard({required Widget child, EdgeInsets padding = const EdgeInsets.all(14)}) =>
      Container(
        padding: padding,
        decoration: BoxDecoration(
          color: Colors.white,
          border: Border.all(color: const Color(0xFFE8EAF0)),
          borderRadius: BorderRadius.circular(16),
          boxShadow: const [
            BoxShadow(
              color: Color(0x0A0F172A),
              blurRadius: 12,
              offset: Offset(0, 3),
            ),
          ],
        ),
        child: child,
      );

  InputDecoration _inputDecoration(String hint, {Widget? prefixIcon, Widget? suffixIcon}) =>
      InputDecoration(
        hintText: hint,
        filled: true,
        fillColor: const Color(0xFFF8FAFC),
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        prefixIcon: prefixIcon,
        suffixIcon: suffixIcon,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: Color(0xFFFA7A9B), width: 1.5),
        ),
      );

  Widget _searchField(String hint) => TextField(
    controller: _search,
    onChanged: (_) => setState(() {}),
    decoration: _inputDecoration(
      hint,
      prefixIcon: const Icon(Icons.search, size: 20, color: Color(0xFF64748B)),
      suffixIcon: _search.text.isEmpty
          ? null
          : IconButton(
              tooltip: '검색어 지우기',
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
    return Padding(
      padding: const EdgeInsets.all(14),
      child: Column(children: [
      _sectionCard(
        padding: const EdgeInsets.all(12),
        child: _searchField('학교, 동아리 또는 멤버 검색'),
      ),
      const SizedBox(height: 12),
      Expanded(
        child: Scrollbar(
          controller: _clubScrollController,
          thumbVisibility: true,
          child: ListView.separated(
            controller: _clubScrollController,
            primary: false,
            itemCount: groups.length,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (_, i) {
              final group = groups[i];
              return Material(
                color: Colors.white,
                shape: RoundedRectangleBorder(
                  side: const BorderSide(color: Color(0xFFE8EAF0)),
                  borderRadius: BorderRadius.circular(14),
                ),
                clipBehavior: Clip.antiAlias,
                child: ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                  leading: _AvatarStack(students: group.students),
                  title: Row(children: [
                    Flexible(child: Text(group.club, style: const TextStyle(fontWeight: FontWeight.w700))),
                    const SizedBox(width: 8),
                    _Badge(group.school),
                  ]),
                  subtitle: Text(
                    '${group.students.length}명 · ${group.students.map((e) => e.name).take(5).join(', ')}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Color(0xFF64748B), fontSize: 12),
                  ),
                  trailing: const Icon(Icons.chevron_right, color: Color(0xFF94A3B8)),
                  onTap: _saving ? null : () => _createClub(group),
                ),
              );
            },
          ),
        ),
      ),
    ]));
  }

  Widget _membersTab(List<Student> students) {
    final schools = students.map((e) => e.school).where((e) => e.isNotEmpty).toSet().toList()..sort();
    final query = _search.text.trim().toLowerCase();
    final filtered = students.where((s) =>
      (_school == null || s.school == _school) &&
      (query.isEmpty || '${s.name} ${s.school} ${s.club}'.toLowerCase().contains(query))).toList();
    final chosen = students.where((s) => _selected.contains(s.id)).toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Expanded(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
          child: Column(children: [
            _sectionCard(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [
                  const Expanded(
                    child: Text('방 이름', style: TextStyle(color: Color(0xFF334155), fontSize: 14, fontWeight: FontWeight.w700)),
                  ),
                  _Pill('${_selected.length}/8명', pink: true),
                ]),
                const SizedBox(height: 10),
                TextField(controller: _title, decoration: _inputDecoration(_suggestedTitle(students))),
                if (chosen.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final student in chosen) _selectedMemberChip(student),
                    ],
                  ),
                ],
              ]),
            ),
            const SizedBox(height: 12),
            Expanded(
              child: _sectionCard(
                padding: const EdgeInsets.all(12),
                child: Column(children: [
                  _searchField('이름, 학교 또는 동아리 검색'),
                  const SizedBox(height: 8),
                  SizedBox(
                    height: 34,
                    child: ListView(
                      primary: false,
                      scrollDirection: Axis.horizontal,
                      children: [
                        _schoolFilter('전체', _school == null, () => setState(() => _school = null)),
                        for (final school in schools) Padding(
                          padding: const EdgeInsets.only(left: 6),
                          child: _schoolFilter(school, _school == school, () => setState(() => _school = school)),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: Scrollbar(
                      controller: _memberScrollController,
                      thumbVisibility: true,
                      child: ListView.separated(
                        controller: _memberScrollController,
                        primary: false,
                        itemCount: filtered.length,
                        separatorBuilder: (_, _) => const Divider(height: 1, color: Color(0xFFEEF2F7)),
                        itemBuilder: (_, i) => _studentRow(filtered[i]),
                      ),
                    ),
                  ),
                ]),
              ),
            ),
          ]),
        ),
      ),
      Container(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
        decoration: const BoxDecoration(
          color: Colors.white,
          border: Border(top: BorderSide(color: Color(0xFFE8EAF0))),
        ),
        child: SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(46),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
            onPressed: _selected.length >= 2 && _selected.length <= 8 && !_saving ? () => _save(students) : null,
            icon: _saving
                ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : Icon(widget.room == null ? Icons.group_add_outlined : Icons.save_outlined),
            label: Text(widget.room == null ? '단톡방 만들기 (${_selected.length}/8)' : '저장 (${_selected.length}/8)'),
          ),
        ),
      ),
    ]);
  }

  Widget _selectedMemberChip(Student student) => Container(
    padding: const EdgeInsets.fromLTRB(5, 4, 4, 4),
    decoration: BoxDecoration(
      color: const Color(0xFFF8FAFC),
      border: Border.all(color: const Color(0xFFE2E8F0)),
      borderRadius: BorderRadius.circular(10),
    ),
    child: Row(mainAxisSize: MainAxisSize.min, children: [
      StudentAvatar(name: student.name, avatarPath: student.avatarPath, radius: 10),
      const SizedBox(width: 6),
      Text(student.name, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
      const SizedBox(width: 2),
      InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => setState(() => _selected.remove(student.id)),
        child: const Padding(
          padding: EdgeInsets.all(4),
          child: Icon(Icons.close, size: 14, color: Color(0xFF94A3B8)),
        ),
      ),
    ]),
  );

  Widget _schoolFilter(String label, bool selected, VoidCallback onTap) => Material(
    color: selected ? const Color(0xFFFFF1F5) : Colors.white,
    shape: StadiumBorder(
      side: BorderSide(color: selected ? const Color(0xFFFBCFE8) : const Color(0xFFE2E8F0)),
    ),
    child: InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? const Color(0xFFBE185D) : const Color(0xFF475569),
            fontSize: 12,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
          ),
        ),
      ),
    ),
  );

  Widget _studentRow(Student student) {
    final selected = _selected.contains(student.id);
    return Material(
      color: selected ? const Color(0xFFFFF5F8) : Colors.transparent,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () {
          if (!selected && _selected.length >= 8) return;
          setState(() => selected ? _selected.remove(student.id) : _selected.add(student.id));
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          child: Row(children: [
            StudentAvatar(name: student.name, avatarPath: student.avatarPath, radius: 19),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text.rich(
                  TextSpan(children: [
                    TextSpan(text: student.name, style: const TextStyle(color: Color(0xFF1E293B), fontWeight: FontWeight.w700)),
                    TextSpan(text: '  ${studentGradeAgeLabel(student)}', style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 11)),
                  ]),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  [student.school, student.club].where((e) => e.isNotEmpty).join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Color(0xFF64748B), fontSize: 12),
                ),
              ]),
            ),
            Checkbox(
              value: selected,
              onChanged: (value) {
                if (value == true && _selected.length >= 8) return;
                setState(() => value == true ? _selected.add(student.id) : _selected.remove(student.id));
              },
            ),
          ]),
        ),
      ),
    );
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

class _Pill extends StatelessWidget {
  const _Pill(this.text, {required this.pink});
  final String text;
  final bool pink;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
    decoration: BoxDecoration(
      color: pink ? const Color(0xFFFFF1F5) : const Color(0xFFEEF5FF),
      borderRadius: BorderRadius.circular(20),
    ),
    child: Text(
      text,
      style: TextStyle(
        color: pink ? const Color(0xFFBE185D) : const Color(0xFF1D4ED8),
        fontSize: 11,
        fontWeight: FontWeight.w700,
      ),
    ),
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
