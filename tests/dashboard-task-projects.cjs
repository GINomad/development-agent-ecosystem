const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const test = require('node:test');
const source = fs.readFileSync(process.argv[2] || require('node:path').join(__dirname, '../dashboard/app.js'), 'utf8');
function extract(name, async = false) {
  const start = source.indexOf(`${async ? 'async ' : ''}function ${name}(`);
  const end = source.indexOf('\n}', start) + 2;
  assert.ok(start >= 0 && end > start, `Missing ${name}`);
  return source.slice(start, end);
}
function element() {
  return {children: [], textContent: '', replaceChildren() {this.children=[];}, append(...nodes){this.children.push(...nodes);}, addEventListener(){}};
}
function fixture() {
  const list=element();
  const context=vm.createContext({
    projectPicker: {value:'planning-space'}, configuredProjects:[{id:'planning-space',name:'PlanningSpace'},{id:'lss',name:'Strive'}],
    selectedTaskId:null, taskFilter:'active', statusClass:x=>x, formatDate:x=>x,
    closeAgentLog(){}, renderEmptyTaskDetail(){},
    document:{querySelector:()=>list,createElement:element}
  });
  vm.runInContext(['statusClass','renderTaskBadge','taskNeedsAttention','renderTaskList'].map(name=>extract(name)).join('\n'),context);
  return {list,context};
}
const tasks=[
  {taskId:'task-1890164',projectId:'planning-space',projectName:'PlanningSpace',selector:'Excel audit',status:'running'},
  {taskId:'other-project',projectId:'lss',projectName:'Strive',selector:'LSS task',status:'running'},
  {taskId:'genuine-legacy',selector:'Unassigned historical task',status:'held'}
];

test('knowledge provenance link opens the task project from the API task envelope',async()=>{
  const f=fixture();let repositoryRefreshes=0;
  f.context.window={location:{search:'?taskId=other-project'}};
  f.context.URLSearchParams=URLSearchParams;
  f.context.api=async path=>{assert.equal(path,'/api/tasks/other-project');return {task:tasks[1]};};
  f.context.renderProjectRepositories=()=>{repositoryRefreshes++;};
  f.context.document.querySelectorAll=()=>[];
  f.context.log=message=>assert.fail(message);
  const start=source.indexOf('    const linkedTaskId =');
  const end=source.indexOf('    await loadTaskList();',start);
  assert.ok(start>=0&&end>start,'Missing knowledge task-link bootstrap');
  await vm.runInContext(`(async()=>{${source.slice(start,end)}})()`,f.context);
  assert.equal(f.context.projectPicker.value,'lss');
  assert.equal(f.context.selectedTaskId,'other-project');
  assert.equal(f.context.taskFilter,'all');
  assert.equal(repositoryRefreshes,1);
  f.context.renderTaskList(tasks);
  assert.equal(f.context.selectedTaskId,'other-project');
});
test('PlanningSpace card retains its configured display name and excludes LSS work',()=>{
  const f=fixture();f.context.renderTaskList(tasks);
  assert.deepEqual(f.list.children.map(button=>button.children[1].textContent),['[legacy project] Unassigned historical task','[PlanningSpace] Excel audit']);
  assert.equal(f.context.selectedTaskId,'genuine-legacy');
});
test('switching project removes PlanningSpace and retains genuinely unassigned history',()=>{
  const f=fixture();f.context.renderTaskList(tasks);f.context.projectPicker.value='lss';f.context.renderTaskList(tasks);
  assert.deepEqual(f.list.children.map(button=>button.children[1].textContent),['[legacy project] Unassigned historical task','[Strive] LSS task']);
  assert.equal(f.context.selectedTaskId,'genuine-legacy');
});
test('unknown persisted project keeps its identity instead of becoming legacy',()=>{
  const f=fixture();f.context.projectPicker.value='retired';f.context.renderTaskList([{taskId:'old',projectId:'retired',selector:'Historical',status:'held'}]);
  assert.equal(f.list.children[0].children[1].textContent,'[retired] Historical');
});

test('attention filter is scoped to the project and reports its complete attention count',()=>{
  const f=fixture();f.context.taskFilter='attention';f.context.renderTaskList(tasks);
  assert.deepEqual(f.list.children.map(button=>button.children[0].children[0].textContent),['genuine-legacy']);
  assert.equal(f.context.selectedTaskId,'genuine-legacy');
  assert.match(f.list.textContent,/1 task needs attention/);
});

