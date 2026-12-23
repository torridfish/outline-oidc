// Runs inside the disposable proxy. The Outline callbacks, sessions, database
// and all API calls are real. Only the two external providers are stubbed.
const assert = require("node:assert/strict");
const fs = require("node:fs");
const outline = "http://outline:3000";
const proxy = "http://127.0.0.1:9000";
const owner = "owner@example.com";
const address = "reader@example.com";
const fileOnly = "file-only@example.com";

async function request(url, options = {}, status = 200) {
  const res = await fetch(url, { ...options, redirect: "manual", signal: AbortSignal.timeout(15000) });
  assert.equal(res.status, status, new URL(url).pathname + " returned " + res.status);
  return res;
}
function redirect(res) {
  return new URL(res.headers.get("location"), outline);
}
function cookie(res, name) {
  const entry = res.headers.getSetCookie().find(value => value.startsWith(name + "="));
  assert.ok(entry, "Expected cookie " + name);
  return entry.split(";")[0];
}

async function begin(email, { provider = "google", sub = email, verified = true, status = 302 } = {}) {
  const start = await request(outline + "/auth/oidc", {}, 302);
  const location = redirect(start);
  const choice = await request(proxy + location.pathname + location.search);
  const link = (await choice.text()).match(new RegExp('href="(/oidc-proxy/start/' + provider + '[^"]+)"'));
  const upstream = redirect(await request(proxy + link[1], {}, 302));
  const callback = new URL(upstream.searchParams.get("redirect_uri"));
  const params = new URLSearchParams({
    state: upstream.searchParams.get("state"),
    code: [email, sub, verified ? "yes" : "no"].join("|"),
  });
  const result = await request(proxy + callback.pathname + "?" + params, {}, status);
  if (status === 302) return { url: redirect(result), csrf: cookie(start, "oauth_csrf") };
}

async function login(email, options) {
  const { url, csrf } = await begin(email, options);
  const result = await request(outline + url.pathname + url.search, { headers: { Cookie: csrf } }, 302);
  return decodeURIComponent(cookie(result, "accessToken").slice("accessToken=".length));
}

async function api(token, method, body = {}, status = 200) {
  const res = await request(outline + "/api/" + method, {
    method: "POST",
    headers: { Authorization: "Bearer " + token, "Content-Type": "application/json" },
    body: JSON.stringify(body),
  }, status);
  return (await res.json()).data;
}
async function invite(admin, email, role = "member", status = 200) {
  const data = await api(admin, "users.invite", {
    invites: [{ email, role, name: "Tester" }], suppressEmail: true,
  }, status);
  if (data) return data.users[0].id;
}
async function tokens(flow, status = 200) {
  const body = flow.url
    ? { grant_type: "authorization_code", code: flow.url.searchParams.get("code") }
    : { grant_type: "refresh_token", refresh_token: flow.refresh_token };
  const res = await request(proxy + "/token", { method: "POST", body: new URLSearchParams(body) }, status);
  return res.json();
}
async function userinfo(token, status = 200) {
  const headers = { Authorization: "Bearer " + token.access_token };
  return (await request(proxy + "/userinfo", { headers }, status)).json();
}
async function revoked(token) {
  await userinfo(token, 401);
  await tokens(token, 400);
}

async function main() {
  if (process.argv[2] === "bootstrap") {
    await begin(address, { status: 403 });
    const session = await login(owner);
    assert.equal((await api(session, "auth.info")).user.role, "admin");
    // File-era tokens are issued to the nearest second. Ensure the owner
    // exists before issuing the credential used to test migration.
    await new Promise(resolve => setTimeout(resolve, 1000));
    const legacy = [await tokens(await begin(owner)), await tokens(await begin(fileOnly))];
    process.stdout.write(JSON.stringify(legacy));
    return;
  }

  const [existing, stale] = JSON.parse(fs.readFileSync("/tests/legacy.json"));
  if (process.argv[2] === "unavailable") {
    await request(proxy + "/health", {}, 503);
    await begin(fileOnly, { status: 503 });
    await tokens(existing, 503);
    await userinfo(existing, 503);
    console.log("PASS unavailable lookup fails closed even for a file entry");
    return;
  }

  const admin = await login(owner);
  assert.equal((await api(admin, "auth.info")).team.preferences.membersCanInvite, false);
  assert.equal((await userinfo(await tokens(existing))).email_verified, true);
  await revoked(stale);
  await begin(fileOnly, { status: 403 });
  await begin(address, { status: 403 });
  console.log("PASS existing member retained, file-only and unknown addresses rejected");

  const pending = await invite(admin, address.toUpperCase());
  await begin(address, { verified: false, status: 403 });
  await begin(address, { sub: owner, status: 403 });
  const code = await begin(address);
  const before = await tokens(await begin(address));
  assert.equal((await userinfo(before)).email, address);
  await api(admin, "users.delete", { id: pending });
  await tokens(code, 400);
  await revoked(before);
  await begin(address, { status: 403 });
  console.log("PASS provider identity checks and revocation during login");

  const id = await invite(admin, address);
  assert.notEqual(id, pending);
  const member = await login(address);
  assert.equal((await api(member, "auth.info")).user.id, id);
  assert.ok((await api(member, "documents.list")).length > 0);
  await invite(member, "other@example.com", "member", 403);
  await revoked(before);
  const current = await tokens(await begin(address));
  await api(admin, "users.suspend", { id });
  await begin(address, { status: 403 });
  await api(member, "auth.info", {}, 403);
  await revoked(current);
  await api(admin, "users.activate", { id });
  const resumed = await login(address);
  await api(admin, "users.delete", { id });
  await api(resumed, "auth.info", {}, 401);
  await begin(address, { status: 403 });
  await revoked(current);
  console.log("PASS reading, admin-only invites, suspension, reactivation and deletion");

  const viewerId = await invite(admin, fileOnly, "viewer");
  await begin(fileOnly, { provider: "github", verified: false, status: 400 });
  const viewer = await login(fileOnly, { provider: "github" });
  assert.equal((await api(viewer, "auth.info")).user.role, "viewer");
  await login(fileOnly);
  await revoked(stale);
  await api(admin, "users.delete", { id: viewerId });
  await begin(fileOnly, { provider: "github", status: 403 });
  console.log("PASS GitHub primary verified email, viewer permissions and legacy revocation");
}

main().catch(err => { console.error(err); process.exitCode = 1; });
