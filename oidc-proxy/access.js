const fs = require("node:fs/promises");
const { Pool } = require("pg");

function createAccessCheck(env) {
  const mode = env.OIDC_ACCESS_MODE ?? "file";
  if (mode === "file") {
    if (env.OIDC_LOOKUP_PASSWORD) throw new Error("Set OIDC_ACCESS_MODE=outline for the membership reader");
    const path = env.ALLOWED_EMAILS_PATH || "/data/allowed-emails.txt";
    return async ({ email }) => {
      const entries = (await fs.readFile(path, "utf8")).toLowerCase().split("\n");
      const address = email.trim().toLowerCase();
      if (!address || address.startsWith("#")) return null;
      return entries.some(line => line.trim() === address) ? {} : null;
    };
  }
  if (mode !== "outline") throw new Error("OIDC_ACCESS_MODE must be file or outline");
  if (!env.OIDC_LOOKUP_PASSWORD) throw new Error("Missing OIDC_LOOKUP_PASSWORD. Run enable-invites.sh");

  const pool = new Pool({
    host: "postgres",
    database: "outline",
    user: "outline_oidc_reader",
    password: env.OIDC_LOOKUP_PASSWORD,
    max: 4,
    connectionTimeoutMillis: 3000,
    statement_timeout: 3000,
    query_timeout: 5000,
  });
  pool.on("error", err => console.error("Idle membership connection failed:", err.code));

  return async ({ email, sub, memberId, typ, iat }) => {
    const { rows } = await pool.query("SELECT * FROM oidc_access.lookup($1, $2)", [email, sub]);
    if (rows.length !== 1 || !rows[0].member_id) return null;
    const member = rows[0];
    // An invitation recreated for the same address is a different account.
    // Tokens from the old file-based deployment have no memberId. Accept them
    // only for a linked identity whose account predates the token.
    if (memberId && member.member_id !== memberId) return null;
    if (typ && !memberId && !(member.linked && member.created_at <= iat * 1000)) return null;
    return { memberId: member.member_id };
  };
}

module.exports = { createAccessCheck };
