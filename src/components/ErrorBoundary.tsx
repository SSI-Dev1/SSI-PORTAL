import { Component, type ErrorInfo, type ReactNode } from 'react';

// A screen that throws while rendering used to unmount the whole app (blank screen). This catches it,
// keeps the menu and the rest of the portal working, and offers a retry. Nothing sensitive is shown:
// only the error's message, for support.

const CHUNK_RELOAD_KEY = 'ssi-chunk-reload';

/** After a new deploy an open tab may ask for a code file that no longer exists: reload once to get the new version. */
export function installChunkReload() {
  window.addEventListener('vite:preloadError', (e) => {
    try {
      if (sessionStorage.getItem(CHUNK_RELOAD_KEY)) return;
      sessionStorage.setItem(CHUNK_RELOAD_KEY, '1');
    } catch {
      /* storage blocked: still reload once per event */
    }
    e.preventDefault();
    window.location.reload();
  });
  window.setTimeout(() => {
    try {
      sessionStorage.removeItem(CHUNK_RELOAD_KEY);
    } catch {
      /* ignore */
    }
  }, 10_000);
}

export class ErrorBoundary extends Component<{ children: ReactNode; fullPage?: boolean }, { error: Error | null }> {
  state = { error: null as Error | null };

  static getDerivedStateFromError(error: Error) {
    return { error };
  }

  componentDidCatch(error: Error, info: ErrorInfo) {
    console.error('[screen error]', error, info.componentStack);
  }

  render() {
    const { error } = this.state;
    if (!error) return this.props.children;
    return (
      <div className={this.props.fullPage ? 'flex min-h-screen items-center justify-center bg-canvas p-6' : 'py-10'} role="alert">
        <div className="mx-auto max-w-md rounded-2xl border border-line bg-surface p-6 text-center shadow-sm">
          <h2 className="text-lg font-semibold text-heading">This screen hit a problem</h2>
          <p className="mt-2 text-sm text-ink-soft">Your saved work is safe. Try again, or reload the page. If it keeps happening, send this message to support:</p>
          <p className="mt-3 break-words rounded-lg bg-canvas px-3 py-2 font-mono text-xs text-ink-soft">{error.message || 'Unknown error'}</p>
          <div className="mt-4 flex justify-center gap-2">
            {!this.props.fullPage && (
              <button type="button" className="rounded-lg border border-line px-4 py-2 text-sm font-semibold text-heading hover:bg-canvas" onClick={() => this.setState({ error: null })}>
                Try again
              </button>
            )}
            <button type="button" className="rounded-lg bg-rust px-4 py-2 text-sm font-semibold text-white hover:opacity-90" onClick={() => window.location.reload()}>
              Reload page
            </button>
          </div>
        </div>
      </div>
    );
  }
}
