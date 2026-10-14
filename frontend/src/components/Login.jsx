import { useState } from "react";
import { login } from "../authApi";
import { startSession, takeSignOutReason } from "../auth";

/**
 * The sign-in form, shown instead of the app until there is a session.
 *
 * It renders the whole page rather than a modal over the tabs: every view
 * behind it would be showing empty lists and 401 errors, which looks like a
 * broken app rather than a locked one.
 */
export default function Login() {
  const [username, setUsername] = useState("");
  const [password, setPassword] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");

  // Read once, on first render: an expired session explains itself here rather
  // than looking like a spontaneous logout.
  const [notice] = useState(takeSignOutReason);

  async function handleSubmit(event) {
    event.preventDefault();
    setBusy(true);
    setError("");

    try {
      const session = await login(username.trim(), password);
      // Nothing else to do: App is subscribed and swaps this screen out.
      startSession(session);
    } catch (err) {
      // The service answers 401 for both a wrong password and an unknown
      // account, on purpose, so there is one message to show for either.
      setError(
        /\b401\b/.test(err.message)
          ? "Invalid username or password."
          : err.message
      );
      setPassword("");
    } finally {
      setBusy(false);
    }
  }

  return (
    <section className="panel login">
      <h2 className="panel__title">Sign in</h2>
      <p className="hint">
        Accounts live in the auth service, which issues the token the rest of the system
        trusts. On its first start it creates an administrator and prints the password to
        its log.
      </p>

      {notice && <p className="hint login__notice">{notice}</p>}

      <form onSubmit={handleSubmit}>
        <label className="field">
          <span className="field__label">Username</span>
          <input
            className="field__input"
            value={username}
            onChange={(event) => setUsername(event.target.value)}
            autoComplete="username"
            autoFocus
            required
          />
        </label>

        <label className="field">
          <span className="field__label">Password</span>
          <input
            className="field__input"
            type="password"
            value={password}
            onChange={(event) => setPassword(event.target.value)}
            autoComplete="current-password"
            required
          />
        </label>

        {error && (
          <div className="alert" role="alert">
            {error}
          </div>
        )}

        <button
          type="submit"
          className="btn btn--primary"
          disabled={busy || !username.trim() || !password}
        >
          {busy ? "Signing in…" : "Sign in"}
        </button>
      </form>
    </section>
  );
}
