import { useMsal } from "@azure/msal-react";
import { loginRequest } from "./authConfig";

/**
 * Branded login page shown to unauthenticated users.
 */
export default function LoginPage() {
  const { instance } = useMsal();

  const handleLogin = () => {
    instance.loginRedirect(loginRequest).catch((err) => {
      console.error("Login failed:", err);
    });
  };

  return (
    <div className="login-page">
      <div className="login-card">
        <h1 className="login-title">Procedure Generation</h1>
        <p className="login-subtitle">
          Step-by-step work instructions from product build videos
        </p>
        <button className="login-button" onClick={handleLogin}>
          <svg
            className="login-icon"
            xmlns="http://www.w3.org/2000/svg"
            viewBox="0 0 23 23"
            width="20"
            height="20"
          >
            <rect x="1" y="1" width="10" height="10" fill="#f25022" />
            <rect x="12" y="1" width="10" height="10" fill="#7fba00" />
            <rect x="1" y="12" width="10" height="10" fill="#00a4ef" />
            <rect x="12" y="12" width="10" height="10" fill="#ffb900" />
          </svg>
          Sign in with Microsoft
        </button>
      </div>
    </div>
  );
}
