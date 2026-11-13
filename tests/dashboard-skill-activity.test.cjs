const assert=require('node:assert/strict');
const test=require('node:test');
const fs=require('node:fs');
const path=require('node:path');
const vm=require('node:vm');
function fixture(){
 const source=fs.readFileSync(path.join(__dirname,'../dashboard/analytics.js'),'utf8');
 const elements=Object.fromEntries(['skillSummary','skillSearch','skillSort','skillCount','skillsByUsage','skillMore'].map(id=>['#'+id,{value:id==='skillSort'?'selected':'',innerHTML:'',textContent:''}]));
 const context=vm.createContext({document:{querySelector:id=>elements[id]}});
 vm.runInContext(source.slice(source.indexOf('const format ='),source.indexOf('function render(result)')),context);
 return {context,elements};
}
const records=[{sourceKind:'skill',sourceId:'A',selected:3,read:1,agents:['developer']},{sourceKind:'skill',sourceId:'B',selected:1,read:8,agents:['reviewer']},{sourceKind:'knowledge',sourceId:'Not a skill',selected:100,read:100}];
test('selection and reading counts stay distinct and exclude non-skill sources',()=>{
 const {context}=fixture(),data=context.summarizeSkillActivity(records);
 assert.equal(data.selected,4);assert.equal(data.read,9);assert.equal(data.items.length,2);assert.equal(data.items[0].share,.75);
});
test('legacy project-skill aliases merge by skill ID and deduplicate agents',()=>{
 const {context}=fixture(),data=context.summarizeSkillActivity([records[0],{sourceKind:'project-skill',sourceId:'A',selected:2,read:3,agents:['developer','reviewer']}]);
 assert.equal(data.items.length,1);assert.equal(data.items[0].selected,5);assert.equal(data.items[0].read,4);assert.equal(data.items[0].agents.length,2);
});
test('search preserves share denominator and changing project data clears previous records',()=>{
 const {context,elements}=fixture();context.renderSkillActivity(records);elements['#skillSearch'].value='B';context.renderSkillActivity();
 assert.match(elements['#skillsByUsage'].innerHTML,/25.0%/);assert.doesNotMatch(elements['#skillsByUsage'].innerHTML,/<td>A<\/td>/);
 context.renderSkillActivity([]);assert.match(elements['#skillSummary'].innerHTML,/>0</);assert.match(elements['#skillsByUsage'].innerHTML,/No skills match/);
});
test('ranking can switch from selections to recorded reads without changing totals',()=>{
 const {context,elements}=fixture();context.renderSkillActivity(records);let html=elements['#skillsByUsage'].innerHTML;assert.ok(html.indexOf('<td>A</td>')<html.indexOf('<td>B</td>'));
 elements['#skillSort'].value='read';context.renderSkillActivity();html=elements['#skillsByUsage'].innerHTML;assert.ok(html.indexOf('<td>B</td>')<html.indexOf('<td>A</td>'));
});
test('zero selections have a finite share and malformed counters cannot produce NaN',()=>{
 const {context}=fixture(),data=context.summarizeSkillActivity([{sourceKind:'skill',sourceId:'read-only',selected:-3,read:'invalid'}]);assert.equal(data.items[0].share,0);assert.equal(data.selected,0);assert.equal(data.read,0);
});
test('skill and agent names render as escaped text',()=>{
 const {context,elements}=fixture();context.renderSkillActivity([{sourceKind:'skill',sourceId:'<img onerror=alert(1)>',selected:1,agents:['<script>']}]);
 assert.doesNotMatch(elements['#skillsByUsage'].innerHTML,/<img|<script>/);assert.match(elements['#skillsByUsage'].innerHTML,/&lt;img/);
});
test('initial list is bounded and search includes skills beyond the first page',()=>{
 const {context,elements}=fixture();context.renderSkillActivity(Array.from({length:25},(_,i)=>({sourceKind:'skill',sourceId:`skill-${i}`,selected:25-i})));
 assert.equal((elements['#skillsByUsage'].innerHTML.match(/<meter/g)||[]).length,10);assert.equal(elements['#skillMore'].hidden,false);
 elements['#skillSearch'].value='skill-24';context.renderSkillActivity();assert.match(elements['#skillsByUsage'].innerHTML,/skill-24/);assert.equal(elements['#skillMore'].hidden,true);
});
