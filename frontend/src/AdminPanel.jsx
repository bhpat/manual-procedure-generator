import { useCallback, useEffect, useState } from "react";

const apiBase = (import.meta.env.VITE_API_BASE_URL || "").trim();

/**
 * Make an authenticated API call (reuses the token from props).
 */
async function apiCall(path, { method = "GET", body, token } = {}) {
  const headers = { "Content-Type": "application/json" };
  if (token) {
    headers["Authorization"] = `Bearer ${token}`;
  }
  const opts = { method, headers };
  if (body) {
    opts.body = JSON.stringify(body);
  }
  const response = await fetch(`${apiBase}${path}`, opts);
  if (!response.ok) {
    const text = await response.text().catch(() => "");
    throw new Error(`${response.status}: ${text}`);
  }
  return response.json();
}

/**
 * Admin panel — two tabs:
 *  1. Products: auto-populated list of all products with group search/assignment
 *  2. Users: lists all users who have product access via Entra group membership
 *
 * Group assignment uses a search-by-name pattern instead of loading all tenant
 * groups upfront (scales to tenants with hundreds of groups).
 */
/**
 * Read the admin sub-tab from the URL hash.
 * #admin/users → "users", anything else → "products".
 */
function tabFromHash() {
  const h = window.location.hash.replace(/^#\/?/, "");
  const parts = h.split("/");
  if (parts[0] === "admin" && parts[1] === "users") return "users";
  return "products";
}

export default function AdminPanel({ token }) {
  const [tab, setTab] = useState(tabFromHash);
  const [error, setError] = useState("");
  const [success, setSuccess] = useState("");

  // ── Products data (auto-populated from API) ─────────────────────────────
  const [products, setProducts] = useState([]);
  const [productGroups, setProductGroups] = useState({});
  const [loadingProducts, setLoadingProducts] = useState(false);

  // ── Users data ──────────────────────────────────────────────────────────
  const [users, setUsers] = useState([]);
  const [loadingUsers, setLoadingUsers] = useState(false);

  const loadProductData = useCallback(async () => {
    if (!token) return; // wait for token before calling API
    setLoadingProducts(true);
    setError("");
    try {
      const [prodRes, groupRes] = await Promise.all([
        apiCall("/api/products", { token }),
        apiCall("/api/admin/product-groups", { token }),
      ]);
      setProducts(prodRes.products || []);
      setProductGroups(groupRes.products || {});
    } catch (err) {
      setError(`Failed to load products: ${err.message}`);
    } finally {
      setLoadingProducts(false);
    }
  }, [token]);

  const loadUsers = useCallback(async () => {
    if (!token) return; // wait for token before calling API
    setLoadingUsers(true);
    setError("");
    try {
      const data = await apiCall("/api/admin/users-access", { token });
      setUsers(data.users || []);
    } catch (err) {
      setError(`Failed to load users: ${err.message}`);
    } finally {
      setLoadingUsers(false);
    }
  }, [token]);

  useEffect(() => {
    loadProductData();
  }, [loadProductData]);

  useEffect(() => {
    if (tab === "users") loadUsers();
  }, [tab, loadUsers]);

  // Build group name lookup from persisted product-group data
  const groupNameLookup = {};
  for (const entry of Object.values(productGroups)) {
    const ids = entry.groupIds || [];
    const names = entry.groupNames || [];
    ids.forEach((id, i) => { groupNameLookup[id] = names[i] || id; });
  }

  const saveProductGroups = async (productId, selectedGroups) => {
    setError("");
    setSuccess("");
    try {
      const groupIds = selectedGroups.map((g) => g.id);
      const groupNames = selectedGroups.map((g) => g.displayName);
      await apiCall(`/api/admin/product-groups/${productId}`, {
        method: "PUT",
        body: { groupIds, groupNames },
        token,
      });
      setSuccess(`Updated groups for "${productId}"`);
      await loadProductData();
    } catch (err) {
      setError(`Failed to save: ${err.message}`);
    }
  };

  const clearProductGroups = async (productId) => {
    setError("");
    setSuccess("");
    try {
      await apiCall(`/api/admin/product-groups/${productId}`, {
        method: "DELETE",
        token,
      });
      setSuccess(`Cleared group assignments for "${productId}"`);
      await loadProductData();
    } catch (err) {
      setError(`Failed to clear: ${err.message}`);
    }
  };

  return (
    <div className="admin-panel">
      <h2>Admin Panel</h2>
      <div className="admin-tabs">
        <button
          className={`admin-tab ${tab === "products" ? "active" : ""}`}
          onClick={() => { window.location.hash = "admin"; setTab("products"); }}
        >
          Products
        </button>
        <button
          className={`admin-tab ${tab === "users" ? "active" : ""}`}
          onClick={() => { window.location.hash = "admin/users"; setTab("users"); }}
        >
          Users
        </button>
      </div>

      {error && <div className="error">{error}</div>}
      {success && <div className="success">{success}</div>}

      {tab === "products" && (
        <ProductsTab
          products={products}
          productGroups={productGroups}
          groupNameLookup={groupNameLookup}
          loading={loadingProducts}
          onSave={saveProductGroups}
          onClear={clearProductGroups}
          token={token}
        />
      )}
      {tab === "users" && (
        <UsersTab users={users} loading={loadingUsers} products={products} />
      )}
    </div>
  );
}

// ── Sub-components ──────────────────────────────────────────────────────────

/**
 * Search-based group selector. User types a group name prefix, results
 * appear as suggestions, and selected groups show as removable chips.
 */
function GroupSearchSelect({ selectedGroups, onChange, token }) {
  const [query, setQuery] = useState("");
  const [results, setResults] = useState([]);
  const [searching, setSearching] = useState(false);

  useEffect(() => {
    if (query.length < 2) {
      setResults([]);
      return;
    }
    const timer = setTimeout(async () => {
      setSearching(true);
      try {
        const data = await apiCall(
          `/api/admin/search-groups?q=${encodeURIComponent(query)}`,
          { token }
        );
        // Exclude already-selected groups from results
        const selectedIds = new Set(selectedGroups.map((g) => g.id));
        setResults(
          (data.groups || []).filter((g) => !selectedIds.has(g.id))
        );
      } catch {
        setResults([]);
      } finally {
        setSearching(false);
      }
    }, 300); // debounce
    return () => clearTimeout(timer);
  }, [query, token, selectedGroups]);

  const addGroup = (group) => {
    onChange([...selectedGroups, { id: group.id, displayName: group.displayName }]);
    setQuery("");
    setResults([]);
  };

  const removeGroup = (groupId) => {
    onChange(selectedGroups.filter((g) => g.id !== groupId));
  };

  return (
    <div className="group-search-select">
      {selectedGroups.length > 0 && (
        <div className="group-chips">
          {selectedGroups.map((g) => (
            <span key={g.id} className="group-chip" title={g.id}>
              {g.displayName}
              <button
                className="chip-remove"
                onClick={() => removeGroup(g.id)}
                title="Remove"
              >
                ×
              </button>
            </span>
          ))}
        </div>
      )}
      <input
        className="admin-input"
        value={query}
        onChange={(e) => setQuery(e.target.value)}
        placeholder="Search groups by name…"
      />
      {searching && <p className="muted" style={{ fontSize: "0.8rem", margin: "4px 0" }}>Searching…</p>}
      {results.length > 0 && (
        <ul className="group-search-results">
          {results.map((g) => (
            <li key={g.id} onClick={() => addGroup(g)} title={g.description || g.id}>
              {g.displayName}
            </li>
          ))}
        </ul>
      )}
    </div>
  );
}

function statusLabel(status) {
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
      return status || "Unknown";
  }
}

