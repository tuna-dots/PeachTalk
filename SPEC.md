# PeachTalk Technical Specification (`SPEC.md`)

## 1. Product Summary

- **Project Name:** PeachTalk (`peachtalk`)
- **Workspace Root:** `C:\DK\PeachTalk`
- **Platforms:** Windows Desktop (`.exe`) and Android (`.apk`)
- **Core Stack:** Flutter, Riverpod, Drift (SQLite), `flutter_secure_storage`
- **Visual Direction:** Clean pink/white vertical messenger UI inspired by Blue Archive's MomoTalk, with user-replaceable custom SD student avatars (local asset or local file path).

---

## 2. Database Schema Specification

All domain tables exist identically in Local Drift (SQLite) and Supabase (PostgreSQL, with `user_id uuid NOT NULL DEFAULT auth.uid()` added on the server side for RLS isolation). `sync_outbox` is strictly local.

### 2.1 `students`

| Column | Local Drift Type | Constraints / Default | Notes |
| :--- | :--- | :--- | :--- |
| `id` | `TEXT` | `PRIMARY KEY` | Client-generated UUID v4 |
| `name` | `TEXT` | `NOT NULL` | Display name (e.g., Asuna, Neru, Noa) |
| `status_message` | `TEXT` | `NOT NULL`, default `''` | Short status line shown in student list & profile |
| `avatar_path` | `TEXT` | `NOT NULL`, default `''` | Local asset path (`assets/...`) or local filesystem path |
| `system_prompt` | `TEXT` | `NOT NULL` | Persona instructions for this student |
| `typing_style` | `TEXT` | `NOT NULL`, default `''` | Speech habits, punctuation, message splitting hints |
| `updated_at` | `DATETIME` (UTC) | `NOT NULL` | UTC timestamp updated on every write |
| `is_deleted` | `BOOLEAN` | `NOT NULL`, default `false` | Soft-delete flag |

### 2.2 `messages`

| Column | Local Drift Type | Constraints / Default | Notes |
| :--- | :--- | :--- | :--- |
| `id` | `TEXT` | `PRIMARY KEY` | Client-generated UUID v4 |
| `student_id` | `TEXT` | `NOT NULL`, `REFERENCES students(id)` | Conversation owner |
| `sender` | `TEXT` | `NOT NULL`, `'student' \| 'teacher'` | Enum-backed text column |
| `content` | `TEXT` | `NOT NULL` | Single message bubble text |
| `choices_json` | `TEXT` | `NULLABLE` | JSON string array (max 2 items) attached to final bubble of an AI turn |
| `is_read` | `BOOLEAN` | `NOT NULL`, default `false` | Used to compute unread count badges for student messages |
| `created_at` | `DATETIME` (UTC) | `NOT NULL` | Message creation timestamp (UTC) |
| `updated_at` | `DATETIME` (UTC) | `NOT NULL` | Last modification timestamp (UTC, e.g., read state or soft delete) |
| `is_deleted` | `BOOLEAN` | `NOT NULL`, default `false` | Soft-delete flag |

**Recommended Indexes:**
- `idx_messages_student_created` on `(student_id, created_at)`
- `idx_messages_unread` on `(student_id, sender, is_read, is_deleted)`

### 2.3 `student_memories`

| Column | Local Drift Type | Constraints / Default | Notes |
| :--- | :--- | :--- | :--- |
| `student_id` | `TEXT` | `PRIMARY KEY`, `REFERENCES students(id)` | 1:1 with `students` |
| `memory_text` | `TEXT` | `NOT NULL`, default `''` | Plain-text bullet list, max 15 non-empty lines |
| `last_summarized_message_id` | `TEXT` | `NULLABLE` | UUID of last message included in memory summary |
| `updated_at` | `DATETIME` (UTC) | `NOT NULL` | UTC timestamp |

### 2.4 `teacher_profile`

