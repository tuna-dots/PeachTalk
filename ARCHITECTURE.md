# PeachTalk Architecture (`ARCHITECTURE.md`)

## 1. Overview

**PeachTalk** is a standalone, cross-platform AI messenger application targeting **Windows Desktop (`.exe`)** and **Android (`.apk`)** from a single Flutter codebase.

The architecture is built around four strict invariants:

1. **100% Local-First (Drift = Single Source of Truth):** UI widgets and Riverpod providers never access remote backends directly. All reads and writes pass exclusively through `DriftRepository`.
2. **Modular Sidecar Synchronization:** Synchronization is isolated behind a `SyncAdapter` interface and driven by a Transactional Outbox (`sync_outbox`). Disabling or stripping the sync module leaves the application 100% functional offline.
3. **User-Funded, Pluggable AI (`LlmProvider`):** All LLM calls are abstracted behind `LlmProvider` with credentials stored exclusively on-device in `flutter_secure_storage`.
4. **Transparent Plain-Text Memory:** No hidden stats, affinity scores, or opaque state machines exist. Per-student memory is stored as a user-editable plain-text bullet list (`student_memories`, max 15 lines).

---

## 2. High-Level System Architecture

```mermaid
flowchart TB
    subgraph UI["Presentation Layer (lib/features/)"]
        SList["Student List Screen"]
        Chat["Chat Room Screen"]
        Profile["Student Profile & Memory Modal"]
        Settings["AI / Sync Settings Screen"]
    end

    subgraph State["State Layer (Riverpod Providers)"]
        Providers["Feature Controllers & StreamProviders"]
    end

    subgraph DomainLocal["Local Source of Truth (lib/data/local/)"]
        Repo["DriftRepository"]
        DAOs["Drift DAOs"]
        DB[("SQLite via Drift\nstudents, messages,\nstudent_memories,\nteacher_profile, sync_outbox")]
    end

    subgraph Secure["Device Secret Storage"]
        SecStore[("flutter_secure_storage\nOAuth Tokens, ext_agent_host_id, API Keys")]
    end

    subgraph LLM["AI Layer (lib/data/llm/)"]
        LlmIface["LlmProvider Interface"]
        PromptAsm["PromptAssembler & MemorySummarizer"]
        ChatGptOAuth["ChatGptOAuthProvider\n(OAuth 2.0 + PKCE + Responses API)"]
        Byok["ByokLlmProvider\n(OpenAI/Gemini/OpenRouter/Ollama)"]
        MockLlm["MockLlmProvider"]
    end

    subgraph SyncSidecar["Modular Sync Sidecar (lib/data/sync/)"]
        SyncEngine["SyncEngine\n(Outbox Push + Delta Pull)"]
        SyncIface["SyncAdapter Interface"]
        SupaAdapter["SupabaseSyncAdapter\n(Auth + auth.uid() RLS)"]
        GDriveAdapter["GoogleDriveSyncAdapter\n(Future: appDataFolder)"]
        NoopAdapter["NoopSyncAdapter\n(SYNC_BACKEND=none)"]
    end

    UI --> Providers
    Providers --> Repo
    Providers --> PromptAsm
    Providers --> SyncEngine

    Repo --> DAOs
    DAOs --> DB

    PromptAsm --> Repo
    PromptAsm --> LlmIface
    LlmIface --> ChatGptOAuth
    LlmIface --> Byok
    LlmIface --> MockLlm
    ChatGptOAuth --> SecStore
    Byok --> SecStore

    SyncEngine --> Repo
    SyncEngine --> SyncIface
    SyncIface --> SupaAdapter
    SyncIface --> GDriveAdapter
    SyncIface --> NoopAdapter
```

---

## 3. Dependency & Layer Boundary Rules

Violations of these import boundaries are architectural defects and must be rejected during review:

| Layer | Directory | Allowed Dependencies | Forbidden Dependencies |
| :--- | :--- | :--- | :--- |
| Core | `lib/core/` | Dart/Flutter SDK, utility packages (`uuid`, `clock`, etc.) | `features/`, `data/local/`, `data/sync/`, `data/llm/` |
| Local Data | `lib/data/local/` | `core/`, `drift`, `sqlite3`, `path_provider` | `features/`, `data/sync/`, `data/llm/`, any HTTP/Supabase SDK |
| Sync Sidecar | `lib/data/sync/` | `core/`, `data/local/` (via `DriftRepository` / sync DAO), backend SDK gated by build flag | `features/`, `data/llm/`, `flutter_secure_storage` (for LLM secrets) |
| LLM Layer | `lib/data/llm/` | `core/`, `data/local/` (read/write via `DriftRepository`), `flutter_secure_storage`, HTTP client | `features/`, `data/sync/`, Supabase SDK |
| Presentation | `lib/features/` | `core/`, Riverpod providers, `data/local/` models/repository (via providers), orchestration services | Direct HTTP calls, Supabase/Drive SDK imports, raw SQLite queries |

