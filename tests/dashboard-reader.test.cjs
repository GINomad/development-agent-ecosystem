const test=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs');
const vm=require('node:vm');
const path=require('node:path');
const base=path.join(__dirname,'../dashboard');
class Element{
  constructor(tag){this.tagName=tag;this.children=[];this.value='';this.attributes={};this.hidden=false;this.text='';}
  set textContent(value){this.text=String(value??'');this.children=[];}
  get textContent(){return this.text+this.children.map(e=>e.textContent).join(' ');}
  append(...items){for(const item of items){item.parent=this;this.children.push(item);}}
  remove(){this.parent.children=this.parent.children.filter(e=>e!==this);}
  setAttribute(k,v){this.attributes[k]=v;}
  addEventListener(k,fn){this[k]=fn;}
}
function reader(){
  const source=fs.readFileSync(path.join(base,'knowledge.js'),'utf8');
  const context=vm.createContext({document:{createElement:tag=>new Element(tag)},onClick:(node,fn)=>{node.click=fn;return node;}});
  const begin=source.indexOf('function el('),end=source.indexOf('function onClick(');
  vm.runInContext(source.slice(begin,end)+source.slice(source.indexOf('function renderContent('),source.indexOf('let detailSequence')),context);
  return context;
}
test('meeting JSON becomes labelled sections and ordered requirements',()=>{
  const c=reader(),root=new Element('div');c.renderContent(root,JSON.stringify({requirements:[{title:'Payment evidence',statement:'Keep original evidence'}],verificationScenarios:['Check evidence']}));
  assert.match(root.textContent,/Requirements.*Payment evidence.*Keep original evidence.*Verification Scenarios/);
  assert.equal(root.children[0].tagName,'section');
  assert.equal(root.children[0].children[1].tagName,'ol');
});
test('human-readable content comes first, original fields remain available',()=>{
  const c=reader(),root=new Element('div');c.renderContent(root,JSON.stringify({taskId:'42',humanReadable:{overview:'Plain-language outcome'}}));
  assert.match(root.children[0].textContent,/Plain-language outcome/);
  assert.equal(root.children.at(-1).tagName,'details');assert.match(root.textContent,/42/);
});
test('imported markup stays text; malformed JSON remains readable',()=>{
  const c=reader(),root=new Element('div');c.renderContent(root,JSON.stringify({summary:'<img src=x onerror=alert(1)>'}));
  assert.match(root.textContent,/<img/);assert.equal(root.children[0].children[1].tagName,'p');
  c.renderContent(root,'[Unfinished text');assert.match(root.textContent,/Unfinished text/);
});
test('large arrays load in batches without losing later items',()=>{
  const c=reader(),root=new Element('div');c.renderStructured(root,Array.from({length:120},(_,i)=>`Item ${i}`));
  assert.equal(root.children[0].children.length,100);root.children[1].click();assert.equal(root.children[0].children.length,120);assert.equal(root.children.length,1);
});
test('structured title and id fields are retained rather than stringified or omitted',()=>{
  const c=reader(),root=new Element('div');c.renderStructured(root,{title:{text:'Recorded title'},id:{source:'Meeting 42'}});
  assert.match(root.textContent,/Recorded title/);assert.match(root.textContent,/Meeting 42/);
});
test('global loading status tracks concurrent requests and clears after errors',async()=>{
  const pending=[],elements={};const body=new Element('body');body.append=e=>{elements['#'+e.id]=e;};
  const context=vm.createContext({document:{body,createElement:t=>new Element(t),querySelector:s=>elements[s]},fetch:()=>new Promise(resolve=>pending.push(resolve))});
  vm.runInContext(fs.readFileSync(path.join(base,'api-client.js'),'utf8'),context);
  const api=context.createDashboardApi('test'),a=api('/a'),b=api('/b');assert.equal(elements['#requestProgress'].hidden,false);
  pending[0]({ok:true,json:async()=>({})});await a;assert.equal(elements['#requestProgress'].hidden,false);
  pending[1]({ok:false,status:500,json:async()=>({error:'Expected failure'})});await assert.rejects(b,/Expected failure/);assert.equal(elements['#requestProgress'].hidden,true);
});
