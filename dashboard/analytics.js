const token = document.querySelector('meta[name="ecosystem-token"]')?.content || '';
const api = createDashboardApi(token);
const projectSelect = document.querySelector('#project');
let loadSequence = 0;
let activeLoadController = null;
const format = value => value === null || value === undefined ? '—' : Number(value).toLocaleString();
const pct = value => value === null || value === undefined ? '—' : `${(Number(value) * 100).toFixed(1)}%`;
const esc = value => String(value ?? '').replace(/[&<>"']/g, char => ({ '&':'&amp;', '<':'&lt;', '>':'&gt;', '"':'&quot;', "'":'&#39;' }[char]));
function card(label, value, note = '') { return `<div class="card"><span>${esc(label)}</span><strong>${esc(typeof value === 'string' ? value : format(value))}</strong><small>${esc(note)}</small></div>`; }
function rows(items, empty, render) { return items?.length ? items.map(render).join('') : `<tr><td colspan="8" class="muted">${esc(empty)}</td></tr>`; }
let skillActivitySources = [];
let skillVisibleLimit = 10;
function summarizeSkillActivity(sources) {
  const skills = new Map();
  const count = value => Number.isFinite(Number(value)) ? Math.max(0, Number(value)) : 0;
  for (const source of sources || []) {
    if (!['skill', 'project-skill'].includes(source.sourceKind)) continue;
    const id = String(source.sourceId || 'Unknown skill');
    if (!skills.has(id)) skills.set(id, { id, selected: 0, read: 0, agents: new Set() });
    const skill = skills.get(id);
    skill.selected += count(source.selected); skill.read += count(source.read);
    for (const agent of source.agents || []) if (agent) skill.agents.add(String(agent));
  }
  const items = [...skills.values()].map(skill => ({ ...skill, agents: [...skill.agents].sort() }));
  const selected = items.reduce((sum, skill) => sum + skill.selected, 0);
  const read = items.reduce((sum, skill) => sum + skill.read, 0);
  return { items: items.map(skill => ({ ...skill, share: selected ? skill.selected / selected : 0 })), selected, read };
}
function renderSkillActivity(sources = skillActivitySources) {
  skillActivitySources = sources;
  const data = summarizeSkillActivity(sources);
  document.querySelector('#skillSummary').innerHTML = [card('Skill IDs with records', data.items.length), card('Context selections', data.selected, 'Recorded selections in the current project scope'), card('Read / use records', data.read, 'Recorded separately from context selection')].join('');
  const query = document.querySelector('#skillSearch').value.trim().toLocaleLowerCase();
  const sort = document.querySelector('#skillSort').value;
  const visible = data.items.filter(skill => skill.id.toLocaleLowerCase().includes(query)).sort((a, b) =>
    (sort === 'name' ? 0 : b[sort === 'read' ? 'read' : 'selected'] - a[sort === 'read' ? 'read' : 'selected']) || a.id.localeCompare(b.id));
  document.querySelector('#skillCount').textContent = `${Math.min(skillVisibleLimit, visible.length)} of ${visible.length} matching skills shown · ${data.items.length} recorded IDs`;
  document.querySelector('#skillMore').hidden = visible.length <= skillVisibleLimit;
  document.querySelector('#skillsByUsage').innerHTML = visible.length ? visible.slice(0, skillVisibleLimit).map(skill => `<tr><td>${esc(skill.id)}</td><td>${format(skill.selected)}</td><td><span class="skill-share"><meter min="0" max="1" value="${skill.share}" aria-label="Share of all recorded skill selections"></meter><span>${pct(skill.share)}</span></span></td><td>${format(skill.read)}</td><td>${skill.agents.length ? esc(skill.agents.map(agent => agent.replaceAll('_', ' ')).join(', ')) : 'Not recorded'}</td></tr>`).join('') : `<tr><td colspan="5" class="muted">${query ? 'No skills match this search.' : 'No skill activity has been recorded in this project scope yet.'}</td></tr>`;
}
// This block replaces the standalone analytics renderer/loader. Existing
// formatting and skill rendering helpers above it remain shared.
const sectionNames = ['overview', 'tokens', 'skills', 'mcp', 'errors', 'outcomes', 'knowledge'];
const sectionLabels = { overview: 'Overview', tokens: 'Token usage', skills: 'Skill activity', knowledge: 'Knowledge reuse', mcp: 'MCP health', errors: 'Errors', outcomes: 'Knowledge outcomes' };
const sectionStates = new Map();
const sectionQueue = [];
let runningSections = 0;
let currentContext = null;
let analyticsData = {};

function render(result) {
  const section = result.section;
  const incoming = result.analytics || {};
  if (section === 'skills') {
    renderSkillActivity(incoming.knowledgeBySource || []);
  } else {
    analyticsData = { ...analyticsData, ...incoming, summary: { ...analyticsData.summary, ...incoming.summary } };
  }
  const analytics = analyticsData, knowledge = analytics.knowledgeUsage || {}, mcp = analytics.mcp || {};
  renderOverview();
  if (section === 'knowledge') {
    document.querySelector('#knowledgeSummary').innerHTML = [card('Map reuse', pct(knowledge.mapReuseRate), `${format(knowledge.mapReusedCount)} reused · ${format(knowledge.mapBuiltCount)} built`), card('Scan avoidance', pct(knowledge.scanAvoidanceRate), `${format(knowledge.fullScanCount)} full scans · ${format(knowledge.targetedSearchCount)} targeted searches · ${format(knowledge.scanCoveredAttemptCount)} covered attempts · ${format(knowledge.scanExcludedCommandCount)} without telemetry · ${format(knowledge.scanUnclassifiedCommandCount)} unclassified. Map events / (map events + full scans); heuristic.`), card('Skill selections', knowledge.skillSelectionCount), card('Unique sources', knowledge.sourceCount)].join('');
    document.querySelector('#knowledgeBySource').innerHTML = rows(analytics.knowledgeBySource, 'No knowledge access events yet.', item => `<tr><td>${esc(item.sourceKind)} / ${esc(item.sourceId)}</td><td>${format(item.events)}</td><td>${format(item.selected)}</td><td>${format(item.read)}</td><td>${format(item.reused)}</td><td>${format(item.rebuilt)}</td></tr>`);
  }
  if (section === 'mcp') {
    document.querySelector('#mcpSummary').innerHTML = [card('MCP tool calls', mcp.callCount, `${format(mcp.succeededCount)} succeeded`), card('Success rate', pct(mcp.successRate), `${format(mcp.failedCount)} failed`), card('Transport failures', mcp.transportFailureCount, `${pct(mcp.transportFailureRate)} of ${format(mcp.transportEventCount)} transport events`), card('P95 latency', mcp.p95LatencyMs, 'milliseconds'), card('Fallbacks', mcp.fallbackCount, `${format(mcp.serverCount)} servers · ${format(mcp.toolCount)} tools`)].join('');
    document.querySelector('#mcpByTool').innerHTML = rows(analytics.mcpByTool, 'No MCP calls yet.', item => `<tr><td>${esc(item.server)} / ${esc(item.tool)}</td><td>${format(item.calls)}</td><td>${format(item.succeeded)}</td><td>${pct(item.errorRate)}</td><td>${format(item.p95LatencyMs)}</td><td>${format(item.responseBytes)}</td></tr>`);
  }
  if (section === 'tokens') document.querySelector('#tokensByDay').innerHTML = rows(analytics.tokensByDay, 'No token usage yet.', item => `<tr><td>${esc(item.date)}</td><td>${format(item.totalTokens)}</td><td>${format(item.inputTokens)}</td><td>${format(item.outputTokens)}</td><td>${format(item.unavailableRecordCount)}</td></tr>`);
  if (section === 'errors') document.querySelector('#errors').innerHTML = analytics.recentErrors?.length ? analytics.recentErrors.map(item => `<div class="error"><strong>${esc(item.agentId)}: ${esc(item.summary)}</strong><small>${esc(item.timestampUtc || 'timestamp unavailable')} · ${esc(item.taskId)}</small></div>`).join('') : '<p class="muted">No recorded errors.</p>';
  if (['overview', 'tokens', 'knowledge'].includes(section)) {
    const attempts = new Map((analytics.attemptsByAgent || []).map(item => [item.agentId, item]));
    const usage = new Map((analytics.knowledgeByAgent || []).map(item => [item.agentId, item]));
    const tokens = new Map((analytics.tokensByAgent || []).map(item => [item.agentId, item]));
    const agents = new Set([...tokens.keys(), ...attempts.keys(), ...usage.keys()]);
    document.querySelector('#agents').innerHTML = rows([...agents].sort(), 'No agent metrics yet.', agentId => { const t=tokens.get(agentId)||{}, a=attempts.get(agentId)||{}, k=usage.get(agentId)||{}; return `<tr><td>${esc(agentId)}</td><td>${format(t.totalTokens)}</td><td>${format(a.attempts)}</td><td>${format(a.failed)}</td><td>${pct(a.errorRate)}</td><td>${format(k.mapReused)}</td></tr>`; });
  }
}

function renderOverview() {
  const summary = analyticsData.summary || {};
  const value = (section, name) => summary[name] ?? (sectionStates.get(section)?.status === 'error' ? 'Unavailable' : '…');
  const waiting = (section, label) => sectionStates.get(section)?.status === 'error' ? 'Use Retry to reload this section.' : `Loading ${label}…`;
  document.querySelector('#summary').innerHTML = [card('Tasks', value('overview', 'taskCount'), summary.taskCount === undefined ? waiting('overview', 'overview') : `${format(summary.activeTaskCount)} active · ${format(summary.completedTaskCount)} completed`), card('Reported tokens', value('tokens', 'totalTokens'), summary.totalTokens === undefined ? waiting('tokens', 'token usage') : `${format(summary.unavailableTokenRecordCount)} unavailable records`), card('Errors', value('errors', 'errorCount'), summary.failedAttemptCount === undefined ? waiting('tokens', 'reliability') : `${format(summary.failedAttemptCount)} failed attempts`), card('Knowledge outcomes', value('outcomes', 'knowledgeOutcomeCount'), summary.knowledgeOutcomeCount === undefined ? waiting('outcomes', 'knowledge outcomes') : 'persisted Knowledge Keeper results')].join('');
  document.querySelector('#generated').textContent = summary.taskCount === undefined ? '' : `${format(summary.taskCount)} tasks${summary.attemptCount === undefined ? '' : ` · ${format(summary.attemptCount)} role attempts`}`;
}

function updateSectionFeedback(section) {
  const state = sectionStates.get(section);
  const pending = ['queued', 'loading'].includes(state.status);
  for (const panel of document.querySelectorAll(`[data-insight-section="${section}"]`)) panel.setAttribute('aria-busy', String(pending));
  for (const node of document.querySelectorAll(`[data-section-status="${section}"]`)) {
    node.className = `section-status ${pending ? 'is-loading' : state.status === 'error' ? 'is-error' : ''}`;
    if (pending) node.innerHTML = `<span class="section-spinner" aria-hidden="true"></span>${esc(sectionLabels[section])}: ${state.hasData ? 'updating; previous data remains visible…' : state.status === 'queued' ? 'waiting to load…' : 'loading…'}`;
    else if (state.status === 'error') node.innerHTML = `<span>${esc(sectionLabels[section])}: ${esc(state.error)}${state.hasData ? ' Previous data remains visible.' : ''}</span> <button type="button" data-retry-section="${section}">Retry</button>`;
    else node.textContent = `${sectionLabels[section]} · updated ${new Date(state.generatedAtUtc).toLocaleString()}`;
  }
  const ready = [...sectionStates.values()].filter(item => item.status === 'ready').length;
  const errors = [...sectionStates.values()].filter(item => item.status === 'error').length;
  document.querySelector('#scope').textContent = `${projectSelect.selectedOptions?.[0]?.textContent || projectSelect.value || 'All projects'} · ${ready} of ${sectionNames.length} sections ready${errors ? ` · ${errors} unavailable` : ''}`;
}

function resetAnalytics() {
  analyticsData = {};
  skillActivitySources = [];
  skillVisibleLimit = 10;
  renderOverview();
  for (const id of ['knowledgeSummary', 'mcpSummary', 'skillSummary', 'errors']) document.querySelector(`#${id}`).innerHTML = '';
  for (const id of ['knowledgeBySource', 'mcpByTool', 'tokensByDay', 'agents', 'skillsByUsage']) document.querySelector(`#${id}`).innerHTML = '<tr><td colspan="8" class="muted">Loading…</td></tr>';
  document.querySelector('#skillCount').textContent = '';
  document.querySelector('#skillMore').hidden = true;
}

function finishLoadingIfIdle(context) {
  if (context.sequence !== loadSequence) return;
  const pending = [...sectionStates.values()].some(item => ['queued', 'loading'].includes(item.status));
  activeLoadController = pending ? context.controller : null;
  document.querySelector('#refresh').disabled = pending;
}

async function loadSection(section, context) {
  const current = () => context.sequence === loadSequence && !context.controller.signal.aborted && context.projectId === projectSelect.value;
  if (!current()) return;
  const state = sectionStates.get(section);
  state.status = 'loading';
  updateSectionFeedback(section);
  try {
    const query = new URLSearchParams({ section });
    if (context.projectId) query.set('projectId', context.projectId);
    const result = await api(`/api/insights?${query}`, { signal: context.controller.signal });
    if (!current()) return;
    if (result.section !== section || (result.projectId || '') !== context.projectId) throw new Error('Received analytics for a different selection. Retry this section.');
    state.status = 'ready'; state.hasData = true; state.generatedAtUtc = result.generatedAtUtc;
    render(result);
  } catch (error) {
    if (!current()) return;
    state.status = 'error'; state.error = error.message || 'Unable to load this section.';
    if (!state.hasData) {
      const table = { tokens: 'tokensByDay', skills: 'skillsByUsage', knowledge: 'knowledgeBySource', mcp: 'mcpByTool' }[section];
      if (table) document.querySelector(`#${table}`).innerHTML = '<tr><td colspan="8" class="muted">This section is unavailable. Use Retry to load it again.</td></tr>';
    }
    renderOverview();
  } finally {
    if (current()) { updateSectionFeedback(section); finishLoadingIfIdle(context); }
  }
}

function drainSectionQueue() {
  while (runningSections < 3 && sectionQueue.length) {
    const job = sectionQueue.shift();
    if (job.context.controller.signal.aborted) { job.resolve(); continue; }
    runningSections++;
    // Both promise branches settle the caller before releasing its queue slot.
    void loadSection(job.section, job.context).then(job.resolve, job.reject).finally(() => { runningSections--; drainSectionQueue(); });
  }
}

function queueSection(section, context) {
  return new Promise((resolve, reject) => { sectionQueue.push({ section, context, resolve, reject }); drainSectionQueue(); });
}

async function load() {
  const sequence = ++loadSequence;
  const projectId = projectSelect.value;
  const sameProject = currentContext?.projectId === projectId;
  currentContext?.controller.abort();
  const context = { sequence, projectId, controller: new AbortController() };
  currentContext = context;
  activeLoadController = context.controller;
  document.querySelector('#refresh').disabled = true;
  if (!sameProject) { sectionStates.clear(); resetAnalytics(); }
  for (const section of sectionNames) {
    sectionStates.set(section, { ...sectionStates.get(section), status: 'queued' });
    updateSectionFeedback(section);
  }
  await Promise.allSettled(sectionNames.map(section => queueSection(section, context)));
  finishLoadingIfIdle(context);
}

async function retrySection(section) {
  if (!currentContext || sectionStates.get(section)?.status !== 'error') return;
  const context = currentContext;
  sectionStates.get(section).status = 'queued';
  activeLoadController = context.controller;
  document.querySelector('#refresh').disabled = true;
  updateSectionFeedback(section);
  await queueSection(section, context);
  finishLoadingIfIdle(context);
}

async function init() {
  const config = await api('/api/config');
  projectSelect.innerHTML = '<option value="">All projects</option>' + (config.projects || []).map(item => `<option value="${esc(item.id)}">${esc(item.name)}</option>`).join('');
  projectSelect.addEventListener('change', load);
  document.querySelector('#skillSearch').addEventListener('input', () => { skillVisibleLimit = 10; renderSkillActivity(); });
  document.querySelector('#skillSort').addEventListener('change', () => { skillVisibleLimit = 10; renderSkillActivity(); });
  document.querySelector('#skillMore').addEventListener('click', () => { skillVisibleLimit += 10; renderSkillActivity(); });
  document.querySelector('#refresh').addEventListener('click', load);
  document.querySelector('main').addEventListener('click', event => {
    const button = event.target.closest('[data-retry-section]');
    if (button) void retrySection(button.dataset.retrySection).catch(error => { document.querySelector('#scope').textContent = error.message; });
  });
  await load();
  window.setInterval(() => {
    if (!activeLoadController) void load();
  }, 30000);
}
init().catch(error => { document.querySelector('#scope').textContent = `Analytics unavailable: ${error.message}`; });
