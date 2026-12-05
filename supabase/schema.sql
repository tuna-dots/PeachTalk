-- PeachTalk sync schema. AI tokens and API keys are NEVER stored in Supabase.

create table if not exists public.students (
  id uuid primary key,
  user_id uuid not null default auth.uid(),
  name text not null,
  school text not null default '',
  club text not null default '',
  status_message text not null default '',
  avatar_path text not null default '',
  system_prompt text not null,
  typing_style text not null default '',
  fanon_meme_prompt text not null default '',
  mood_state text not null default '평온',
  mood_note text not null default '',
  is_pinned boolean not null default false,
  updated_at timestamptz not null,
  is_deleted boolean not null default false
);

alter table public.students
  add column if not exists mood_state text not null default '평온';
alter table public.students
  add column if not exists mood_note text not null default '';

alter table public.students
  add column if not exists is_pinned boolean not null default false;

create table if not exists public.messages (
  id uuid primary key,
  user_id uuid not null default auth.uid(),
  student_id uuid not null references public.students(id) on delete cascade,
  sender text not null check (sender in ('student', 'teacher')),
  content text not null,
  choices_json text,
  is_read boolean not null default false,
  created_at timestamptz not null,
  updated_at timestamptz not null,
  is_deleted boolean not null default false
);

create table if not exists public.student_memories (
  student_id uuid primary key references public.students(id) on delete cascade,
  user_id uuid not null default auth.uid(),
  memory_text text not null default '',
  last_summarized_message_id uuid,
  updated_at timestamptz not null
);

create table if not exists public.teacher_profile (
  id uuid primary key,
  user_id uuid not null default auth.uid(),
  display_name text not null,
  shared_notes text not null default '',
  preferences_json text not null default '{}',
  updated_at timestamptz not null
);

alter table public.teacher_profile
  add column if not exists preferences_json text not null default '{}';

create index if not exists idx_students_user_updated_at
  on public.students (user_id, updated_at);
create index if not exists idx_messages_user_updated_at
  on public.messages (user_id, updated_at);
create index if not exists idx_student_memories_user_updated_at
  on public.student_memories (user_id, updated_at);
create index if not exists idx_teacher_profile_user_updated_at
  on public.teacher_profile (user_id, updated_at);
create index if not exists idx_messages_student_created_at
  on public.messages (student_id, created_at);

alter table public.students enable row level security;
alter table public.messages enable row level security;
alter table public.student_memories enable row level security;
alter table public.teacher_profile enable row level security;

drop policy if exists students_select_own on public.students;
create policy students_select_own on public.students
  for select using (auth.uid() = user_id);
drop policy if exists students_insert_own on public.students;
create policy students_insert_own on public.students
  for insert with check (auth.uid() = user_id);
drop policy if exists students_update_own on public.students;
create policy students_update_own on public.students
  for update using (auth.uid() = user_id) with check (auth.uid() = user_id);
drop policy if exists students_delete_own on public.students;
create policy students_delete_own on public.students
  for delete using (auth.uid() = user_id);

drop policy if exists messages_select_own on public.messages;
create policy messages_select_own on public.messages
  for select using (auth.uid() = user_id);
drop policy if exists messages_insert_own on public.messages;
create policy messages_insert_own on public.messages
  for insert with check (auth.uid() = user_id);
drop policy if exists messages_update_own on public.messages;
create policy messages_update_own on public.messages
  for update using (auth.uid() = user_id) with check (auth.uid() = user_id);
drop policy if exists messages_delete_own on public.messages;
create policy messages_delete_own on public.messages
  for delete using (auth.uid() = user_id);

drop policy if exists student_memories_select_own on public.student_memories;
create policy student_memories_select_own on public.student_memories
  for select using (auth.uid() = user_id);
drop policy if exists student_memories_insert_own on public.student_memories;
create policy student_memories_insert_own on public.student_memories
  for insert with check (auth.uid() = user_id);
drop policy if exists student_memories_update_own on public.student_memories;
create policy student_memories_update_own on public.student_memories
  for update using (auth.uid() = user_id) with check (auth.uid() = user_id);
drop policy if exists student_memories_delete_own on public.student_memories;
create policy student_memories_delete_own on public.student_memories
  for delete using (auth.uid() = user_id);

drop policy if exists teacher_profile_select_own on public.teacher_profile;
create policy teacher_profile_select_own on public.teacher_profile
  for select using (auth.uid() = user_id);
drop policy if exists teacher_profile_insert_own on public.teacher_profile;
create policy teacher_profile_insert_own on public.teacher_profile
  for insert with check (auth.uid() = user_id);
drop policy if exists teacher_profile_update_own on public.teacher_profile;
create policy teacher_profile_update_own on public.teacher_profile
  for update using (auth.uid() = user_id) with check (auth.uid() = user_id);
drop policy if exists teacher_profile_delete_own on public.teacher_profile;
create policy teacher_profile_delete_own on public.teacher_profile
  for delete using (auth.uid() = user_id);

create table if not exists public.device_push_tokens (
  id text primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  token text not null,
  platform text not null default 'android',
  updated_at timestamptz not null default now()
);

alter table public.device_push_tokens enable row level security;

drop policy if exists "Users manage own push tokens" on public.device_push_tokens;
create policy "Users manage own push tokens" on public.device_push_tokens
  for all
  using (auth.uid() = user_id)
  with check (auth.uid() = user_id);
