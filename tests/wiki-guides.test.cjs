'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const {compile,lint,validateLead,validateDocument} = require('../scripts/Build-WikiGuides.cjs');
const source = {id:'kn-test',version:3,fingerprint:'abc',projectId:'new'};
const pages = ['new','legacy','separate'].map((projectId,i)=>({
  id:'page-'+i,projectId,title:'Page '+i,category:'Business/Accounts',
  markdown:'# Page '+i+'\n\n## Task\n\nCheck your balance. [kn-test v3]\n\n## Tech/Architecture\n\nHistory '+i+'\n\n## Sources\n- Reference',
  sources:[source],artifacts:[],media:[]
}));
const index = {projects:pages.map(({projectId})=>({id:projectId,name:projectId}))};
const lead = '## User flow\n\n1. Check account. [kn-test v3]\n\n\x60\x60\x60mermaid\nflowchart TD\nA[Account] --> B[Balance]\n\x60\x60\x60';
const plan = {projects:[{id:'new',name:'Current',aliases:['legacy']}], guides:[{title:'Balance',members:['page-0','page-1'],workflow:true,lead,tags:['A','B','C','D']}]};
test('Guides retain deep links, evidence, chapters and unrelated pages without changing inputs',()=>{
  const before=JSON.stringify(pages);
  const {projects,redirects,output}=compile(index,pages,plan);
  assert.deepEqual(projects.map(p=>p.name),['Current','separate']);
  assert.equal(redirects['page-1'],'page-0');
  assert.equal(output.length,2);
  assert.deepEqual(output[0].aliases,['Page 0','Page 1']);
  assert.equal(output[0].tags.length,3);
  assert.equal(output[0].sources.length,1);
  assert.equal(output[0].chapters.length,2);
  assert.ok(output[0].chapters[1].detail.includes('History 1'));
  assert.ok(!output[0].markdown.includes('History'));
  assert.equal(JSON.stringify(pages),before);
  assert.deepEqual(compile(index,pages,plan),compile(index,pages,plan));
});
test('Unrelated projects, repeated pages, version collisions and unsupported flows are rejected',()=>{
  for(const members of [['page-0','page-2'],['page-0','page-0']]){
    assert.throws(()=>compile(index,pages,{...plan,guides:[{members}]}),/Duplicate member/);
  }
  const changed=structuredClone(pages);
  changed[1].sources=[{...source,version:4}];
  assert.throws(()=>compile(index,changed,plan),/Conflicting/);
  assert.throws(()=>validateLead('Intro [kn-test v3]',[source],[],true),/numbered/);
  assert.throws(()=>lint(lead.replace(' --> ',' -- bad --> ')),/Unrenderable/);
  assert.throws(()=>lint(lead.replace('1.','-')),/Missing cited/);
  assert.doesNotThrow(()=>lint(lead));
});
test('A stale summary is withheld while evidence remains readable',()=>{
  const stale=compile(index,pages,{...plan,guides:[{...plan.guides[0],lead:lead.replace('v3','v2')}]}).output[0];
  assert.equal(stale.requiresReview,true);
  assert.ok(!stale.markdown.includes('v2'));
  assert.ok(stale.markdown.includes('Check your balance.'));
});
test('Legacy cited edges stay text-only with an accessible label',()=>{
  const diagram='flowchart TD\nA[Input] -->|"enables [kn-test v3]"| B[Result]';
  assert.equal(WikiMarkdown.parseFlowchart(diagram).edges[0].label,'enables [kn-test v3]');
  assert.equal(WikiMarkdown.parseFlowchart(diagram+'\nclick A "bad"'),null);
});
test('User flow checks numbering and evidence independently across subflows',()=>{
  const steps = '1. Start [kn-test v3]\n2. Submit [kn-test v3]';
  const other = '### Alternative\n\n1. Review [kn-test v3]\n2. Accept [kn-test v3]';
  const validate = body=>validateDocument({documentKind:'workflow',markdown:
    lead.replace('1. Check account. [kn-test v3]',body)+'\n\n## Exceptions\nUnknown\n\n## Sources\n- [kn-test v3]'},'Business');
  const both = steps+'\n\n'+other;
  assert.doesNotThrow(()=>validate(both));
  assert.doesNotThrow(()=>validate(both.replace('1. Review','3. Review').replace('2. Accept','4. Accept')));
  assert.throws(()=>validate(both.replace('### Alternative','Alternative')),/number/);
  assert.throws(()=>validate(both.replace('2. Accept','3. Accept')),/number/);
  assert.throws(()=>validate(both.replace('Review [kn-test v3]','Review')),/evidence/);
  assert.throws(()=>validate(steps+'\n~~~text\n### Example\n~~~\n1. Retry [kn-test v3]'),/number/);
  assert.throws(()=>validate('1. Start [kn-test v3]\n~~~text\n2. Example [kn-test v3]\n~~~'),/at least two/);
});
test('Future form output must include cited steps, fields, exceptions and a working diagram',()=>{
  const markdown = lead.replace('1. Check', '1. Open account. [kn-test v3]\n2. Check') +
    '\n\n## Fields\n|Field|Use|\n|---|---|\n|Balance|Read only [kn-test v3]|\n\n## Exceptions\nUnknown [kn-test v3]\n\n## Sources\n- [kn-test v3]';
  const validate = body=>validateDocument({documentKind:'form',markdown:body},'Business/Accounts');
  assert.doesNotThrow(()=>validate(markdown));
  for (const piece of ['## User flow','## Fields','2. Check','## Exceptions','## Sources',' --> ','Read only [kn-test v3]']) {
    assert.throws(()=>validate(markdown.replace(piece,'')),piece);
  }
  assert.throws(()=>validateDocument({markdown},'Business/Accounts'),/documentKind/);
  assert.throws(()=>validateDocument({markdown,documentKind:'reference'},'Business/Accounts'),/Business/);
  assert.throws(()=>validateDocument({markdown,documentKind:'scope'},'Business/Accounts'),/questions/);
});
