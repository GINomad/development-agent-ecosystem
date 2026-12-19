'use strict';
const api = createDashboardApi(document.documentElement.dataset.sessionToken);
const $ = selector => document.querySelector(selector);
const wiki = { index: null, project: '', query: '', selected: '', sequence: 0, controller: null, refreshSequence: 0, timer: null };
const el = (tag, text, className) => { const node = document.createElement(tag); if (text !== undefined) node.textContent = text; if (className) node.className = className; return node; };
const projectName = id => wiki.index?.projects?.find(project => project.id === id)?.name || (id === 'global' ? 'Shared engineering' : id);
const date = value => value && !Number.isNaN(Date.parse(value)) ? new Date(value).toLocaleString() : 'Not yet generated';
const mediaUrls = new Set();
function clearMedia() { for (const url of mediaUrls) URL.revokeObjectURL(url); mediaUrls.clear(); }
function appendMedia(article, page) {
  const media = (page.media || []).filter(item => /^media\/[a-f0-9]{64}\.(png|jpg|webp)$/.test(item.relativePath) && ['image/png', 'image/jpeg', 'image/webp'].includes(item.mimeType));
  if (!media.length) return;
  const section = el('section', undefined, 'wiki-media'); section.append(el('h2', 'Screenshots and supporting visuals')); article.append(section);
  const sequence = wiki.sequence;
  for (const item of media) {
    const figure = el('figure'), status = el('p', 'Loading screenshot…', 'detail-loading');
    figure.append(status, el('figcaption', item.caption || 'Source screenshot')); section.append(figure);
    void (async () => {
      try {
        const blob = await api(`/api/wiki-media?${new URLSearchParams({ id: item.relativePath.slice(6) })}`, { responseType: 'blob' });
        if (sequence !== wiki.sequence) return;
        if (blob.type !== item.mimeType || blob.size > 8388608) throw new Error('Invalid screenshot');
        const url = URL.createObjectURL(blob); mediaUrls.add(url); const image = el('img'); image.src = url; image.alt = item.caption || 'Source screenshot'; image.loading = 'lazy';
        status.replaceChildren(image); status.className = '';
      } catch (error) { if (sequence === wiki.sequence) { status.className = 'muted'; status.textContent = error.message; } }
    })();
  }
}
function pagePath(page) { return Array.isArray(page.path) ? [...page.path] : String(page.path || page.category || '').split('/').filter(Boolean); }
function navigateUrl(id = '') { const params = new URLSearchParams(); if (wiki.project) params.set('projectId', wiki.project); if (id) params.set('id', id); history.replaceState(null, '', `/wiki${params.size ? `?${params}` : ''}`); }
function filteredPages() {
  const searchKey = value => value.toLocaleLowerCase().replace(/[\s_-]+/g, '');
  const query = searchKey(wiki.query);
  return (wiki.index?.pages || []).filter(page => (!wiki.project || page.projectId === wiki.project) && searchKey([page.title, page.summary, ...pagePath(page), ...(page.aliases || []), ...(page.tags || [])].join(' ')).includes(query));
}
function pageButton(page) { const button = el('button', page.title); button.type = 'button'; button.classList.toggle('active', page.id === wiki.selected); if (page.id === wiki.selected) button.setAttribute('aria-current', 'page'); button.addEventListener('click', () => { void openPage(page.id, true); }); return button; }
function renderDirectory() {
  const pages = filteredPages(), tree = $('#tree'); tree.replaceChildren(); $('#pageCount').textContent = `${pages.length} ${pages.length === 1 ? 'page' : 'pages'}`;
  const folderKey = value => value.normalize('NFKC').toLowerCase().replace(/[\s_-]+/g, '');
  const root = { children: new Map(), pages: [] };
  for (const page of pages) {
    let branch = root;
    const path = pagePath(page); if (path.at(-1)?.toLocaleLowerCase() === page.title.toLocaleLowerCase()) path.pop();
    if ([page.projectId, projectName(page.projectId)].includes(path[0])) path.shift();
    for (const [position, name] of [projectName(page.projectId), ...path].entries()) { const key = position === 0 ? `project:${page.projectId}` : `folder:${folderKey(name)}`; if (!branch.children.has(key)) branch.children.set(key, { label: name, children: new Map(), pages: [] }); branch = branch.children.get(key); }
    branch.pages.push(page);
  }
  const count = branch => branch.pages.length + [...branch.children.values()].reduce((sum, child) => sum + count(child), 0);
  const containsSelection = branch => branch.pages.some(page => page.id === wiki.selected) || [...branch.children.values()].some(containsSelection);
  function appendBranch(parent, branch, depth) {
    for (const child of [...branch.children.values()].sort((a, b) => a.label.localeCompare(b.label))) { const folder = el('details'); folder.open = depth < 2 || Boolean(wiki.query) || containsSelection(child); const summary = el('summary', child.label); summary.append(el('span', String(count(child)), 'tree-count')); folder.append(summary); appendBranch(folder, child, depth + 1); parent.append(folder); }
    for (const page of [...branch.pages].sort((a, b) => a.title.localeCompare(b.title))) parent.append(pageButton(page));
  }
  appendBranch(tree, root, 0);
  if (!pages.length) tree.append(el('p', 'No matching pages.', 'muted'));
}
function renderOverview() {
  clearMedia();
  wiki.sequence++; wiki.controller?.abort(); $('#article').setAttribute('aria-busy', 'false');
  wiki.selected = ''; $('#page').hidden = true; $('#outline').hidden = true; const welcome = $('#welcome'); welcome.hidden = false; welcome.replaceChildren();
  const pages = filteredPages();
  welcome.append(el('h2', wiki.query ? 'Matching documentation' : 'Explore the documentation'));
  if (!pages.length) { welcome.append(el('p', wiki.index?.generatedAtUtc ? 'No pages match these filters. Choose another project or search term.' : 'The Wiki curator has not published its first generation yet. Documentation will appear here after a successful run.', 'wiki-empty')); return; }
  const groups = new Map(); for (const page of pages) { const key = projectName(page.projectId); if (!groups.has(key)) groups.set(key, []); groups.get(key).push(page); }
  const cards = el('div', undefined, 'wiki-overview');
  for (const [name, items] of groups) { const card = el('article', undefined, 'knowledge-card'); card.append(el('p', `${items.length} pages`, 'eyebrow'), el('h2', name)); for (const page of items.slice(0, 8)) { const button = pageButton(page); button.className = 'page-link'; card.append(button); } if (items.length > 8) { const more = el('button', `Browse all ${items.length} pages`); more.type = 'button'; more.addEventListener('click', () => { wiki.project = items[0].projectId; $('#project').value = wiki.project; renderDirectory(); renderOverview(); navigateUrl(); }); card.append(more); } cards.append(card); }
  welcome.append(cards);
  const coverage = wiki.index.coverage;
  if (coverage) {
    const included = coverage.considered ?? coverage.includedCount ?? coverage.coveredEntries ?? coverage.coveredCount ?? coverage.covered;
    const total = coverage.totalEntries ?? coverage.totalCount ?? coverage.inputCount ?? coverage.catalogEntries;
    if (total !== undefined) welcome.append(el('p', `Source coverage: ${included ?? total} of ${total} knowledge entries considered.${coverage.documented !== undefined ? ` ${coverage.documented} represented in documentation.` : ''}`, 'wiki-coverage'));
    if (coverage.chatArtifacts !== undefined) welcome.append(el('p', `Chat evidence: ${coverage.documentedArtifacts ?? coverage.chatArtifacts} of ${coverage.chatArtifacts} captured artifacts represented in documentation.`, 'wiki-coverage'));
    const pending = (coverage.unclassifiedEntries || []).filter(item => !wiki.project || item.projectId === wiki.project);
    if (pending.length) {
      const details = el('details', undefined, 'wiki-coverage'); details.append(el('summary', `${pending.length} entries awaiting classification`)); const list = el('ul');
      for (const entry of pending) { const item = el('li'), link = el('a', entry.id); link.href = `/knowledge?${new URLSearchParams({ id: entry.id, version: String(entry.version), projectId: entry.projectId })}`; item.append(link, el('span', ` — ${entry.reason}`)); list.append(item); }
      details.append(list); welcome.append(details);
    }
  }
}
function topicLink(id, available) {
  if (available !== true || typeof id !== 'string' || !/^[a-z0-9_-]+$/.test(id)) return null;
  return 'obsidian://open?vault=Agent%20Knowledge&file=' + encodeURIComponent('Published/Topics/' + id + '.md');
}
function renderPage(page, generatedAtUtc, obsidianAvailable) {
  clearMedia();
  const container = $('#page'); container.replaceChildren(); container.hidden = false; $('#welcome').hidden = true;
  const article = el('article', undefined, 'wiki-document'), breadcrumbs = el('nav', undefined, 'wiki-breadcrumbs'); breadcrumbs.setAttribute('aria-label', 'Breadcrumb');
  const home = el('a', 'Wiki'); home.href = '/wiki'; home.addEventListener('click', event => { event.preventDefault(); renderOverview(); renderDirectory(); navigateUrl(); }); breadcrumbs.append(home);
  const path = pagePath(page); if (![page.projectId, projectName(page.projectId)].includes(path[0])) path.unshift(projectName(page.projectId)); if (path.at(-1) === page.title) path.pop();
  for (const part of path) breadcrumbs.append(el('span', '/'), el('span', part));
  article.append(breadcrumbs, el('h1', page.title));
  const topic = topicLink(page.id, obsidianAvailable);
  if (topic) {
    const open = el('a', 'Open in Obsidian');
    open.href = topic;
    article.append(open);
  }
  const sources = page.sources || [], artifacts = page.artifacts || [], statuses = [...new Set(sources.map(source => source.status || 'unreviewed'))];
  const artifactLabel = artifacts.length === 1 ? '1 captured chat artifact' : `${artifacts.length} captured chat artifacts`;
  const meta = el('div', undefined, 'wiki-page-meta'); meta.append(el('span', `Generated ${date(generatedAtUtc || wiki.index.generatedAtUtc)}`), el('span', sources.length ? `${sources.length} Knowledge sources` : artifactLabel)); for (const status of statuses) meta.append(el('span', status, `state ${status}`)); article.append(meta);
  if (statuses.some(status => status !== 'verified')) article.append(el('p', 'This page includes material with different evidence states. Imported material, proposals and superseded decisions require the context of their original sources.', 'wiki-source-note'));
  const markdown = String(page.markdown || '').trimStart();
  const titleHeading = /^#\s+([^\r\n]+)\r?\n?/.exec(markdown);
  const readingText = titleHeading && titleHeading[1].trim() === page.title.trim() ? markdown.slice(titleHeading[0].length) : markdown;
  const allSources = [...sources, ...artifacts];
  for (const tag of page.tags || []) meta.append(el('span', tag, 'guide-tag'));
  if (page.requiresReview) article.append(el('p', 'Evidence changed. The previous overview is withheld pending review.', 'wiki-source-note'));
  const body = el('div', undefined, 'content'); const headings = WikiMarkdown.render(body, readingText, allSources); article.append(body);
  if (page.related?.length) {
    const links = el('nav', undefined, 'guide-links'); links.setAttribute('aria-label', 'Related guides');
    links.append(el('h2', 'Related guides'));
    for (const item of page.related) {
      const link = el('a', item.title); link.href = '/wiki?' + new URLSearchParams({id:item.id});
      links.append(link);
    }
    article.append(links);
  }
  if (page.media?.length) {
    const visuals = el('details', undefined, 'guide-fold'); visuals.append(el('summary', 'Screenshots and examples (' + page.media.length + ')'));
    appendMedia(visuals, page);
    article.append(visuals);
  }
  for (const chapter of page.chapters || []) {
    const part = el('details', undefined, 'guide-fold'); part.id = 'chapter-' + chapter.id;
    part.append(el('summary', chapter.title + ' · details and history'));
    const content = el('div', undefined, 'content');
    const fill = () => {
      if (content.hasChildNodes()) return;
      WikiMarkdown.render(content, chapter.detail, allSources);
      for (const h of content.querySelectorAll('[id]')) h.id = part.id + '-' + h.id;
    };
    part.addEventListener('toggle', () => { if (part.open) fill(); });
    part.append(content); article.append(part);
    if (wiki.selected === chapter.id && wiki.selected !== page.id) { part.open = true; fill(); }
  }
  const evidence = el('details', undefined, 'guide-fold');
  const sourceHeading = el('summary', 'Sources and evidence (' + allSources.length + ')'); sourceHeading.id = 'sources'; evidence.append(sourceHeading, el('p', sources.length ? 'Open a source to read the exact Knowledge Keeper version used for this page.' : 'This page is supported by immutable project-scoped chat artifacts, not verified Knowledge Keeper entries.', 'muted'));
  article.addEventListener('click', event => {
    const target = event.target.closest('a[href^="#source-"]');
    if (target) { evidence.open = true; const item = evidence.querySelector(target.hash); if (item?.tagName === 'DETAILS') item.open = true; }
  });
  const list = el('ol', undefined, 'wiki-source-list');
  sources.forEach((source, i) => { const item = el('li'); item.id = `source-${i + 1}`; const link = el('a', `[${i + 1}] ${source.title || source.id}`); link.href = `/knowledge?${new URLSearchParams({ projectId: source.projectId, id: source.id, version: String(source.version) })}`; item.append(link, el('span', source.status || 'unreviewed', `state ${source.status || 'unreviewed'}`), el('small', `${source.id} · version ${source.version} · ${projectName(source.projectId)}`), el('small', `Fingerprint: ${source.fingerprint}`)); list.append(item); });
  evidence.append(list);
  if (artifacts.length) {
    evidence.append(el('h2', 'Chat artifacts'), el('p', 'Published chat answers and documentation captured for this generation. These sources retain their original evidence state.', 'muted'));
    artifacts.forEach((artifact, index) => {
      const details = el('details', undefined, 'wiki-chat-artifact'); details.id = `source-${sources.length + index + 1}`;
      details.append(el('summary', `[${sources.length + index + 1}] ${artifact.title || artifact.artifactId}`), el('small', `${artifact.threadId} · ${date(artifact.capturedAt)} · SHA-256 ${artifact.sha256}`));
      const text = el('pre', artifact.text || 'Screenshot source; see the supporting visuals above.'); text.className = 'wiki-artifact-text'; details.append(text); evidence.append(details);
    });
  }
  article.append(evidence); container.append(article);
  if (wiki.selected !== page.id && page.oldIds?.includes(wiki.selected)) {
    const old = wiki.selected; wiki.selected = page.id; navigateUrl(page.id); renderDirectory();
    requestAnimationFrame(() => { if (article.isConnected) document.getElementById('chapter-' + old)?.scrollIntoView(); });
  }
  const toc = $('#toc'); toc.replaceChildren(); for (const heading of headings.filter(item => item.level <= 3)) { const link = el('a', heading.title); link.href = `#${heading.id}`; toc.append(link); } $('#outline').hidden = false;
}
async function openPage(id, focus = false) {
  clearMedia();
  const sequence = ++wiki.sequence; wiki.controller?.abort(); wiki.controller = new AbortController(); wiki.selected = id; renderDirectory(); navigateUrl(id);
  $('#welcome').hidden = true; $('#page').hidden = false; $('#page').replaceChildren(el('p', 'Loading documentation…', 'detail-loading')); $('#article').setAttribute('aria-busy', 'true'); $('#outline').hidden = true;
  try { const query = new URLSearchParams({ id }); if (wiki.project) query.set('projectId', wiki.project); const result = await api(`/api/wiki?${query}`, { signal: wiki.controller.signal }); if (sequence !== wiki.sequence) return; renderPage(result.page, result.generatedAtUtc, result.obsidianAvailable); if (focus) { $('#article').focus({ preventScroll: true }); $('#article').scrollIntoView({ block: 'start' }); } }
  catch (error) { if (error.name === 'AbortError' || sequence !== wiki.sequence) return; const message = el('div', undefined, 'wiki-error'); message.append(el('h2', 'Unable to open this page'), el('p', error.message)); const retry = el('button', 'Try again'); retry.type = 'button'; retry.addEventListener('click', () => { void openPage(id, true); }); message.append(retry); $('#page').replaceChildren(message); }
  finally { if (sequence === wiki.sequence) $('#article').setAttribute('aria-busy', 'false'); }
}
function renderRunStatus(index) {
  const run = index.run || {}, running = ['running', 'queued', 'processing'].includes(run.status);
  $('#notice').classList.toggle('wiki-run-active', running);
  const progress = run.phase === 'planning' && run.currentBatch ? ` Analyzing evidence group ${run.currentBatch}.` : run.phase === 'writing' && run.batchCount ? ` Writing feature ${run.currentBatch} of ${run.batchCount}.` : run.currentBatch && run.batchCount ? ` Processing source group ${run.currentBatch} of ${run.batchCount}.` : '';
  $('#notice').textContent = running ? `Wiki curator is ${run.status}.${progress}${index.generatedAtUtc ? ' The last published documentation remains available.' : ' Preparing the first documentation.'}` : run.status === 'failed' ? `The latest Wiki update failed. ${run.error || 'Use Refresh Wiki to check its status.'}` : index.generatedAtUtc ? `Published ${date(index.generatedAtUtc)} · ${(index.pages || []).length} documentation pages` : 'Awaiting the first successful Wiki generation.';
  const schedule = index.schedule; $('#schedule').textContent = schedule ? `${schedule.dayOfWeek || 'Friday'} · ${schedule.localTime || '18:00'} · ${schedule.timeZone || schedule.timeZoneId || 'Europe/Kyiv'}` : '';
  return running;
}
async function refresh() {
  const sequence = ++wiki.refreshSequence; $('#refresh').disabled = true; clearTimeout(wiki.timer);
  try {
    const previous = wiki.index?.edition || wiki.index?.generatedAtUtc; const index = await api('/api/wiki'); if (sequence !== wiki.refreshSequence) return;
    const projectAlias = index.projects?.find(p => p.aliases?.includes(wiki.project));
    if (projectAlias) wiki.project = projectAlias.id;
    wiki.index = index; const selector = $('#project'); selector.replaceChildren(el('option', 'All projects')); selector.firstChild.value = '';
    for (const project of index.projects || []) { const option = el('option', project.name); option.value = project.id; selector.append(option); } selector.value = wiki.project; if (selector.value !== wiki.project) wiki.project = '';
    const running = renderRunStatus(index); renderDirectory();
    if (wiki.selected && (index.pages || []).some(page => page.id === wiki.selected || page.oldIds?.includes(wiki.selected))) { if (previous !== (index.edition || index.generatedAtUtc) || !$('#page').hasChildNodes()) await openPage(wiki.selected); }
    else { wiki.sequence++; wiki.controller?.abort(); renderOverview(); navigateUrl(); }
    if (running) wiki.timer = setTimeout(() => { void refresh(); }, 15000);
  } catch (error) { if (sequence === wiki.refreshSequence) { $('#notice').textContent = `Wiki unavailable: ${error.message}. Use Refresh Wiki to retry.`; if (!wiki.index) $('#welcome').replaceChildren(el('p', 'Documentation could not be loaded.', 'wiki-error')); } }
  finally { if (sequence === wiki.refreshSequence) $('#refresh').disabled = false; }
}
const initial = new URLSearchParams(location.search); wiki.project = initial.get('projectId') || ''; wiki.selected = initial.get('id') || '';
$('#project').addEventListener('change', () => { wiki.project = $('#project').value; wiki.sequence++; wiki.controller?.abort(); renderOverview(); renderDirectory(); navigateUrl(); });
$('#query').addEventListener('input', () => { wiki.query = $('#query').value.trim(); renderDirectory(); if (!wiki.selected) renderOverview(); });
$('#refresh').addEventListener('click', () => { void refresh(); });
void refresh();
