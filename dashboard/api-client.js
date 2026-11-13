let dashboardPendingRequests = 0;
function updateDashboardProgress(delta) {
  dashboardPendingRequests = Math.max(0, dashboardPendingRequests + delta);
  if (typeof document === 'undefined' || !document.body || !document.createElement) return;
  let indicator = document.querySelector('#requestProgress');
  if (!indicator) {
    indicator = document.createElement('div'); indicator.id = 'requestProgress'; indicator.className = 'request-progress';
    indicator.setAttribute('role', 'status'); indicator.setAttribute('aria-live', 'polite');
    document.body.append(indicator);
  }
  indicator.hidden = dashboardPendingRequests === 0;
  indicator.textContent = dashboardPendingRequests ? 'Loading data…' : '';
}
function createDashboardApi(initialToken) {
  let token = initialToken;
  let sessionRefresh = null;
  return async function api(path, options = {}) {
    updateDashboardProgress(1);
    try {
    const requestToken = token;
    const { responseType, ...fetchOptions } = options;
    const readBody = response => responseType === 'blob' && response.ok ? response.blob() : response.json();
    const request = () => fetch(path, {
      ...fetchOptions,
      headers: { 'Content-Type': 'application/json', 'X-Ecosystem-Token': token, ...(options.headers || {}) }
    });
    let response = await request();
    let body = await readBody(response);
    if (response.status === 403 && body.error === 'Invalid dashboard session token.' && (options.method || 'GET').toUpperCase() === 'GET') {
      if (token === requestToken) {
        if (!sessionRefresh) {
          sessionRefresh = (async () => {
            const page = await fetch('/', { cache: 'no-store' });
            if (!page.ok) throw new Error(`Unable to refresh dashboard session: HTTP ${page.status}`);
            const pageDocument = new DOMParser().parseFromString(await page.text(), 'text/html');
            const refreshedToken = pageDocument.documentElement.dataset.sessionToken;
            if (!refreshedToken || refreshedToken === '__SESSION_TOKEN__') throw new Error('Unable to refresh dashboard session. Reload the page.');
            token = refreshedToken;
          })().finally(() => { sessionRefresh = null; });
        }
        await sessionRefresh;
      }
      response = await request();
      body = await readBody(response);
    }
    if (!response.ok) throw new Error(body.error || `HTTP ${response.status}`);
    return body;
    } finally { updateDashboardProgress(-1); }
  };
}