| Column | Local Drift Type | Constraints / Default | Notes |
| :--- | :--- | :--- | :--- |
| `id` | `TEXT` | `PRIMARY KEY` | Client-generated UUID v4 (singleton record per user) |
| `display_name` | `TEXT` | `NOT NULL` | How students address the user (default: `선생님`) |
| `shared_notes` | `TEXT` | `NOT NULL`, default `''` | Teacher personal / persona introduction shared across all students (e.g., background, hobbies, relationship context) |
| `updated_at` | `DATETIME` (UTC) | `NOT NULL` | UTC timestamp |

### 2.5 `sync_outbox` (Local-Only)

| Column | Local Drift Type | Constraints / Default | Notes |
| :--- | :--- | :--- | :--- |
| `seq` | `INTEGER` | `PRIMARY KEY AUTOINCREMENT` | Monotonic local push order |
| `entity` | `TEXT` | `NOT NULL` | `'students' \| 'messages' \| 'student_memories' \| 'teacher_profile'` |
| `entity_id` | `TEXT` | `NOT NULL` | Target primary key UUID (`student_id` for `student_memories`) |
| `op` | `TEXT` | `NOT NULL` | `'upsert' \| 'delete'` |
| `payload_json` | `TEXT` | `NOT NULL` | Canonical JSON snapshot with ISO-8601 UTC timestamps |
| `created_at` | `DATETIME` (UTC) | `NOT NULL` | Enqueue timestamp (UTC) |

---

## 3. Repository & Transactional Outbox Contract (`DriftRepository`)

`DriftRepository` is the single entry point for all local domain operations:

### 3.1 Read / Reactive Streams
- `Stream<List<StudentSummary>> watchStudentSummaries()` — Active (`is_deleted = false`) students with last message preview, last message timestamp, and unread count (`sender = 'student' AND is_read = false AND is_deleted = false`).
- `Stream<Student?> watchStudent(String studentId)`
- `Stream<List<Message>> watchMessages(String studentId)` — Active messages ordered by `created_at ASC, id ASC`.
- `Future<List<Message>> getRecentMessages(String studentId, {int limit = 25})` — Latest non-deleted messages returned in chronological order.
- `Stream<StudentMemory?> watchStudentMemory(String studentId)`
- `Stream<TeacherProfile?> watchTeacherProfile()`

### 3.2 Write Operations (All Atomic with `sync_outbox`)
- `Future<Student> upsertStudent(StudentDraft draft)`
- `Future<void> softDeleteStudent(String studentId)` — Sets `is_deleted = true`, updates `updated_at`, enqueues `op = 'delete'`.
- `Future<Message> appendMessage(MessageDraft draft)` — Inserts message + enqueues `op = 'upsert'`.
- `Future<void> markStudentMessagesRead(String studentId)` — Marks unread student messages as `is_read = true`, updates `updated_at`, and enqueues `op = 'upsert'` for each modified message inside one transaction.
- `Future<void> softDeleteMessage(String messageId)` — Sets `is_deleted = true`, updates `updated_at`, enqueues `op = 'delete'`.
- `Future<StudentMemory> upsertStudentMemory({required String studentId, required String memoryText, String? lastSummarizedMessageId})` — Enforces the 15-line cap normalization before persisting and enqueueing `op = 'upsert'`.
- `Future<TeacherProfile> upsertTeacherProfile(TeacherProfileDraft draft)`

### 3.3 Sync Engine Hooks (Phase 4)
- `Future<List<SyncOutboxEntry>> fetchPendingOutbox({int limit = 100})`
- `Future<void> deleteOutboxEntriesThrough(int maxSeq)`
- `Future<void> applyRemoteChanges(SyncDeltaBatch batch)` — Applies LWW merge directly to domain tables without writing to `sync_outbox`.