function ProductsTab({
  products,
  productGroups,
  groupNameLookup,
  loading,
  onSave,
  onClear,
  token,
}) {
  const [editingId, setEditingId] = useState(null);
  const [editGroups, setEditGroups] = useState([]); // [{id, displayName}]

  if (loading) return <p className="muted">Loading products...</p>;

  if (products.length === 0) {
    return (
      <div className="admin-section">
        <p className="muted">
          No products found. Upload videos via the Teams bot to create products.
        </p>
      </div>
    );
  }

  const displayGroupNames = (groupIds) => {
    if (!groupIds || groupIds.length === 0)
      return <em className="muted">Admin only</em>;
    return groupIds
      .map((id) => groupNameLookup[id] || id.substring(0, 8) + "…")
      .join(", ");
  };

  const startEdit = (productId) => {
    setEditingId(productId);
    // Reconstruct [{id, displayName}] from existing assignments
    const entry = productGroups[productId] || {};
    const ids = entry.groupIds || [];
    const names = entry.groupNames || [];
    setEditGroups(ids.map((id, i) => ({ id, displayName: names[i] || id })));
  };

  const handleSave = (productId) => {
    onSave(productId, editGroups);
    setEditingId(null);
  };

  return (
    <div className="admin-section">
      <p className="muted">
        Assign Entra security groups to products. Search for groups by name.
        Admins can view all products by default.
      </p>
      <table className="admin-table">
        <thead>
          <tr>
            <th>Product</th>
            <th>Status</th>
            <th>Assigned Groups</th>
            <th>Actions</th>
          </tr>
        </thead>
        <tbody>
          {products.map((product) => {
            const pid = product.id;
            const assigned = productGroups[pid]?.groupIds || [];
            const isEditing = editingId === pid;
            return (
              <tr key={pid}>
                <td>{product.name || pid}</td>
                <td>
                  <span
                    className={`status-badge status-${product.processingStatus || "unknown"}`}
                  >
                    {statusLabel(product.processingStatus)}
                  </span>
                </td>
                <td>
                  {isEditing ? (
                    <GroupSearchSelect
                      selectedGroups={editGroups}
                      onChange={setEditGroups}
                      token={token}
                    />
                  ) : (
                    displayGroupNames(assigned)
                  )}
                </td>
                <td>
                  {isEditing ? (
                    <>
                      <button
                        className="admin-btn save"
                        onClick={() => handleSave(pid)}
                      >
                        Save
                      </button>
                      <button
                        className="admin-btn"
                        onClick={() => setEditingId(null)}
                      >
                        Cancel
                      </button>
                    </>
                  ) : (
                    <>
                      <button
                        className="admin-btn"
                        onClick={() => startEdit(pid)}
                      >
                        Edit
                      </button>
                      {assigned.length > 0 && (
                        <button
                          className="admin-btn delete"
                          onClick={() => onClear(pid)}
                        >
                          Clear
                        </button>
                      )}
                    </>
                  )}
                </td>
              </tr>
            );
          })}
        </tbody>
      </table>
    </div>
  );
}

function UsersTab({ users, loading, products }) {
  if (loading) return <p className="muted">Loading users...</p>;

  if (users.length === 0) {
    return (
      <div className="admin-section">
        <p className="muted">
          No users found. Assign groups to products first, then users in those
          groups will appear here.
        </p>
      </div>
    );
  }

  const productNameLookup = Object.fromEntries(
    products.map((p) => [p.id, p.name || p.id])
  );

  return (
    <div className="admin-section">
      <p className="muted">
        Users with product access based on Entra group membership. Manage group
        membership in the Azure Portal.
      </p>
      <table className="admin-table">
        <thead>
          <tr>
            <th>User</th>
            <th>Groups</th>
            <th>Products</th>
          </tr>
        </thead>
        <tbody>
          {users.map((user) => (
            <tr key={user.id}>
              <td>
                {user.displayName}
                {user.isAdmin && (
                  <span className="admin-badge" title="Admin — full access to all products">Admin</span>
                )}
              </td>
              <td>
                {user.groups.map((g) => g.displayName || g.id).join(", ")}
              </td>
              <td>
                {user.isAdmin
                  ? "All Products"
                  : user.products
                      .map((pid) => productNameLookup[pid] || pid)
                      .join(", ")}
              </td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}
