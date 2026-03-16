/**
 * MSAL (Microsoft Authentication Library) configuration for Entra ID.
 *
 * The client ID and tenant ID are injected at build time via Vite env vars
 * (VITE_ENTRA_CLIENT_ID and VITE_ENTRA_TENANT_ID).  For local dev without
 * Entra, leave them empty — the app will skip auth and show content directly.
 */

const clientId = (import.meta.env.VITE_ENTRA_CLIENT_ID || "").trim();
const tenantId = (import.meta.env.VITE_ENTRA_TENANT_ID || "").trim();

export const isAuthEnabled = Boolean(clientId);

export const msalConfig = {
  auth: {
    clientId,
    authority: tenantId
      ? `https://login.microsoftonline.com/${tenantId}`
      : "https://login.microsoftonline.com/common",
    redirectUri: window.location.origin + "/",
    postLogoutRedirectUri: window.location.origin + "/",
  },
  cache: {
    cacheLocation: "sessionStorage",
    storeAuthStateInCookie: false,
  },
};

/**
 * Scopes requested when acquiring access tokens for the backend API.
 * VITE_ENTRA_API_SCOPE must match the identifier_uris + scope value
 * defined in the Entra App Registration (e.g. api://procgen-web-xxx/access_as_user).
 */
const apiScope = (import.meta.env.VITE_ENTRA_API_SCOPE || "").trim();
export const apiScopes = apiScope ? [apiScope] : [];

/**
 * Admin group ID — when set, users who belong to this Entra security group
 * are treated as admins even without an app role assignment (Option C: dual check).
 */
export const adminGroupId = (import.meta.env.VITE_ADMIN_GROUP_ID || "").trim() || null;

/** Login request (used by loginRedirect / loginPopup). */
export const loginRequest = {
  scopes: apiScopes,
};