### 3.4 Seed Data Specification (Phase 1)
- Idempotent initialization (`seedInitialDataIfEmpty()`): runs only when `students` table is empty (and creates default `teacher_profile` if empty).
- Uses deterministic or freshly generated UUID v4 values (fresh UUID v4 on first run, checked by table emptiness so re-launches never duplicate rows).
- **Seed Students (7 placeholders):**
  1. **아스나 (Asuna)** — Bright, energetic, playful typing style.
  2. **네루 (Neru)** — Blunt, short bursts, tsundere typing style.
  3. **카즈사 (Kazusa)** — Cool, dry, relaxed cat-like typing style with subtle warmth.
  4. **나기사 (Nagisa)** — Polite, composed, tea-party formal typing style.
  5. **미모리 (Mimori)** — Gentle, warm, soft-spoken, caring typing style.
  6. **히나타 (Hinata)** — Earnest, sweet, slightly flustered yet sincere typing style.
  7. **히마리 (Himari)** — Playfully self-praising, sharp-witted, elegant hacker typing style.
- Each seed student receives an initial `student_memories` row (empty or 1–2 concise starter bullets) and 1–2 welcome messages so unread badges and chat history are testable from Phase 1/2.
- Seed writes should either bypass outbox or be consistent; **Decision:** Local initial seed writes via `DriftRepository` (or marks as local initial state). Writing through `DriftRepository` ensures a new account's first sync pushes the user's initial workspace cleanly, while pulling an existing account merges by `updated_at`.

---

## 4. Core UX & Interaction Specification

### 4.1 Visual Theme (MomoTalk-Inspired)
- Primary Accent: Pink (`#FB7185` / `#F472B6` header & highlights)
- Background: Clean White / Soft Warm Gray (`#FFFFFF`, `#F8FAFC`)
- Student Bubbles: Dark charcoal/slate (`#334155` or `#4C566A`) with white text, or light card with clean border; Teacher Bubbles: Sky/Cobalt Blue (`#3B82F6` / `#4A90E2`) with white text.
- Reply Choice Buttons: MomoTalk signature blue outlined/tinted action pills below the latest student turn.
- Unread Badge: Circular red pill (`#EF4444`) with white count on student list rows.
- Custom Avatar Support: Renders `Image.asset` for `assets/...`, `Image.file` for local filesystem paths, and a clean pink/white fallback monogram avatar if the file is missing or empty.

### 4.2 Bubble Splitting & Sequential Output
- AI responses must return structured JSON:
```json
{
  "messages": [
    "선생님, 지금 시간 괜찮아요?",
    "잠깐 보여드릴 게 있는데!"
  ],
  "choices": [
    "응, 무슨 일이야?",
    "조금만 기다려 줄래?"
  ]
}
```
- Constraints:
  - `messages`: 1 to 6 short strings (non-empty). If the model returns plain text instead of valid JSON, fallback parser splits by sentence/paragraph into 1–3 bubbles gracefully without crashing.
  - `choices`: optional array of 0 to 2 strings. Truncated to max 2 if model returns more.
- Playback Rhythm:
  1. Show typing indicator (`...`) for **0.7–1.5 seconds** (scaled slightly by bubble length within `[700ms, 1500ms]`, configurable/deterministic in tests).
  2. Persist and display bubble `i` via `DriftRepository.appendMessage(...)`.
  3. Attach `choices_json` **only to the final bubble** of the turn.
  4. Repeat until all bubbles in the turn are emitted.
  5. If the user leaves the chat mid-playback, remaining bubbles in the already-received turn still persist cleanly to Drift as unread student messages so no reply is lost.

### 4.3 Dual Input Mode (Choices + Free Text)
- When the latest student message has non-empty `choices_json`, display up to 2 MomoTalk-style blue choice buttons above the input bar.
- Tapping a choice sends that text as a teacher message and clears the active choice prompt.
- The free-text input bar remains available at all times; typing and sending a custom message also supersedes the displayed choices.

### 4.4 Student Profile & Direct Memory Editor
- Tapping a student's avatar or header opens the Student Profile sheet/modal containing:
  - Avatar preview + local file path input/picker to replace custom SD avatar (`avatar_path`).
  - Editable `name`, `status_message`, `system_prompt`, `typing_style`.
  - **Memory Editor:** Direct multi-line plain-text editor displaying `student_memories.memory_text` with live line counter (`X / 15줄`). Saving normalizes bullet lines to at most 15 non-empty lines and persists through `DriftRepository`.

