'use strict';
// Archive decoding is local. Emit only metadata and published assistant answers;
// never pass developer prompts, tool outputs or private reasoning to the curator.
const fs = require('node:fs');
const zlib = require('node:zlib');
const path = require('node:path');
const file = process.argv[2];
const emit = value => process.stdout.write(JSON.stringify(value).replace(/[^\x00-\x7F]/g, character => '\\u' + character.charCodeAt(0).toString(16).padStart(4, '0')) + '\n');
const encode = value => JSON.stringify(value).replace(/[^\x00-\x7F]/g, character => '\\u' + character.charCodeAt(0).toString(16).padStart(4, '0')) + '\n';
function published(decoded, output) {
for (const line of decoded.split('\n')) {
  let event; try { event = JSON.parse(line); } catch { continue; }
  if (event.type === 'session_meta') {
    const { id, session_id, cwd, source, thread_source } = event.payload || {};
    output({ type: 'session_meta', payload: { id, session_id, cwd, source, thread_source } });
  } else if (event.type === 'response_item' && event.payload?.type === 'message' && event.payload.role === 'assistant' && event.payload.phase === 'final_answer') {
    output(event);
  }
}
}
function decode(archive) {
  if (!archive.endsWith('.jsonl.zst')) throw new Error('Expected a local chat archive');
  if (fs.statSync(archive).size > 64 * 1024 * 1024) throw new Error('Chat archive exceeds compressed size limit');
  return zlib.zstdDecompressSync(fs.readFileSync(archive), { maxOutputLength: 128 * 1024 * 1024 }).toString('utf8');
}
async function scan() {
  const input = JSON.parse(fs.readFileSync(process.argv[3], 'utf8').replace(/^\uFEFF/, ''));
  if (input.archives.length > (input.maxArchiveCount || 10000)) throw new Error('Chat archive scan count budget exceeded');
  fs.mkdirSync(input.outputRoot, { recursive: true }); let matched = 0, decodedBytes = 0, publishedBytes = 0;
  const contained = (candidate, root) => { const relative = path.relative(path.resolve(root), path.resolve(candidate)); return !relative.startsWith('..' + path.sep) && relative !== '..' && !path.isAbsolute(relative); };
  const relevant = meta => meta && /^[a-f0-9-]{36}$/.test(meta.id || meta.session_id || '') && (!meta.thread_source || meta.thread_source === 'user') && !meta.source?.subagent && !(typeof meta.source === 'string' && /guardian|subagent/i.test(meta.source)) && input.projects.some(project => (project.threadIds || []).includes(meta.id || meta.session_id) || (project.workspaceRoots || []).some(root => meta.cwd && contained(meta.cwd, root)));
  for (const archive of input.archives) {
    const source = fs.createReadStream(archive), decoder = zlib.createZstdDecompress(); source.pipe(decoder);
    let header = Buffer.alloc(0), meta, selected = false, total = 0; const chunks = [];
    try {
      for await (const chunk of decoder) {
        decodedBytes += chunk.length;
        if (decodedBytes > (input.maxDecodedBytes || 16 * 1024 ** 3)) throw new Error('Chat archive decoded-byte budget exceeded');
        if (!meta) {
          header = Buffer.concat([header, chunk]); const newline = header.indexOf(10);
          if (newline < 0) { if (header.length > 1024 ** 2) throw new Error('Chat archive metadata exceeds limit'); continue; }
          try { meta = JSON.parse(header.subarray(0, newline).toString('utf8')).payload; } catch { throw new Error('Chat archive metadata is invalid'); }
          selected = relevant(meta); if (!selected) break;
          chunks.push(header); total = header.length;
        } else { chunks.push(chunk); total += chunk.length; }
        if (total > 128 * 1024 ** 2) throw new Error('Project chat archive exceeds decoded size limit');
      }
    } finally { source.destroy(); decoder.destroy(); }
    if (!selected) continue;
    const decoded = Buffer.concat(chunks).toString('utf8');
    const output = [];
    published(decoded, value => output.push(encode(value)));
    const content = output.join(''); publishedBytes += Buffer.byteLength(content);
    if (publishedBytes > (input.maxPublishedBytes || 128 * 1024 ** 2)) throw new Error('Chat archive published-evidence budget exceeded');
    fs.writeFileSync(path.join(input.outputRoot, (meta.id || meta.session_id) + '.jsonl'), content); matched++;
  }
  process.stdout.write(JSON.stringify({ matched }));
}
if (file === '--scan') scan().catch(error => { process.stderr.write(error.message + '\n'); process.exitCode = 1; });
else published(decode(file), emit);
