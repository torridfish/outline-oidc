// Loaded only by the isolated test proxy. Use the fake code as the profile.
const localFetch = global.fetch;
global.fetch = async (url, options) => {
  if (!String(url).startsWith("https:")) return localFetch(url, options);
  if (url === "https://oauth2.googleapis.com/token" || url === "https://github.com/login/oauth/access_token") {
    return Response.json({ access_token: options.body.get("code") });
  }
  const [email, sub, verified] = options.headers.Authorization.slice(7).split("|");
  switch (url) {
    case "https://openidconnect.googleapis.com/v1/userinfo":
      return Response.json({ email, sub, name: "Tester", email_verified: verified === "yes" });
    case "https://api.github.com/user":
      return Response.json({ id: sub, login: "tester", email });
    case "https://api.github.com/user/emails":
      return Response.json([{ email, primary: true, verified: verified === "yes" }]);
    default:
      throw new Error("Unexpected external request");
  }
};