### 4.4.1 Teacher Profile & Introduction Editor (선생님 소개)
- Accessible from the Student List header bar (e.g., Teacher Profile icon/button).
- Lets the user configure:
  - **Display Name (`display_name`):** How students address the user (default: `선생님`).
  - **Teacher Introduction (`shared_notes`):** Multi-line plain-text description of the user's real or persona profile (personality, routine, hobbies, preferences, shared background with students) that every student's AI prompt references so conversations feel natural and familiar from the start.
- Persists directly through `DriftRepository.upsertTeacherProfile(...)` (Local-First + Transactional Outbox).

### 4.5 Proactive Messages (선톡) & Unread/Read-No-Reply Reactions
- Define a `ProactiveMessageTrigger` / `ProactiveScheduler` abstraction (full scheduling & notifications wired in Phase 5, with transparent user-editable controls and zero hidden stats):
  - **Global Controls (Settings):**
    - Master **Proactive Messages ON/OFF** toggle.
    - **Unanswered Reaction (안읽씹/읽씹 투정) ON/OFF** toggle.
    - Global frequency scale (`low` / `normal` / `high`) and optional quiet hours.
  - **Per-Student Transparent Tendency (User-Editable in Student Profile, NOT a hidden stat):**
    - `proactive_level`: `off` (안 함) | `low` (가끔) | `normal` (보통) | `high` (자주).
    - Example defaults by personality: Asuna (`high`), Himari (`high`), Neru (`normal`), Nagisa (`normal`), Kazusa (`low`), Mimori (`low`), Hinata (`off` or `low`). Fully editable by the user at any time.
  - **Trigger Context Detection (Derived purely from existing `messages` rows — no hidden counters/stats):**
    - **Proactive Opener (일반 선톡):** Idle period since last conversation exceeds student's effective interval (student tendency × global frequency).
    - **Unread Follow-up (안읽씹 반응):** Latest message is from `student` with `is_read = false` and elapsed time exceeds threshold.
    - **Read-No-Reply Follow-up (읽씹 투정):** Latest message is from `student` with `is_read = true` and no `teacher` reply within threshold.
  - **Anti-Spam Guardrail:** Caps consecutive unanswered proactive/follow-up messages per student (default max 1–2) until the teacher replies, and enforces cooldown intervals.
  - Persists generated messages via `DriftRepository.appendMessage(isRead: false)`, automatically incrementing the red unread badge and emitting a local notification (Windows/Android in Phase 5).

---

## 5. AI Integration & Memory Engine Specification

### 5.1 Provider 1: Sign in with ChatGPT (Default Recommended)
- **Authentication:** OAuth 2.0 Authorization Code Flow with PKCE (`S256`) + dynamic client registration:
  1. Generate/load persistent `ext_agent_host_id` from `flutter_secure_storage`.
  2. Perform dynamic registration / auth initiation to obtain `client_id`.
  3. Open system browser to authorization URL with PKCE `code_challenge` and local loopback redirect URI (`http://127.0.0.1:<port>/callback`).
  4. Receive authorization code on local callback server, exchange for `access_token` and `refresh_token`, store strictly in `flutter_secure_storage`.
  5. Refresh expired tokens automatically using `refresh_token`.
- **Inference:** Call OpenAI Responses API with `store: false` and `stream: true`, assembling streamed output deltas into the structured JSON reply.

### 5.2 Provider 2: BYOK / Custom Endpoint
- Supports user-configured:
  - Preset/mode: OpenAI-compatible (`/v1/chat/completions` or Responses), Gemini API, OpenRouter, or local Ollama (`http://localhost:11434/v1`).
  - Custom Base URL, Model ID, and API Key (stored in `flutter_secure_storage`; optional/empty for local Ollama).

