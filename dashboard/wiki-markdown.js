'use strict';
// A deliberately small, DOM-only Markdown reader. Source HTML never becomes markup.
globalThis.WikiMarkdown = (() => {
  const node = (tag, text) => { const result = document.createElement(tag); if (text !== undefined) result.textContent = text; return result; };
  function safeLink(value) {
    if (/^#[\w-]+$/.test(value) || /^\/(?:knowledge|wiki)(?:\?|$)/.test(value)) return value;
    try { const url = new URL(value); return ['https:', 'http:'].includes(url.protocol) ? url.href : null; } catch { return null; }
  }
  function inline(target, text, sources = [], depth = 0) {
    if (depth > 6) { target.append(node('span', text)); return; }
    const pattern = /(`[^`\n]+`|\*\*[^*\n]+\*\*|\*[^*\n]+\*|\[[^\]\n]+\]\([^\s)]+\)|\[(?:kn-[a-zA-Z0-9_-]+(?: v\d+)?|chat-[a-f0-9]+ sha256:[a-f0-9]{12,64}|\d+)\])/g;
    let offset = 0;
    for (const match of text.matchAll(pattern)) {
      if (match.index > offset) target.append(node('span', text.slice(offset, match.index)));
      const token = match[0];
      if (token.startsWith('`')) target.append(node('code', token.slice(1, -1)));
      else if (token.startsWith('**') || token.startsWith('*')) { const width = token.startsWith('**') ? 2 : 1; const emphasis = node(width === 2 ? 'strong' : 'em'); inline(emphasis, token.slice(width, -width), sources, depth + 1); target.append(emphasis); }
      else {
        const link = /^\[([^\]]+)\]\(([^)]+)\)$/.exec(token);
        const key = token.slice(1, -1), citation = /^(kn-[a-zA-Z0-9_-]+)(?: v(\d+))?$/.exec(key), artifact = /^(chat-[a-f0-9]+) sha256:([a-f0-9]{12,64})$/.exec(key);
        const index = /^\d+$/.test(key) ? Number(key) - 1 : sources.findIndex(source => artifact ? source.artifactId === artifact[1] && String(source.sha256 || '').startsWith(artifact[2]) : source.id === citation?.[1] && (!citation?.[2] || Number(source.version) === Number(citation[2])));
        const href = link ? safeLink(link[2]) : index >= 0 && index < sources.length ? `#source-${index + 1}` : null;
        if (href) {
          const anchor = node('a', link ? link[1] : `[${index + 1}]`); anchor.href = href;
          if (!link && sources[index]) { const source = sources[index]; const description = `Source ${index + 1}: ${source.title || source.id || source.artifactId}${source.version ? `, version ${source.version}` : ''}`; anchor.setAttribute('title', description); anchor.setAttribute('aria-label', description); }
          if (/^https?:/.test(href)) { anchor.target = '_blank'; anchor.rel = 'noreferrer noopener'; } target.append(anchor);
        }
        else target.append(node('span', token));
      }
      offset = match.index + token.length;
    }
    if (offset < text.length) target.append(node('span', text.slice(offset)));
  }
  function parseFlowchart(text) {
    const nodes = new Map(), edges = [];
    const lines = text.trim().split(/\r?\n/);
    if (!/^(?:flowchart|graph)\s+(?:TD|TB|LR|RL|BT)\s*;?$/.test(lines.shift()?.trim() || '')) return null;
    function readNode(value) {
      const match = /^([A-Za-z][\w-]*)(?:\["?([^\[\]]*?)"?\]|\("?([^()]*?)"?\))?$/.exec(value.trim());
      if (!match) return null;
      const label = (match[2] ?? match[3] ?? nodes.get(match[1]) ?? match[1]).replace(/^"|"$/g, '');
      if (label.length > 180) return null;
      nodes.set(match[1], label); return match[1];
    }
    for (const raw of lines) {
      const line = raw.trim().replace(/;$/, ''); if (!line || line.startsWith('%%')) continue;
      // Older Wiki editions attached versioned evidence to arrow labels.
      // Treat the label as text only. No directives, HTML, handlers or styles.
      const labels = [];
      const plain = line.replace(/-->\s*\|"([^"<>|\n]{1,280})"\|/g, (_,label) => {
        labels.push(label); return '-->';
      });
      const segments = plain.split(/\s*-->\s*/);
      if (labels.length && segments.length !== 2) return null;
      if (segments.length > 1) {
        const ids = segments.map(readNode); if (ids.some(id => !id)) return null;
        for (let i = 1; i < ids.length; i++) edges.push({ from: ids[i - 1], to: ids[i], label: labels[0] || '' });
      } else if (!readNode(line)) return null;
      if (nodes.size > 60 || edges.length > 120) return null;
    }
    return nodes.size ? { nodes: [...nodes].map(([id, label]) => ({ id, label })), edges } : null;
  }
  function diagram(target, text) {
    const graph = parseFlowchart(text); if (!graph) return false;
    const ns = 'http://www.w3.org/2000/svg';
    const svgNode = (tag, attributes = {}, label) => { const element = document.createElementNS(ns, tag); for (const [key, value] of Object.entries(attributes)) element.setAttribute(key, String(value)); if (label !== undefined) element.textContent = label; return element; };
    const positions = new Map(), layers = new Map();
    for (const item of graph.nodes) layers.set(item.id, 0);
    // Bounded relaxation handles ordinary DAGs; cycles use a simple ordered layout.
    let changed = false;
    for (let pass = 0; pass < graph.nodes.length; pass++) { changed = false; for (const edge of graph.edges) if (layers.get(edge.to) <= layers.get(edge.from)) { layers.set(edge.to, layers.get(edge.from) + 1); changed = true; } if (!changed) break; }
    if (changed) graph.nodes.forEach((item, i) => layers.set(item.id, i));
    const rows = new Map(); for (const item of graph.nodes) { const level = layers.get(item.id); if (!rows.has(level)) rows.set(level, []); rows.get(level).push(item); }
    const width = Math.max(300, ...[...rows.values()].map(items => items.length * 190)), height = rows.size * 110 + 30;
    [...rows].sort((a, b) => a[0] - b[0]).forEach(([, items], row) => items.forEach((item, i) => positions.set(item.id, { x: width * (i + .5) / items.length, y: row * 110 + 25 })));
    const figure = node('figure'); figure.className = 'wiki-flowchart'; const svg = svgNode('svg', { viewBox: `0 0 ${width} ${height}`, role: 'img', 'aria-label': 'Knowledge relationship diagram. A text description and source are available below.' });
    for (const edge of graph.edges) {
      const a = positions.get(edge.from), b = positions.get(edge.to); const end = b.y - 5, bend = (a.y + 62 + end) / 2;
      svg.append(svgNode('path', { d: `M ${a.x} ${a.y + 62} C ${a.x} ${bend}, ${b.x} ${bend}, ${b.x} ${end}` }), svgNode('polygon', { points: `${b.x - 4},${end - 6} ${b.x + 4},${end - 6} ${b.x},${end}` }));
    }
    for (const item of graph.nodes) {
      const pos = positions.get(item.id); svg.append(svgNode('rect', { x: pos.x - 88, y: pos.y, width: 176, height: 62, rx: 8 }));
      const words = item.label.match(/.{1,20}(?:\s|$)|.{1,20}/g) || [item.label]; const textNode = svgNode('text', { x: pos.x, y: pos.y + 36 - 8 * (Math.min(words.length,3) - 1), 'text-anchor': 'middle' });
      words.slice(0, 3).forEach((word, i) => textNode.append(svgNode('tspan', { x: pos.x, dy: i ? 16 : 0 }, word.trim()))); svg.append(textNode);
    }
    figure.append(svg); const description = graph.edges.map(edge => `${graph.nodes.find(item => item.id === edge.from).label} → ${graph.nodes.find(item => item.id === edge.to).label}${edge.label ? ' (' + edge.label + ')' : ''}`).join('; ');
    figure.append(node('figcaption', description || graph.nodes.map(item => item.label).join('; ')));
    const details = node('details'); details.append(node('summary', 'Diagram source')); const pre = node('pre'); pre.append(node('code', text)); details.append(pre); figure.append(details); target.append(figure); return true;
  }
  function render(target, markdown, sources = []) {
    const headings = [], lines = String(markdown || '').replace(/\r/g, '').split('\n');
    const tableRow = line => line.trim().replace(/^\|/, '').replace(/\|$/, '').split(/(?<!\\)\|/).map(cell => cell.trim().replace(/\\\|/g, '|'));
    for (let i = 0; i < lines.length;) {
      const line = lines[i];
      if (!line.trim()) { i++; continue; }
      const fence = /^\s*```([\w-]*)\s*$/.exec(line);
      if (fence) { let content = ''; i++; while (i < lines.length && !/^\s*```\s*$/.test(lines[i])) content += `${lines[i++]}\n`; i++; if (fence[1] !== 'mermaid' || !diagram(target, content)) { const pre = node('pre'); pre.append(node('code', content.trimEnd())); target.append(pre); } continue; }
      const heading = /^(#{1,6})\s+(.+?)\s*#*\s*$/.exec(line);
      if (heading) { const level = Math.max(2, heading[1].length); const title = node(`h${level}`); title.id = `section-${headings.length + 1}`; inline(title, heading[2], sources); target.append(title); headings.push({ id: title.id, title: title.textContent, level }); i++; continue; }
      if (i + 1 < lines.length && line.includes('|') && /^\s*\|?\s*:?-{3,}:?\s*(?:\|\s*:?-{3,}:?\s*)+\|?\s*$/.test(lines[i + 1])) {
        const wrap = node('div'); wrap.className = 'table-scroll'; const table = node('table'), head = node('thead'), header = node('tr');
        for (const cell of tableRow(line)) { const th = node('th'); th.setAttribute('scope', 'col'); inline(th, cell, sources); header.append(th); } head.append(header); table.append(head); i += 2;
        const body = node('tbody'); while (i < lines.length && lines[i].includes('|') && lines[i].trim()) { const tr = node('tr'); for (const cell of tableRow(lines[i++])) { const td = node('td'); inline(td, cell, sources); tr.append(td); } body.append(tr); } table.append(body); wrap.append(table); target.append(wrap); continue;
      }
      const listItem = /^(\s*)([-*+] |\d+[.)] )(.+)$/.exec(line);
      if (listItem) {
        const lists = []; while (i < lines.length) {
          const item = /^(\s*)([-*+] |\d+[.)] )(.+)$/.exec(lines[i]); if (!item) break;
          const indent = item[1].length, kind = /^\d/.test(item[2]) ? 'ol' : 'ul';
          while (lists.length && (lists.at(-1).indent > indent || (lists.at(-1).indent === indent && lists.at(-1).kind !== kind))) lists.pop();
          if (!lists.length || lists.at(-1).indent < indent) { const list = node(kind); (lists.at(-1)?.last || target).append(list); lists.push({ indent, kind, list, last: null }); }
          const li = node('li'); inline(li, item[3], sources); lists.at(-1).list.append(li); lists.at(-1).last = li; i++;
        } continue;
      }
      if (/^>\s?/.test(line)) { const quote = node('blockquote'); const parts = []; while (i < lines.length && /^>\s?/.test(lines[i])) parts.push(lines[i++].replace(/^>\s?/, '')); render(quote, parts.join('\n'), sources); target.append(quote); continue; }
      if (/^\s*(?:---+|\*\*\*+)\s*$/.test(line)) { target.append(node('hr')); i++; continue; }
      const paragraph = node('p'), parts = [line]; i++;
      while (i < lines.length && lines[i].trim() && !/^(?:#{1,6}\s|\s*```|\s*[-*+] |\s*\d+[.)] |>)/.test(lines[i]) && !(i + 1 < lines.length && lines[i].includes('|') && /^\s*\|?\s*:?-{3,}/.test(lines[i + 1]))) parts.push(lines[i++]);
      inline(paragraph, parts.join('\n'), sources); target.append(paragraph);
    }
    return headings;
  }
  return { render, inline, safeLink, parseFlowchart };
})();
