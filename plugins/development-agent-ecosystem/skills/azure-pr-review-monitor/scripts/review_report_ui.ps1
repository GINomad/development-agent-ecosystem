[CmdletBinding()]
param([string] $Html)

# Keep archived reports intact on disk. Only upgrade the known review controls
# in memory, before the interactive server inserts its own session token.
$controls = @'
<style id="review-navigation" data-publication-ui="1">
.top{flex-wrap:wrap;gap:8px 18px}
.top h1{min-width:160px;overflow-wrap:anywhere}
.top .change-nav{flex-shrink:0;gap:4px}
.review-nav-label{font-size:13px;font-weight:600;margin-right:4px}
.top .change-nav button{border:1px solid #c5d0dc;border-radius:6px;color:#234965}
.top .change-nav button:enabled:hover{background:#e8f2ff}
.top .finding-nav button:enabled{color:#05477a;border-color:#83b4df;background:#f0f7ff}
.change-count{font-variant-numeric:tabular-nums;min-width:49px}
.comment-box.current-finding{outline:3px solid #0067b8;outline-offset:-2px;box-shadow:0 2px 9px #005a9e33}
.comment-box,.change-anchor,.file{scroll-margin-top:calc(var(--review-header,52px) + 10px)}
@media(min-width:901px){.layout nav{top:var(--review-header,52px);height:calc(100vh - var(--review-header,52px))}}
@media(max-width:900px){.layout nav{max-height:145px}}
.diff col.line-number{width:calc(var(--review-gutter,108px) / 2)}
.diff .ln{width:auto;padding:0 6px}
.diff .code{position:relative}
.code-divider{position:absolute;inset:0 auto 0 -5px;width:11px;cursor:col-resize;touch-action:none;user-select:none;z-index:1}
.code-divider::before{content:"";position:absolute;inset:0 5px;background:#ccd5df}
.code-divider:focus-visible::before,.code-divider:hover::before,.resizing-code .code-divider::before{inset-inline:4px;background:#0078d4}
.code-divider[role]::after{content:"";position:absolute;width:3px;height:12px;left:4px;top:3px;border-radius:4px;background:#6884a2}
.resizing-code,.resizing-code *{cursor:col-resize!important;user-select:none}
.finding-actions{flex-wrap:wrap}
.finding-actions .publish:disabled{opacity:.75;cursor:default}
.publication-status{display:flex;align-items:center;gap:8px;margin-top:8px;font:600 13px/1.5 "Segoe UI",sans-serif;color:#07588e}
.publication-status:empty{display:none}
.publication-status[data-state=published]{color:#15633d}
.publication-status[data-state=failed]{color:#a12718}
.publication-status progress{width:78px;max-width:28%;accent-color:#0067b8}
.comment-box{overflow-wrap:anywhere}
@media(max-width:720px){
  .top{padding:7px 10px;gap:6px;justify-content:space-between}
  .top h1{font-size:14px;min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
  .top .dashboard-link{font-size:12px}
  .top .change-nav{order:2;flex:1 0 46%;justify-content:center;gap:2px}
  .review-nav-label{font-size:12px;margin:0}
  .top .change-nav button{width:28px;height:30px}
  .top .change-count{min-width:42px;font-size:12px}
  .layout{display:block}
  .layout nav{position:static;height:auto;max-height:145px}
}
</style>
<script>
(() => {
  const body = document.body;

  const review = body.dataset.review;
  const dashboardUrl = body.dataset.dashboardUrl;
  const token = body.dataset.csrf;
  const interactive = location.protocol === 'http:' && ['127.0.0.1', 'localhost'].includes(location.hostname) &&
    location.pathname.startsWith('/review/') && Boolean(token) && !token.startsWith('__');
  const banner = document.getElementById('mode-banner');
  banner.textContent = interactive ? 'Interactive mode: decisions are stored locally; Publish to PR creates one real provider comment after ID confirmation.' : 'Read-only view. Open Interactive review to take action. If unavailable, start the PR Review Dashboard.';
  if (interactive) banner.classList.add('interactive');
  const modal = document.getElementById('action-modal');
  const reasonField = document.getElementById('reason-field');
  const scopeField = document.getElementById('scope-field');
  const expiresField = document.getElementById('expires-field');
  const confirmationField = document.getElementById('confirmation-field');
  const reason = document.getElementById('reason');
  const scope = document.getElementById('scope');
  const expires = document.getElementById('expires');
  const confirmation = document.getElementById('confirmation');
  const applyButton = document.getElementById('apply-action');
  let current = null;
  const changeNav = document.querySelector('.change-nav');
  changeNav.setAttribute('role', 'group');
  changeNav.setAttribute('aria-label', 'Changes');
  changeNav.insertAdjacentHTML('afterbegin', '<span class="review-nav-label">Changes</span>');
  changeNav.insertAdjacentHTML('afterend',
    '<div class="change-nav finding-nav" role="group" aria-label="Findings">' +
    '<span class="review-nav-label">Findings</span>' +
    '<button type="button" id="prev-finding" aria-label="Previous finding" title="Previous finding (K)">&uarr;</button>' +
    '<span class="change-count" id="finding-count" aria-live="polite"></span>' +
    '<button type="button" id="next-finding" aria-label="Next finding" title="Next finding (J)">&darr;</button></div>');
  const header = document.querySelector('.top');
  // A diff starts with a colspan hunk. Fixed table layout would otherwise
  // allocate one third of the entire table to each line number.
  const tables = [...document.querySelectorAll('table.diff')];
  const handles = [];
  for (const table of tables) {
    table.insertAdjacentHTML('afterbegin', '<colgroup><col class="line-number"><col class="line-number"><col></colgroup>');
    table.querySelectorAll('td.code').forEach((cell, index) => {
      const handle = document.createElement('span');
      handle.className = 'code-divider';
      handle.title = 'Drag to resize code. Double-click to reset.';
      if (index === 0) {
        handle.tabIndex = 0;
        handle.setAttribute('role', 'separator');
        handle.setAttribute('aria-label', 'Resize code column');
        handle.setAttribute('aria-orientation', 'vertical');
        handles.push(handle);
      } else {
        handle.setAttribute('aria-hidden', 'true');
      }
      cell.prepend(handle);
    });
  }
  if (tables.length) {
    const key = 'pr-review.gutterWidth';
    const minimum = 88;
    const defaultWidth = 108;
    let preferred = defaultWidth;
    let width, maximum, drag;
    try {
      const saved = Number(localStorage.getItem(key));
      if (Number.isFinite(saved) && saved >= minimum) preferred = saved;
    } catch { /* Local storage may be disabled for file previews. */ }
    function resize(value) {
      width = Math.max(minimum, Math.min(maximum, Math.round(value)));
      document.documentElement.style.setProperty('--review-gutter', width + 'px');
      for (const handle of handles) {
        handle.setAttribute('aria-valuemin', minimum);
        handle.setAttribute('aria-valuemax', maximum);
        handle.setAttribute('aria-valuenow', width);
      }
    }
    function fit() {
      maximum = Math.max(minimum, Math.floor(tables[0].clientWidth - 200));
      resize(preferred);
    }
    function save() {
      preferred = width;
      try { localStorage.setItem(key, String(width)); } catch {}
    }
    fit();
    window.addEventListener('resize', fit);
    document.addEventListener('pointerdown', event => {
      if (drag || event.button !== 0 || !event.target.matches('.code-divider')) return;
      event.target.setPointerCapture(event.pointerId);
      drag = { id: event.pointerId, start: event.clientX, width };
      body.classList.add('resizing-code');
      event.preventDefault();
    });
    document.addEventListener('pointermove', event => {
      if (drag && drag.id === event.pointerId) resize(drag.width + event.clientX - drag.start);
    });
    function finishDrag(event) {
      if (!drag || drag.id !== event.pointerId) return;
      if (event.type === 'pointerup') save();
      else resize(preferred);
      drag = null;
      body.classList.remove('resizing-code');
    }
    for (const type of ['pointerup', 'pointercancel', 'lostpointercapture']) document.addEventListener(type, finishDrag);
    document.addEventListener('dblclick', event => {
      if (!event.target.matches('.code-divider')) return;
      resize(defaultWidth);
      save();
    });
    document.addEventListener('keydown', event => {
      if (!event.target.matches('.code-divider') || !modal.hidden) return;
      const sizes = { ArrowLeft: width - 16, ArrowRight: width + 16, Home: minimum, End: maximum, Enter: defaultWidth };
      if (!Object.hasOwn(sizes, event.key)) return;
      event.preventDefault();
      resize(sizes[event.key]);
      save();
    });
  }
  const updateOffset = () => document.documentElement.style.setProperty('--review-header', header.offsetHeight + 'px');
  updateOffset();
  if (typeof ResizeObserver === 'function') new ResizeObserver(updateOffset).observe(header);

  function navigatorFor(kind, items, highlight) {
    const count = document.getElementById(kind + '-count');
    const previous = document.getElementById('prev-' + kind);
    const next = document.getElementById('next-' + kind);
    let currentIndex = -1;
    const update = () => {
      count.textContent = (currentIndex + 1) + ' / ' + items.length;
      previous.disabled = !items.length || currentIndex === 0;
      next.disabled = !items.length || currentIndex === items.length - 1;
    };
    function go(index) {
      if (!items.length || index < 0 || index >= items.length) return;
      if (currentIndex >= 0) items[currentIndex].classList.remove(highlight);
      currentIndex = index;
      const item = items[index];
      item.classList.add(highlight);
      update();
      item.scrollIntoView({ block: 'center', inline: 'nearest',
        behavior: matchMedia('(prefers-reduced-motion: reduce)').matches ? 'instant' : 'smooth' });
    }
    const step = delta => go(currentIndex < 0 ? (delta > 0 ? 0 : items.length - 1) : currentIndex + delta);
    previous.addEventListener('click', () => step(-1));
    next.addEventListener('click', () => step(1));
    update();
    const initial = items.findIndex(item => '#' + item.id === location.hash);
    if (initial >= 0) go(initial);
    return step;
  }
  const moveChange = navigatorFor('change', [...document.querySelectorAll('.change-anchor')], 'current-change');
  const findings = [...document.querySelectorAll('.comment-box[data-finding-id]')];
  const moveFinding = navigatorFor('finding', findings, 'current-finding');
  document.addEventListener('keydown', event => {
    if (!modal.hidden || event.defaultPrevented || event.ctrlKey || event.metaKey || event.altKey ||
        event.target.isContentEditable || event.target.matches('input,select,textarea')) return;
    switch (event.key.toLowerCase()) {
      case '[': moveChange(-1); break;
      case ']': moveChange(1); break;
      case 'k': moveFinding(-1); break;
      case 'j': moveFinding(1); break;
      default: return;
    }
    event.preventDefault();
  });
  function showToast(message, error = false) { const toast = document.getElementById('toast'); toast.textContent = message; toast.className = error ? 'toast error' : 'toast'; toast.hidden = false; setTimeout(() => toast.hidden = true, 6000); }
  function applyState(finding) {
    if (!finding) return;
    const box = document.querySelector(`[data-finding-id="${CSS.escape(finding.FindingId)}"]`);
    if (!box) return;
    const disposition = finding.Disposition || 'actionable';
    box.className = box.className.replace(/disposition-[^\s]+/g, '').trim() + ` disposition-${disposition}`;
    box.dataset.disposition = disposition;
    box.querySelector('.state-label').textContent = disposition;
    box.querySelector('.state-reason').textContent = finding.DispositionReason || '';
  }
  const sessionHeaders = { 'X-Codex-Review-Token': token };
  let expired = false;
  async function request(url, options) {
    const response = await fetch(url, { signal: AbortSignal.timeout(15000), ...options });
    const result = await response.json();
    if (response.status === 403) {
      expired = true;
      banner.classList.remove('interactive');
      banner.textContent = 'Review session expired. Reload this page to check publication status.';
      for (const box of findings) box.querySelector('.publish').disabled = true;
      throw new Error(banner.textContent);
    }
    if (!response.ok || !result.ok) throw new Error(result.error || 'Action failed.');
    return result;
  }
  function postAction(payload) {
    return request('/api/action', { method: 'POST', headers: { ...sessionHeaders, 'Content-Type': 'application/json' },
      body: JSON.stringify({ review, ...payload }) });
  }
  async function sendAction(payload) {
    const result = await postAction(payload);
    applyState(result.finding);
    showToast(result.message || 'Action completed.');
  }
  const submitting = new Set();
  let pollTimer, revision = 0;
  function displayPublication(box, publication = {}) {
    const button = box.querySelector('.publish');
    let status = box.querySelector('.publication-status');
    if (!status) {
      status = document.createElement('div');
      status.className = 'publication-status';
      status.setAttribute('role', 'status');
      box.append(status);
    }
    const { state = 'idle', submittedAt, externalId } = publication;
    const busy = ['checking', 'submitting', 'queued', 'running'].includes(state);
    button.disabled = expired || busy || state === 'published';
    button.textContent = state === 'published' ? 'Published' : busy ? 'Please wait' : 'Publish to PR';
    if (status.dataset.state !== state || status.dataset.externalId !== (externalId || '')) {
      status.dataset.state = state;
      status.dataset.externalId = externalId || '';
      const labels = {
        checking: 'Checking publication status...', submitting: 'Submitting comment...',
        queued: 'Queued for publication', running: 'Publishing comment to PR',
        published: 'Published to PR' + (externalId ? ' #' + externalId : ''),
        failed: 'Publication could not be confirmed. Check the PR before trying again.'
      };
      status.textContent = labels[state] || '';
      if (busy) {
        const progress = document.createElement('progress');
        progress.setAttribute('aria-label', labels[state]);
        status.prepend(progress);
        const time = document.createElement('span');
        time.setAttribute('aria-hidden', 'true');
        status.append(time);
      }
    }
    if (busy && submittedAt) {
      const seconds = Math.max(0, Math.floor((Date.now() - Date.parse(submittedAt)) / 1000));
      status.querySelector('span').textContent = Math.floor(seconds / 60) + ':' + String(seconds % 60).padStart(2, '0');
    }
    return busy;
  }
  async function refreshPublications() {
    clearTimeout(pollTimer);
    if (expired || submitting.size) return;
    const check = ++revision;
    try {
      const result = await request('/api/publications?review=' + encodeURIComponent(review), { headers: sessionHeaders });
      if (check !== revision) return;
      let pending = false;
      for (const box of findings) {
        if (displayPublication(box, result.publications[box.dataset.findingId])) pending = true;
      }
      if (pending) pollTimer = setTimeout(refreshPublications, 1500);
    } catch (error) {
      if (check !== revision) return;
      if (expired) { showToast(error.message, true); return; }
      showToast('Cannot check publication status. Reconnecting...', true);
      pollTimer = setTimeout(refreshPublications, 5000);
    }
  }
  async function publish(box, payload) {
    if (expired || box.querySelector('.publish').disabled) return;
    ++revision; // Ignore status reads that started before confirmation.
    submitting.add(box);
    displayPublication(box, { state: 'submitting' });
    try {
      const result = await postAction(payload);
      displayPublication(box, result.publication);
    } catch (error) {
      showToast(error.message, true);
    } finally {
      submitting.delete(box);
      // A lost response is ambiguous. Only a read may be retried.
      refreshPublications();
    }
  }
  function closeDialog() {
    modal.hidden = true;
    modal.setAttribute('hidden', '');
    applyButton.disabled = false;
    current = null;
  }
  function openDialog(box, action) {
    current = { box, action, findingId: box.dataset.findingId };
    const publish = action === 'publish';
    reasonField.hidden = publish;
    scopeField.hidden = publish;
    expiresField.hidden = action !== 'bypass';
    confirmationField.hidden = !publish;
    reason.value = ''; expires.value = ''; confirmation.value = '';
    document.getElementById('dialog-title').textContent = publish ? 'Publish comment to PR' : action === 'falsePositive' ? 'Mark false positive' : 'Bypass finding';
    document.getElementById('dialog-description').textContent = publish ? `This creates one real inline PR thread. Type ${current.findingId} to confirm.` : 'This decision will suppress matching rule and file findings in future reviews for the selected scope.';
    applyButton.textContent = publish ? 'Publish to PR' : 'Apply';
    applyButton.disabled = false;
    modal.hidden = false;
    modal.removeAttribute('hidden');
    setTimeout(() => (publish ? confirmation : reason).focus(), 0);
  }
  document.addEventListener('click', async event => {
    const button = event.target.closest('[data-action]');
    if (!button || button.disabled || expired) return;
    const box = button.closest('.comment-box');
    if (!interactive) { location.href = `${dashboardUrl}#${box.id}`; return; }
    const action = button.dataset.action;
    if (action === 'restore') {
      try { await sendAction({ action, findingId: box.dataset.findingId }); } catch (error) { showToast(error.message, true); }
      return;
    }
    openDialog(box, action);
  });
  document.getElementById('cancel-action').addEventListener('click', closeDialog);
  applyButton.addEventListener('click', async () => {
    if (!current || applyButton.disabled) return;
    const payload = { action: current.action, findingId: current.findingId, reason: reason.value.trim(), scope: scope.value, expiresAt: expires.value, confirmation: confirmation.value.trim() };
    if (current.action !== 'publish' && !payload.reason) { showToast('Reason is required.', true); return; }
    if (current.action === 'publish' && payload.confirmation.toUpperCase() !== current.findingId.toUpperCase()) { showToast('Finding ID does not match.', true); return; }
    applyButton.disabled = true;
    const box = current.box;
    closeDialog();
    if (payload.action === 'publish') { await publish(box, payload); return; }
    showToast('Saving finding decision...');
    try { await sendAction(payload); } catch (error) { showToast(error.message, true); }
  });
  if (interactive && findings.length) {
    for (const box of findings) displayPublication(box, { state: 'checking' });
    refreshPublications();
    window.addEventListener('focus', refreshPublications);
    fetch(`/api/findings?review=${encodeURIComponent(review)}`).then(response => response.json()).then(data => (data.findings || []).forEach(applyState)).catch(error => showToast(error.message, true));
  }
})();
</script>
'@
if(-not $Html){return $controls}
if($Html.Contains('data-publication-ui="1"') -or -not $Html.Contains("data-csrf='__CODEX_REVIEW_CSRF__'")){return $Html}
$start=$Html.LastIndexOf('<script>',[StringComparison]::Ordinal)
if($start -lt 0){return $Html}
$end=$Html.IndexOf('</script>',$start,[StringComparison]::Ordinal)
if($end -lt 0 -or -not $Html.Substring($start,$end-$start).Contains('const token = body.dataset.csrf;')){return $Html}
$style=$Html.LastIndexOf('<style id="review-navigation">',$start,[StringComparison]::Ordinal)
if($style -ge 0){$start=$style}
return $Html.Substring(0,$start) + $controls + $Html.Substring($end+'</script>'.Length)