### 5.3 Background Memory Summarization & Compression
- **No per-turn memory mutation.**
- **Trigger Conditions (per student):**
  1. **Turn Count Trigger:** 15 to 20 user+student turns (default threshold: 16 turns = 32 messages or 16 teacher turns, configurable constant) accumulated after `student_memories.last_summarized_message_id`, OR
  2. **Idle Trigger:** Conversation has been idle for a configured duration (default: 15 minutes) with at least 4 unsummarized messages since `last_summarized_message_id`.
- **Execution:**
  - Runs asynchronously in the background without blocking chat UI.
  - Sends current `memory_text` + unsummarized messages to `LlmProvider.summarizeMemory(...)` requesting a concise, factual, user-readable bullet list (`- ...`) strictly within **15 lines max**, with zero numeric stats or hidden attributes.
  - Sanitizes output to `<= 15` non-empty bullet lines and saves via `DriftRepository.upsertStudentMemory(...)` along with the latest summarized message ID.

---

## 6. Modular Sync & Supabase Specification (Phase 4)

### 6.1 `SyncAdapter` Interface

```dart
abstract interface class SyncAdapter {
  String get backendId; // 'none' | 'supabase' | 'gdrive'
  Future<bool> isAuthenticated();
  Future<SyncPushResult> pushOutbox(List<SyncOutboxEntry> entries);
  Future<SyncDeltaBatch> pullDelta({String? cursor});
}
```

### 6.2 `SupabaseSyncAdapter` & RLS (`supabase/schema.sql`)
- Every synced table in Supabase includes `user_id UUID NOT NULL DEFAULT auth.uid()`.
- Row Level Security (`ENABLE ROW LEVEL SECURITY`) is enforced on all four synced tables (`students`, `messages`, `student_memories`, `teacher_profile`) with policies restricting `SELECT`, `INSERT`, `UPDATE`, `DELETE` exclusively to `auth.uid() = user_id`.
- `SupabaseSyncAdapter` uses Supabase Auth and upserts/pulls only rows owned by the signed-in user.

---

## 7. Phased Delivery Plan & Acceptance Criteria

| Phase | Scope | Acceptance Criteria |
| :--- | :--- | :--- |
| **Phase 1** | Flutter project init (`C:\DK\PeachTalk`), folder skeleton, Drift schema (5 tables), DAOs, `DriftRepository` with Transactional Outbox, 7 seed students + teacher profile, unit tests. | `dart run build_runner build` succeeds; `flutter analyze` clean; unit tests pass for CRUD, soft-delete, outbox atomicity, unread count, and seed idempotency. |
| **Phase 2** | Pink/white MomoTalk UI: student list (unread badges, status), chat room (0.7–1.5s bubble sequencer, typing indicator, blue choices + free text), student profile & 15-line memory editor, teacher profile & introduction editor, `MockLlmProvider`. | End-to-end interactive flow works purely offline via `DriftRepository` + `MockLlmProvider`; widget & sequencer unit tests pass. |
| **Phase 3** | `LlmProvider` implementations (`ChatGptOAuthProvider`, `ByokLlmProvider`), `flutter_secure_storage`, settings UI, `PromptAssembler`, background `MemorySummarizer` (15–20 turns / idle). | Secrets stay strictly in secure storage; structured JSON + fallback parsing tested; summarizer respects trigger thresholds and 15-line cap; no hidden stats. |
| **Phase 4** | `SyncAdapter`, `SyncEngine` (Push Outbox -> Pull Delta LWW merge without echo), `NoopSyncAdapter`, `SupabaseSyncAdapter`, `supabase/schema.sql` (RLS), `--dart-define=SYNC_BACKEND` switch. | App builds and runs cleanly with `SYNC_BACKEND=none`; outbox push + delta merge + anti-echo verified by unit tests; SQL schema & RLS reviewed. |
| **Phase 5** | Windows vertical sidebar window sizing & tray options, Android local notification/background proactive trigger (`선톡`), final polish & build verification. | Windows desktop vertical window geometry & proactive flow verified; Android build configuration verified; full analyze + test suite passes. |
