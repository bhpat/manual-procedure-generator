import { useEffect, useMemo, useState, useCallback } from "react";
import {
  AuthenticatedTemplate,
  UnauthenticatedTemplate,
  useMsal,
} from "@azure/msal-react";
import { isAuthEnabled, apiScopes, adminGroupId } from "./authConfig";
import LoginPage from "./LoginPage";
import AdminPanel from "./AdminPanel";

const apiBase = (import.meta.env.VITE_API_BASE_URL || "").trim();

/**
 * Acquire a Bearer token and make an authenticated JSON request.
 * When auth is disabled (local dev), falls back to a plain fetch.
 */
async function getJson(path, msalInstance) {
  const headers = {};

  if (isAuthEnabled && msalInstance) {
    const accounts = msalInstance.getAllAccounts();
    if (accounts.length > 0) {
      try {
        const tokenResponse = await msalInstance.acquireTokenSilent({
          scopes: apiScopes,
          account: accounts[0],
        });
        headers["Authorization"] = `Bearer ${tokenResponse.accessToken}`;
      } catch {
        // Silent acquisition failed — will get a 401 which we handle below
      }
    }
  }

  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), 12000);
  let response;
  try {
    response = await fetch(`${apiBase}${path}`, {
      signal: controller.signal,
      headers,
    });
  } finally {
    clearTimeout(timeout);
  }
  if (!response.ok) {
    if (response.status === 401 && isAuthEnabled && msalInstance) {
      // Token expired or invalid — trigger re-login
      msalInstance.loginRedirect({ scopes: apiScopes }).catch(() => {});
      throw new Error("Session expired — redirecting to login");
    }
    if (response.status === 403) {
      throw new Error("You do not have access to this content");
    }
    throw new Error(`Request failed: ${response.status}`);
  }
  return response.json();
}

function ProductView({ msalInstance, isAdmin = false }) {
  const [products, setProducts] = useState([]);
  const [selectedProductId, setSelectedProductId] = useState("");
  const [steps, setSteps] = useState([]);
  const [loadingProducts, setLoadingProducts] = useState(true);
  const [loadingSteps, setLoadingSteps] = useState(false);
  const [error, setError] = useState("");
  const [indexingInfo, setIndexingInfo] = useState("");

  useEffect(() => {
    let ignore = false;
    async function loadProducts() {
      try {
        setLoadingProducts(true);
        setError("");
        const data = await getJson("/api/products", msalInstance);
        if (ignore) return;
        const items = data.products || [];
        setProducts(items);
        if (items.length > 0) {
          setSelectedProductId(items[0].id);
        }
      } catch (err) {
        if (!ignore) {
          setError("Failed to load products from API. Verify the backend is running and VITE_API_BASE_URL was set at build time.");
        }
      } finally {
        if (!ignore) {
          setLoadingProducts(false);
        }
      }
    }

    loadProducts();
    return () => {
      ignore = true;
    };
  }, []);

  useEffect(() => {
    if (!selectedProductId) {
      setSteps([]);
      return;
    }

    let ignore = false;
    async function loadSteps() {
      try {
        setLoadingSteps(true);
        setError("");
        setIndexingInfo("");
        const data = await getJson(`/api/products/${selectedProductId}/steps`, msalInstance);
        if (!ignore) {
          setSteps(data.steps || []);
        }
      } catch (err) {
        if (!ignore) {
          if (err.message && err.message.includes("404")) {
            // Check the product's processing status for a more specific message
            const product = products.find((p) => p.id === selectedProductId);
            const status = product?.processingStatus;
            if (status === "error" || status === "failed") {
              setError("This product failed during processing. Please re-upload the video or contact an admin.");
            } else {
              setIndexingInfo("This product is currently being indexed. Steps will appear once processing is complete.");
            }
          } else {
            setError(err.message || "Failed to load product steps.");
          }
          setSteps([]);
        }
      } finally {
        if (!ignore) {
          setLoadingSteps(false);
        }
      }
    }

    loadSteps();
    return () => {
      ignore = true;
    };
  }, [selectedProductId]);

  const selectedProduct = useMemo(
    () => products.find((item) => item.id === selectedProductId),
    [products, selectedProductId]
  );

  const statusLabel = (status) => {
    if (!status) return "";
    switch (status) {
      case "segmented":
        return "Ready";
      case "indexed":
        return "Indexed";
      case "indexing":
        return "Indexing";
      case "error":
        return "Error";
      default:
        return status;
    }
  };

  return (
    <div className="app-shell">
      <aside className="sidebar">
        <div className="sidebar-header">
          <h1 className="title">Procedure Generation</h1>
        </div>
        <p className="subtitle">Products</p>
        {loadingProducts ? (
          <p className="muted">Loading products...</p>
        ) : (
          <ul className="product-list">
            {products.map((product) => (
              <li key={product.id}>
                <button
                  className={`product-button ${
                    selectedProductId === product.id ? "active" : ""
                  }`}
                  onClick={() => setSelectedProductId(product.id)}
                >
                  {product.name}
                  {product.processingStatus && (
                    <span>{` (${statusLabel(product.processingStatus)})`}</span>
                  )}
                </button>
              </li>
            ))}
          </ul>
        )}
      </aside>

      <main className="content">
        <header className="content-header">
          <h2>{selectedProduct?.name || "Select a product"}</h2>
          {selectedProduct?.description && <p>{selectedProduct.description}</p>}
          {selectedProduct?.processingStatus && (
            <p>{`Status: ${statusLabel(selectedProduct.processingStatus)}`}</p>
          )}
        </header>

        {error && !indexingInfo && <div className="error">{error}</div>}
        {indexingInfo && <div className="info-banner">{indexingInfo}</div>}

        {loadingSteps ? (
          <p className="muted">Loading steps...</p>
        ) : (
          <section className="steps-grid">
            {steps.map((step) => {
              // Strip leading "Step N" from title to avoid duplication
              // (e.g. title="Step 1" would otherwise render as "Step 1: Step 1")
              const cleanTitle = (step.title || "")
                .replace(/^step\s*\d+\s*[:\-–—]?\s*/i, "")
                .trim();
              return (
                <article className="step-card" key={step.stepNumber}>
                  <div className="step-video">
                    <video controls preload="metadata" src={`${apiBase}${step.clipUrl}`} />
                  </div>
                  <div className="step-text">
                    <h3>
                      Step {step.stepNumber}
                      {cleanTitle ? `: ${cleanTitle}` : ""}
                    </h3>
                    <p>{step.description}</p>
                  </div>
                </article>
              );
            })}
          </section>
        )}
      </main>
    </div>
  );
}