---

## 4. Target Directory Layout

```text
C:\DK\PeachTalk\
├── ARCHITECTURE.md
├── SPEC.md
├── pubspec.yaml
├── analysis_options.yaml
├── assets/
│   └── avatars/                  # Bundled placeholder SD student avatars
├── supabase/                     # Phase 4: PostgreSQL schema & RLS policies
│   └── schema.sql
├── lib/
│   ├── main.dart
│   ├── app.dart
│   ├── core/
│   │   ├── config/               # Build flags (--dart-define=SYNC_BACKEND=...)
│   │   ├── constants/            # Limits (max memory lines, context window, delays)
│   │   ├── theme/                # Pink/White MomoTalk-inspired ThemeData
│   │   └── utils/                # UUID v4 generator, UTC clock helpers
│   ├── data/
│   │   ├── local/
│   │   │   ├── app_database.dart # DriftDatabase definition & schema migrations
│   │   │   ├── connection/       # Platform SQLite opener (native + in-memory test)
│   │   │   ├── tables/           # Drift table definitions (5 core tables)
│   │   │   ├── daos/             # Domain DAOs & SyncOutboxDao
│   │   │   ├── models/           # Domain DTOs / enums (MessageSender, OutboxOp)
│   │   │   ├── seed/             # Idempotent seed loader (7 students + Teacher)
│   │   │   └── drift_repository.dart
│   │   ├── llm/
│   │   │   ├── llm_provider.dart
│   │   │   ├── llm_models.dart
│   │   │   ├── prompt_assembler.dart
│   │   │   ├── memory_summarizer.dart
│   │   │   ├── providers/
│   │   │   │   ├── mock_llm_provider.dart
│   │   │   │   ├── chatgpt_oauth_provider.dart
│   │   │   │   └── byok_llm_provider.dart
│   │   │   └── secure_credential_store.dart
│   │   └── sync/
│   │       ├── sync_adapter.dart
│   │       ├── sync_engine.dart
│   │       ├── sync_models.dart
│   │       └── adapters/
│   │           ├── noop_sync_adapter.dart
│   │           ├── supabase_sync_adapter.dart
│   │           └── gdrive_sync_adapter_stub.dart
│   └── features/
│       ├── students/             # Student list, unread badges, profile & memory editor
│       ├── chat/                 # Chat room, bubble sequencer, choice buttons, input bar
│       ├── proactive/            # Proactive message scheduler & notification bridge
│       └── settings/             # LLM provider config, sync status/toggle, desktop prefs
└── test/
    ├── data/
    │   ├── local/                # Drift schema, outbox atomicity, seed, DAO tests
    │   ├── llm/                  # Prompt assembler, JSON parser, summarizer tests
    │   └── sync/                 # SyncEngine push/pull merge & anti-echo tests
    └── features/                 # Widget & controller tests
```

---

## 5. Data Ownership & Synchronization Architecture

### 5.1 Entity Identity, Time, and Deletion Rules

- **Primary Keys:** Client-generated **UUID v4** strings for all domain entities (`students.id`, `messages.id`, `teacher_profile.id`, and `student_memories.student_id` referencing `students.id`).
- **Timestamps:** All timestamps are **UTC** (`DateTime.utc`).
  - Stored in Drift using UTC epoch/ISO representation and serialized as RFC 3339 / ISO-8601 UTC (`...Z`) in `sync_outbox.payload_json` and remote payloads.
  - Mapped to `TIMESTAMPTZ` in PostgreSQL (Supabase).
- **Soft Delete:** Synced domain entities with `is_deleted` (`students`, `messages`) are never physically deleted on user action. Deletion sets `is_deleted = true`, updates `updated_at = utcNow`, and writes an outbox record (`op = 'delete'`).

### 5.2 Transactional Outbox Pattern

Every local domain mutation executes inside a single SQLite transaction:

```text
BEGIN TRANSACTION
  1. Mutate domain table (students / messages / student_memories / teacher_profile)
  2. INSERT INTO sync_outbox (entity, entity_id, op, payload_json, created_at)
COMMIT
```

