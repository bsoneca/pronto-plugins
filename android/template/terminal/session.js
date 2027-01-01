/**
 * The session omnishell keeps in localStorage ("pronto-token"), as {token, id, guest}, or null when there is none. A guest's claims say
 * `guest: true` or `acr: "0"`, by the auth service that made it. One that cannot be read throws.
 */
export function session() {
  const token = JSON.parse(localStorage.getItem("pronto-token") || "null")?.token;
  if (!token) return null;
  const claims = JSON.parse(globalThis.atob(token.split(".")[1].replace(/-/g, "+").replace(/_/g, "/")));
  return { token, id: claims.sub, guest: claims.guest === true || claims.acr === "0" };
}
