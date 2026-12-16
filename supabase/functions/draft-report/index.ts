// Drafts production-access answers from check-ins, feedback, and the change log.
// Names and emails are stripped before anything is sent to Gemini.
// GEMINI_API_KEY is a function secret. It is not in the static site.

import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";

const MODEL = "gemini-2.5-flash";

function corsHeaders(req: Request): Record<string, string> {
  const origin = req.headers.get("origin") || "";
  const allowed = origin === "https://apps.dirtysouthagency.com" ||
    origin.startsWith("http://localhost:") ||
    origin.startsWith("http://127.0.0.1:");
  return {
    "Access-Control-Allow-Origin": allowed ? origin : "https://apps.dirtysouthagency.com",
    "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    Vary: "Origin",
    "Content-Type": "application/json",
  };
}

function stripPersonal(value: string): string {
  return value
    .replace(/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/gi, "[removed]")
    .replace(/\b\d{3}[-.\s]?\d{3}[-.\s]?\d{4}\b/g, "[removed]");
}

function templateFrom(facts: Record<string, unknown>) {
  const feedback = Array.isArray(facts.feedback)
    ? facts.feedback.map((item) => {
      const row = item as Record<string, unknown>;
      return `${row.kind || "note"}: ${row.body || ""}`;
    }).join(" ")
    : "";
  const changes = Array.isArray(facts.changes) ? facts.changes.join(" ") : "";
  return {
    closed_test:
      `Recruiting: [fill in]. Testers assigned in App Lab Groups: ${facts.tester_count ?? 0}. Testers with a check-in on every recorded day: ${facts.testers_with_all_days ?? 0} (estimate; confirm in Play Console). Verified days: ${facts.verified_days ?? 0}. Self-reported days: ${facts.self_reported_days ?? 0}. Feedback summary: ${feedback || "[fill in]"}.`,
    app: "Target audience: [fill in]. What the app is for: [fill in]. Estimated installs in the first year: [fill in].",
    readiness: `Changes from the test: ${changes || "[fill in]"}. Why it is ready: [fill in].`,
    source: "template",
    notice: "Draft: check every fact before you submit.",
  };
}

async function geminiDraft(facts: Record<string, unknown>, apiKey: string) {
  const prompt = [
    "Draft three short answers for a Google Play production-access form.",
    "Use only the JSON facts below. Do not invent tester counts, feedback, names, or changes.",
    "If a fact is missing, write [fill in]. Do not include names, emails, or account ids.",
    "Return JSON with keys closed_test, app, and readiness.",
    "closed_test covers how testers were recruited, whether they used the app, and a summary of feedback.",
    "app covers target audience, the value of the app, and estimated first-year installs. Those last facts are not in the JSON, so leave [fill in] for them.",
    "readiness covers changes made from the test and why the app is ready. Leave [fill in] where the JSON has no change log.",
    stripPersonal(JSON.stringify(facts)),
  ].join("\n");

  const response = await fetch(
    `https://generativelanguage.googleapis.com/v1beta/models/${MODEL}:generateContent`,
    {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        "x-goog-api-key": apiKey,
      },
      body: JSON.stringify({
        contents: [{ role: "user", parts: [{ text: prompt }] }],
        generationConfig: { temperature: 0.2, responseMimeType: "application/json" },
      }),
    },
  );
  if (!response.ok) {
    throw new Error("gemini_failed");
  }
  const body = await response.json();
  const text = (body.candidates?.[0]?.content?.parts || [])
    .map((part: { text?: string }) => part.text || "")
    .join("");
  const parsed = JSON.parse(text);
  return {
    closed_test: stripPersonal(String(parsed.closed_test || "[fill in]")).slice(0, 4000),
    app: stripPersonal(String(parsed.app || "[fill in]")).slice(0, 4000),
    readiness: stripPersonal(String(parsed.readiness || "[fill in]")).slice(0, 4000),
    source: "gemini",
    notice: "Draft: check every fact before you submit.",
  };
}

Deno.serve(async (req) => {
  const headers = corsHeaders(req);
  if (req.method === "OPTIONS") return new Response("ok", { headers });
  if (req.method !== "POST") {
    return new Response(JSON.stringify({ error: "method_not_allowed" }), { status: 405, headers });
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL") || "";
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY") || "";
  const auth = req.headers.get("Authorization") || "";
  if (!supabaseUrl || !anonKey || !auth) {
    return new Response(JSON.stringify({ error: "sign_in_required" }), { status: 401, headers });
  }

  const supabase = createClient(supabaseUrl, anonKey, {
    global: { headers: { Authorization: auth } },
  });
  const user = await supabase.auth.getUser();
  if (user.error || !user.data.user) {
    return new Response(JSON.stringify({ error: "sign_in_required" }), { status: 401, headers });
  }

  let appId = "";
  try {
    const body = await req.json();
    appId = String(body.app_id || "");
  } catch (_err) {
    return new Response(JSON.stringify({ error: "app_id_required" }), { status: 400, headers });
  }

  const source = await supabase.rpc("report_source", { p_app_id: appId });
  if (source.error) {
    return new Response(JSON.stringify({ error: source.error.message }), { status: 400, headers });
  }
  const facts = source.data as Record<string, unknown>;
  if (!facts || facts.ready !== true) {
    return new Response(JSON.stringify({ error: "report_not_ready" }), { status: 400, headers });
  }

  let draft;
  const apiKey = Deno.env.get("GEMINI_API_KEY") || "";
  if (!apiKey) {
    draft = templateFrom(facts);
  } else {
    try {
      draft = await geminiDraft(facts, apiKey);
    } catch (_err) {
      draft = templateFrom(facts);
    }
  }

  const saved = await supabase.rpc("save_report_draft", { p_app_id: appId, p_draft: draft });
  if (saved.error) {
    return new Response(JSON.stringify({ error: saved.error.message, draft }), { status: 200, headers });
  }
  return new Response(JSON.stringify({ draft }), { status: 200, headers });
});