/**
 * Top-level App component.
 * When auth is enabled, gates content behind Entra ID login.
 * When auth is disabled (no VITE_ENTRA_CLIENT_ID), renders directly.
 */
export default function App() {
  // If auth is not configured, render the product view directly
  if (!isAuthEnabled) {
    return <ProductView msalInstance={null} />;
  }

  return (
    <>
      <UnauthenticatedTemplate>
        <LoginPage />
      </UnauthenticatedTemplate>
      <AuthenticatedTemplate>
        <AuthenticatedApp />
      </AuthenticatedTemplate>
    </>
  );
}

/**
 * Read the top-level view from the URL hash.
 * Recognises #admin (and #admin/*) → "admin", everything else → "products".
 */
function viewFromHash() {
  const h = window.location.hash.replace(/^#\/?/, "");
  return h.startsWith("admin") ? "admin" : "products";
}

function AuthenticatedApp() {
  const { instance, accounts } = useMsal();
  const account = accounts[0];
  const [view, setView] = useState(viewFromHash); // "products" | "admin"
  const [accessToken, setAccessToken] = useState("");

  // Keep view in sync when the user navigates with browser back/forward
  useEffect(() => {
    const onHashChange = () => setView(viewFromHash());
    window.addEventListener("hashchange", onHashChange);
    return () => window.removeEventListener("hashchange", onHashChange);
  }, []);

  // Check if user has admin access via app role OR Entra group membership
  // (Option C: dual check — works even without Enterprise Application role assignment)
  const roles = account?.idTokenClaims?.roles || [];
  const groups = account?.idTokenClaims?.groups || [];
  const userIsAdmin =
    roles.includes("Admin") ||
    (adminGroupId && groups.includes(adminGroupId));

  // Acquire access token for admin panel API calls
  useEffect(() => {
    if (!userIsAdmin) return;
    instance
      .acquireTokenSilent({ scopes: apiScopes, account })
      .then((resp) => setAccessToken(resp.accessToken))
      .catch(() => {});
  }, [instance, account, userIsAdmin]);

  const handleLogout = useCallback(() => {
    instance.logoutRedirect({
      postLogoutRedirectUri: window.location.origin + "/",
    });
  }, [instance]);

  return (
    <div className="authenticated-wrapper">
      <div className="user-bar">
        <div className="user-bar-left">
          {userIsAdmin && (
            <>
              <button
                className={`nav-button ${view === "products" ? "active" : ""}`}
                onClick={() => { window.location.hash = ""; setView("products"); }}
              >
                Products
              </button>
              <button
                className={`nav-button ${view === "admin" ? "active" : ""}`}
                onClick={() => { window.location.hash = "admin"; setView("admin"); }}
              >
                Admin
              </button>
            </>
          )}
        </div>
        <div className="user-bar-right">
          <span className="user-name">{account?.name || account?.username || "User"}</span>
          {userIsAdmin && <span className="role-badge">Admin</span>}
          <button className="logout-button" onClick={handleLogout}>
            Sign out
          </button>
        </div>
      </div>
      {view === "admin" && userIsAdmin ? (
        <AdminPanel token={accessToken} />
      ) : (
        <ProductView msalInstance={instance} isAdmin={userIsAdmin} />
      )}
    </div>
  );
}
