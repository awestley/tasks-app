import { useEffect, useState } from "react";
import { Apple, CircleAlert, LoaderCircle, RefreshCw } from "lucide-react";
import { api } from "./api";
import { handoffFailed, nativeSignIn } from "./native";
import * as S from "./store";

/** Inside the iPhone and Mac apps: the app signs in natively and hands this page a session. */
export function NativeSignIn() {
  const [error, setError] = useState(
    handoffFailed ? "Sign-in did not finish." : "",
  );
  const ask = (again = false) => {
    setError("");
    nativeSignIn(again).catch((e) =>
      setError((e as Error).message || "Sign-in failed."),
    );
  };
  useEffect(() => {
    if (!handoffFailed) ask();
  }, []);
  if (!error)
    return (
      <div className="loading">
        <LoaderCircle className="spin" />
      </div>
    );
  return (
    <main className="auth-screen">
      <section className="auth-card" aria-label="Sign in">
        <div className="auth-actions">
          <div className="error" role="alert">
            <CircleAlert className="error-icon" size={16} />
            <span>{error}</span>
          </div>
          <button className="secondary" onClick={() => ask(true)}>
            <RefreshCw size={14} /> Try again
          </button>
        </div>
      </section>
    </main>
  );
}

export function SignIn({ hosted }: { hosted: boolean }) {
  const config = S.useStore((s) => s.config);
  const bootError = S.useStore((s) => s.bootError);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const shell = config.shell || hosted;
  return (
    <main className="auth-screen">
      <section className="auth-card" aria-label="Sign in">
        <h1>Sign in</h1>
        <div className="auth-actions">
          {shell && (
            <a
              className="primary"
              target="_top"
              href={
                "/login?next=" +
                encodeURIComponent(location.pathname + location.hash)
              }
            >
              Sign in
            </a>
          )}
          {config.apple_enabled && (
            <a className="apple-button" href="auth/apple/start">
              <Apple size={20} /> Sign in with Apple
            </a>
          )}
          {config.dev_login && (
            <button
              className="primary"
              disabled={busy}
              onClick={async () => {
                setBusy(true);
                setError("");
                try {
                  await api("/auth/dev", "POST");
                  await S.signedIn();
                } catch (e) {
                  setError((e as Error).message);
                } finally {
                  setBusy(false);
                }
              }}
            >
              {busy ? "Opening..." : "Open local workspace"}
            </button>
          )}
          {!config.apple_enabled && !shell && !config.dev_login && (
            <p className="auth-note">Apple sign-in is not configured.</p>
          )}
          {(error || bootError) && (
            <div className="error" role="alert">
              <CircleAlert className="error-icon" size={16} />
              <span>{error || bootError}</span>
            </div>
          )}
          {bootError && !error && (
            <button className="secondary" onClick={() => location.reload()}>
              <RefreshCw size={14} /> Try again
            </button>
          )}
        </div>
      </section>
    </main>
  );
}
