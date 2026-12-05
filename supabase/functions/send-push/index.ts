type ServiceAccount = {
  project_id: string;
  client_email: string;
  private_key: string;
};

type PushRequest =
  | { action: "message"; studentId: string; title: string; body: string }
  | { action: "read"; studentId: string };

type PushToken = { id: string; token: string };

let cachedAccessToken: { value: string; expiresAt: number } | null = null;

const jsonHeaders = { "content-type": "application/json" };

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: jsonHeaders });
}

function base64Url(input: string | Uint8Array): string {
  const bytes = typeof input === "string" ? new TextEncoder().encode(input) : input;
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function parseRequest(value: unknown): PushRequest | null {
  if (!value || typeof value !== "object") return null;
  const body = value as Record<string, unknown>;
  if (typeof body.studentId !== "string" || !body.studentId.trim()) return null;
  if (body.action === "read") return { action: "read", studentId: body.studentId };
  if (
    body.action === "message" &&
    typeof body.title === "string" &&
    typeof body.body === "string"
  ) {
    return {
      action: "message",
      studentId: body.studentId,
      title: body.title,
      body: body.body,
    };
  }
  return null;
}

async function importPrivateKey(pem: string): Promise<CryptoKey> {
  const der = Uint8Array.from(
    atob(pem.replace(/-----BEGIN PRIVATE KEY-----|-----END PRIVATE KEY-----|\s/g, "")),
    (character) => character.charCodeAt(0),
  );
  return await crypto.subtle.importKey(
    "pkcs8",
    der,
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["sign"],
  );
}

async function getAccessToken(account: ServiceAccount): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  if (cachedAccessToken && cachedAccessToken.expiresAt > now + 60) {
    return cachedAccessToken.value;
  }

  const header = base64Url(JSON.stringify({ alg: "RS256", typ: "JWT" }));
  const claims = base64Url(JSON.stringify({
    iss: account.client_email,
    scope: "https://www.googleapis.com/auth/firebase.messaging",
    aud: "https://oauth2.googleapis.com/token",
    iat: now,
    exp: now + 3600,
  }));
  const unsigned = `${header}.${claims}`;
  const key = await importPrivateKey(account.private_key);
  const signature = await crypto.subtle.sign(
    "RSASSA-PKCS1-v1_5",
    key,
    new TextEncoder().encode(unsigned),
  );
  const assertion = `${unsigned}.${base64Url(new Uint8Array(signature))}`;
  const response = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion,
    }),
  });
  if (!response.ok) throw new Error(`OAuth token exchange failed (${response.status})`);

  const result = await response.json() as {
    access_token?: string;
    expires_in?: number;
  };
  if (!result.access_token) throw new Error("OAuth response did not include an access token");
  cachedAccessToken = {
    value: result.access_token,
    expiresAt: now + (result.expires_in ?? 3600),
  };
  return result.access_token;
}

function isUnregistered(status: number, body: unknown): boolean {
  if (status === 404) return true;
  return JSON.stringify(body).includes("UNREGISTERED");
}

Deno.serve(async (request) => {
  if (request.method !== "POST") return json({ error: "Method not allowed" }, 405);

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const authorization = request.headers.get("authorization");
  const serviceAccountJson = Deno.env.get("FIREBASE_SERVICE_ACCOUNT_JSON");
  if (!supabaseUrl || !anonKey || !serviceAccountJson) {
    return json({ error: "Server is not configured" }, 500);
  }
  if (!authorization) return json({ error: "Unauthorized" }, 401);

  const authHeaders = { authorization, apikey: anonKey };
  const userResponse = await fetch(`${supabaseUrl}/auth/v1/user`, { headers: authHeaders });
  if (!userResponse.ok) return json({ error: "Unauthorized" }, 401);
  const user = await userResponse.json() as { id?: string };
  if (!user.id) return json({ error: "Unauthorized" }, 401);

  let payload: PushRequest | null = null;
  try {
    payload = parseRequest(await request.json());
  } catch {
    // Handled as an invalid request below.
  }
  if (!payload) return json({ error: "Invalid request body" }, 400);
  const push = payload;

  const tokenUrl = new URL(`${supabaseUrl}/rest/v1/device_push_tokens`);
  tokenUrl.searchParams.set("select", "id,token");
  tokenUrl.searchParams.set("user_id", `eq.${user.id}`);
  tokenUrl.searchParams.set("platform", "eq.android");
  const tokensResponse = await fetch(tokenUrl, { headers: authHeaders });
  if (!tokensResponse.ok) return json({ error: "Failed to fetch push tokens" }, 502);
  const tokens = await tokensResponse.json() as PushToken[];

  let account: ServiceAccount;
  try {
    account = JSON.parse(serviceAccountJson) as ServiceAccount;
    if (!account.project_id || !account.client_email || !account.private_key) throw new Error();
  } catch {
    return json({ error: "Invalid Firebase service account configuration" }, 500);
  }

  let accessToken: string;
  try {
    accessToken = await getAccessToken(account);
  } catch {
    return json({ error: "Failed to authorize with Firebase" }, 502);
  }

  let sent = 0;
  let failed = 0;
  await Promise.all(tokens.map(async (row) => {
    const data = push.action === "message"
      ? {
        type: "message",
        studentId: push.studentId,
        title: push.title,
        body: push.body,
      }
      : { type: "read", studentId: push.studentId };
    try {
      const response = await fetch(
        `https://fcm.googleapis.com/v1/projects/${account.project_id}/messages:send`,
        {
          method: "POST",
          headers: {
            authorization: `Bearer ${accessToken}`,
            "content-type": "application/json",
          },
          body: JSON.stringify({
            message: { token: row.token, android: { priority: "HIGH" }, data },
          }),
        },
      );
      if (response.ok) {
        sent++;
        return;
      }

      failed++;
      const errorBody = await response.json().catch(() => null);
      if (isUnregistered(response.status, errorBody)) {
        const deleteUrl = new URL(`${supabaseUrl}/rest/v1/device_push_tokens`);
        deleteUrl.searchParams.set("id", `eq.${row.id}`);
        await fetch(deleteUrl, { method: "DELETE", headers: authHeaders });
      }
    } catch {
      failed++;
    }
  }));

  return json({ ok: true, sent, failed });
});