- If either step fails, both roll back atomically.
- Remote changes pulled by `SyncEngine` are applied via a dedicated internal method (`DriftRepository.applyRemoteBatch(...)`) that writes to domain tables **without** inserting into `sync_outbox`, preventing sync echo loops.

### 5.3 Conflict Resolution (Pull Delta Merge)

- Pull uses a monotonic server cursor (`updated_at` + tie-breaker ID or server sequence cursor depending on adapter).
- Row merge policy: **Last-Write-Wins (LWW)** based on UTC `updated_at`.
  - If local row does not exist: insert remote row.
  - If `remote.updated_at > local.updated_at`: overwrite local row.
  - If `remote.updated_at <= local.updated_at`: retain local row (local unsynced change will win on next push).

### 5.4 Build-Time Sync Backend Selection

Selected via `--dart-define=SYNC_BACKEND=<value>`:

- `none` (default): Wires `NoopSyncAdapter`. No Supabase configuration or runtime initialization occurs.
- `supabase`: Wires `SupabaseSyncAdapter` using `SUPABASE_URL` and `SUPABASE_ANON_KEY` (provided via `--dart-define` or user config).
- `gdrive`: Reserved slot for community `GoogleDriveSyncAdapter` (`appDataFolder`).

Compile-time conditional factory/imports ensure Supabase-specific setup is isolated to `lib/data/sync/adapters/supabase_sync_adapter.dart` and excluded when unused.

---

## 6. AI & Security Architecture

### 6.1 Secret Isolation

- Stored **only** in `flutter_secure_storage`:
  - `chatgpt_ext_agent_host_id` (persistent UUID/identifier for dynamic client registration)
  - `chatgpt_client_id`
  - `chatgpt_access_token`
  - `chatgpt_refresh_token`
  - `chatgpt_token_expires_at`
  - `byok_api_key`
- **Hard Rule:** None of the above keys may ever be stored in SQLite tables, serialized into `sync_outbox`, logged to console, or transmitted to Supabase/Google Drive.

### 6.2 `LlmProvider` Contract

```dart
abstract interface class LlmProvider {
  String get id;
  String get displayName;

  /// Checks whether valid credentials / endpoint config exist locally.
  Future<bool> isConfigured();

  /// Generates a structured student reply (bubble array + optional 2 choices).
  Future<LlmReplyResult> generateReply(LlmPromptPayload payload);

  /// Generates a compressed plain-text bullet memory (<= 15 lines).
  Future<String> summarizeMemory(MemorySummaryRequest request);
}
```

### 6.3 Prompt Construction Pipeline

`PromptAssembler` builds every turn strictly from four local Drift sources:

1. `students.system_prompt` + `students.typing_style` + strict JSON output schema instruction.
2. `teacher_profile.display_name` + `teacher_profile.shared_notes` (3–5 lines shared context).
3. `student_memories.memory_text` (plain-text bullet list, <= 15 lines).
4. Recent `20–30` non-deleted messages for the active `student_id`, ordered chronologically by `created_at`.

No hidden numeric affinity, mood counters, or opaque state flags are ever generated, persisted, or injected into prompts.

---

## 7. Platform Architecture

### 7.1 Windows Desktop (`.exe`)

- Default window geometry: vertical sidebar proportions (e.g., `420 x 820`, resizable with minimum width `360` and minimum height `640`).
- Optional system tray integration and background proactive message timer (Phase 5).
- Local SQLite database stored under application support directory (`path_provider`).
- OAuth loopback callback binds strictly to `127.0.0.1` on an ephemeral local port during sign-in and shuts down immediately after token exchange.

### 7.2 Android (`.apk`)

- Responsive portrait-first layout sharing all `lib/features/` screens with Windows.
- OAuth redirect via custom URI scheme / loopback callback supported by Android browser tab.
- Proactive message scheduling via Android local notifications / WorkManager-compatible extension points (Phase 5).

---

## 8. Orchestration & Verification Workflow

- **Antigravity (Architect & Orchestrator):** Owns `ARCHITECTURE.md`, `SPEC.md`, phase scoping, interface definitions, diff review, and gate verification.
- **Codex (Implementation Sub-Agent):** Implements scoped, phase-bounded tasks in `C:\DK\PeachTalk`.
- **Mandatory Phase Gate Checks:**
  1. Diff review against architectural boundaries and scope control (no unrequested stats/features, no direct network calls from UI/Riverpod).
  2. `dart run build_runner build --delete-conflicting-outputs` (when code-gen artifacts change).
  3. `flutter analyze` with zero errors/warnings.
  4. `flutter test` with all unit/widget tests passing.