test('attention prioritization preserves an explicit task selection and input array order',()=>{
  const f=fixture();f.context.selectedTaskId='task-1890164';f.context.renderTaskList(tasks);
  assert.equal(f.context.selectedTaskId,'task-1890164');
  assert.equal(tasks[0].taskId,'task-1890164');
});

test('an active task with questions needs attention, while completed task questions are historical',()=>{
  const f=fixture();
  assert.equal(f.context.taskNeedsAttention({status:'running',openQuestions:[{}]}),true);
  assert.equal(f.context.taskNeedsAttention({status:'completed',openQuestions:[{}]}),false);
  assert.equal(f.context.taskNeedsAttention({status:'waiting-for-input'}),true);
  assert.equal(f.context.taskNeedsAttention({status:'running'}),false);
});

test('task cards, detail badges and attention use the task display status without changing agent labels',()=>{
  const {context,list}=fixture();
  vm.runInContext(extract('agentStatusLabel'),context);
  for (const [status,displayStatus,label,attention] of [
    ['completed','waiting_for_merge','Waiting for Merge',false],
    ['interrupted','waiting_for_merge','Waiting for Merge',false],
    ['completed','closed','Closed',false],
    ['waiting_for_input','waiting_for_author','Waiting for Author',true],
    ['review_pending','waiting_for_author','Waiting for Author',true],
    ['failed','interrupted','Interrupted',true],
    ['failed','running','running',false],
    ['interrupted','handoff','handoff',false]
  ]) {
    const task={...tasks[0],status,activity:{displayStatus,label}};
    context.renderTaskList([task]);
    const button=list.children[0];
    const card=button.children[0].children[1];
    const detail=element();
    context.renderTaskBadge(detail,task,'task-status');
    assert.equal(button.className.includes('needs-attention'),attention,label);
    for (const badge of [card,detail]) {
      assert.equal(badge.textContent,label);
      assert.ok(badge.className.endsWith('status-'+displayStatus.replaceAll('_','-')));
      assert.equal(badge.title,'Persisted state · '+status);
    }
  }
  assert.equal(context.agentStatusLabel('completed'),'Completed');
  assert.equal(context.agentStatusLabel('failed'),'Failed');
  assert.equal(context.agentStatusLabel('waiting_for_input'),'Waiting for input');
});

test('empty attention filter clears the previous task detail',()=>{
  const f=fixture();f.context.taskFilter='attention';f.context.renderTaskList([tasks[0]]);
  assert.equal(f.context.selectedTaskId,null);
  assert.equal(f.list.textContent,'No tasks need attention in this project.');
});
test('stale list response cannot restore previous-project selection after revision changes',async()=>{
  let resolve;const renders=[];
  const context=vm.createContext({taskRefreshInFlight:false,taskRefreshPending:false,taskStateRevision:1,taskFilter:'active',selectedTaskId:null,schedulerState:{},
    api:()=>new Promise(r=>{resolve=r;}),document:{querySelector:()=>({textContent:''})},renderTaskList:items=>renders.push(items),loadTaskDetail:async()=>{},log(){}});
  vm.runInContext(extract('loadTaskList',true),context);
  const request=context.loadTaskList();context.taskStateRevision+=1;resolve({tasks});await request;
  assert.equal(renders.length,0);assert.equal(context.taskRefreshInFlight,false);
});

test('project picker change invalidates in-flight views and requests a fresh list',()=>{
  let handler; const calls=[];
  const context=vm.createContext({
    projectPicker:{addEventListener:(name,callback)=>{assert.equal(name,'change');handler=callback;}},
    taskStateRevision:7,selectedTaskId:'previous-project-task',
    renderProjectRepositories:()=>calls.push('repositories'),renderEmptyTaskDetail:()=>calls.push('clear-detail'),
    loadTaskList:async()=>calls.push('tasks'),loadInsights:async()=>calls.push('insights')
  });
  const start=source.indexOf("projectPicker.addEventListener('change', () => {");
  const end=source.indexOf('\n    });',start)+8;
  assert.ok(start>=0 && end>start);
  vm.runInContext(source.slice(start,end),context);handler();
  assert.equal(context.taskStateRevision,8);assert.equal(context.selectedTaskId,null);
  assert.deepEqual(calls,['repositories','clear-detail','tasks','insights']);
});
