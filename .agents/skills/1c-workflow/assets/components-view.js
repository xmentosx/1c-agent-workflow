// The composition of the project, on its own page and inside the project panel.
function partsView(host,{api='',done,loaded=()=>{}}){
const KINDS={'onec-configuration':'Конфигурация 1С','onec-extension':'Расширение 1С','onec-processor':'Внешняя обработка','onec-report':'Внешний отчёт',web:'Веб-интерфейс',service:'Модуль'};
const SYNC={local:'Ни с чем отдельно',git:'С репозиторием Git','onec-storage':'С хранилищем 1С'};
const ONEC=['onec-extension','onec-processor','onec-report'],STORED=['onec-extension','onec-configuration'];
const PATHS={'onec-extension':'src/cfe/','onec-processor':'src/external/','onec-report':'src/external/'};
// Everything with a field of its own; the rest is edited as JSON in the detailed mode.
const OWN=['componentId','id','displayName','kind','path','paths','root','dependencies','appliesTo','sourceProvider','repository','ref'];
let st,parts,removed,edit=null,detailed=false,errors={},note='',busy='',review=null,stale=false;
const same=(x,y)=>JSON.stringify(x)===JSON.stringify(y),find=id=>parts.find(p=>p.id===id);
const usedBy=id=>parts.filter(p=>p.id!==id&&[...p.needs,...p.appliesTo].includes(id));
const reset=s=>{st=s;parts=s.parts.map(p=>({...p,was:structuredClone(p)}));removed=[];edit=null;review=null;errors={};note='';stale=false};
const kindOf=p=>KINDS[p.kind]||p.kind,changed=()=>parts.filter(p=>!p.was||Object.keys(diff(p)).length>1||p.storage.touched);
function diff(p){
 const o={componentId:p.id},w=p.was,put=(k,v,old)=>{if(!w||!same(v,old))if(w||v&&v.length!==0)o[k]=v&&v.length!==0?v:null};
 put('displayName',p.name===p.id&&!w?'':p.name,w&&w.name);if(!w)o.kind=p.kind;
 if(!w||!same(p.paths,w.paths))p.paths.length===1?o.path=p.paths[0]:o.paths=p.paths;
 put('dependencies',p.needs,w&&w.needs);put('appliesTo',p.appliesTo,w&&w.appliesTo);if(!w)o.sourceProvider=p.provider;
 put('repository',p.repository,w&&w.repository);put('ref',p.ref,w&&w.ref);
 const more=p.more||{},old=w&&w.more||{};for(const k of new Set([...Object.keys(more),...Object.keys(old)]))if(!same(more[k],old[k]))o[k]=k in more?more[k]:null;
 return o}
const request=()=>({components:parts.map(diff).filter((o,i)=>!parts[i].was||Object.keys(o).length>1),remove:removed.map(p=>p.id),expected:st.revision});
const storages=()=>parts.filter(p=>p.provider==='onec-storage'&&!p.main&&p.storage.touched).map(p=>({componentId:p.id,repositoryPath:p.storage.path,repositoryUser:p.storage.user,repositoryPassword:p.storage.password||'',keepPassword:!!p.storage.saved&&!p.storage.password}));
const inp=(k,label,v,o={})=>`<div class="f"><label for="${k}">${label}</label><input id="${k}" data-k="${k}" type="${o.type||'text'}" value="${esc(v)}" ${o.off?'disabled':''} ${o.ph?`placeholder="${esc(o.ph)}"`:''} autocomplete="off" spellcheck="false" ${errors[k]?'aria-invalid="true"':''} aria-describedby="${k}-e">${o.hint?`<small>${o.hint}</small>`:''}<span class="err" id="${k}-e">${esc(errors[k])}</span></div>`;
const pick=(k,items,on)=>items.length?`<div class="big">${items.map(p=>`<label class="opt"><input type="checkbox" data-list="${k}" value="${esc(p.id)}" ${on.includes(p.id)?'checked':''}><span><b>${esc(p.name)}</b><small>${esc(kindOf(p))}</small></span></label>`).join('')}</div>`:'<p>Пока не из чего выбирать.</p>';
// Column of a part: one to the right of everything it needs.
function columns(){const at={},depth=(id,trail)=>{if(id in at)return at[id];const p=find(id);if(!p||trail.includes(id))return 0;const n=[...p.needs,...p.appliesTo];return at[id]=n.length?1+Math.max(...n.map(x=>depth(x,[...trail,id]))):0};
 const cols=[];parts.forEach(p=>(cols[depth(p.id,[])]??=[]).push(p));return cols.filter(Boolean)}
const V={
 list:()=>`<h1>Из чего состоит проект</h1><div class="sec"><div class="map"><svg aria-hidden="true"></svg>${columns().map(c=>`<div class="col">${c.map(p=>`<button data-edit="${esc(p.id)}" class="${p.was?'':'new'}"><b>${esc(p.name)}</b><small>${esc(kindOf(p))}${p.main?', основная':''}</small>${[...p.needs,...p.appliesTo].length?`<small>Нужны: ${[...new Set([...p.appliesTo,...p.needs])].map(x=>esc((find(x)||{name:x}).name)).join(', ')}</small>`:''}</button>`).join('')}</div>`).join('')}</div>
 ${removed.length?`<p class="note">Будут убраны: ${removed.map(p=>esc(p.name)).join(', ')}. Файлы и базы останутся.</p>`:''}<small>Нажмите на часть, чтобы посмотреть или изменить её.</small></div>
 ${st.catalog.length?`<div class="sec"><h2>Добавить из каталога</h2><div class="big">${st.catalog.filter(c=>!find(c.id)).map(c=>`<button data-take="${esc(c.id)}" ${c.unavailable?'disabled':''}><b>${esc(c.name)}</b><small>${esc(c.unavailable||kindOf(c))}</small></button>`).join('')||'<p>Все части уже в проекте.</p>'}</div></div>`:''}${st.catalogMessage?`<p class="note">${esc(st.catalogMessage)}</p>`:''}
 <div class="acts"><button data-a="add">Добавить свою часть</button><button class="main" data-a="review" ${changed().length||removed.length?'':'disabled'}>Показать изменения</button>${api?'':'<button class="link push" data-a="cancel">Закрыть</button>'}</div>`,
 edit:()=>{const p=edit,fresh=!p.was,others=parts.filter(x=>x.id!==p.id),dep=ONEC.includes(p.kind);return `<h1>${fresh?'Новая часть':esc(p.name)}</h1>
 <div class="sec">${fresh?`<div class="f"><label for="kind">Что это</label><select id="kind" data-k="kind">${Object.entries(KINDS).map(([v,t])=>`<option value="${v}" ${p.kind===v?'selected':''}>${t}</option>`).join('')}</select></div>`:`<p>${esc(kindOf(p))}</p>`}
 <div class="two">${inp('name','Название',p.name)}${inp('id','Короткий код',p.id,{off:!fresh,hint:fresh?'Латиницей, потом не меняется':''})}</div>${inp('path','Папка в проекте',p.paths.join('; '),{hint:'Несколько папок через точку с запятой'})}</div>
 ${dep?`<div class="sec"><h2>С какой конфигурацией работает</h2>${pick('appliesTo',others.filter(x=>x.kind==='onec-configuration'),p.appliesTo)}<span class="err">${esc(errors.appliesTo)}</span></div>`:''}
 <div class="sec"><h2>Без чего не работает</h2>${pick('needs',others.filter(x=>!(dep&&x.kind==='onec-configuration')),p.needs)}</div>
 <div class="sec"><h2>С чем синхронизировать</h2><small>Сами исходники лежат в папке проекта.</small>${fresh?`<div class="big">${Object.entries(SYNC).filter(([k])=>k!=='onec-storage'||STORED.includes(p.kind)).map(([v,t])=>`<label class="opt"><input type="radio" name="provider" data-r="provider" value="${v}" ${p.provider===v?'checked':''}><span><b>${t}</b></span></label>`).join('')}</div>`:`<p><b>${SYNC[p.provider]||esc(p.provider)}</b></p><small>У готовой части это меняет агент отдельной командой: он сначала сверит исходники.</small>`}
 ${p.provider==='git'&&!p.main?`<div class="two">${inp('repository','Адрес репозитория',p.repository)}${inp('ref','Ветка или метка',p.ref)}</div>`:''}
 ${p.provider==='onec-storage'?p.main?'<small>Хранилище основной конфигурации задаётся вместе с базой.</small>':`${inp('storagePath','Адрес хранилища',p.storage.path)}<div class="two">${inp('storageUser','Пользователь хранилища',p.storage.user)}${inp('storagePassword','Пароль хранилища',p.storage.password,{type:'password',hint:p.storage.saved?'Сохранён. Заполните, чтобы заменить':''})}</div><small>${p.kind==='extension'?'Расширение должно быть уже подключено к хранилищу в рабочей базе. Изменения помещаются из ветки расширения.':'Помещать в него изменения пока нужно через Конфигуратор.'}</small>`:''}</div>
 <div class="sec"><label class="opt"><input type="checkbox" data-a="detailed" ${detailed?'checked':''}><span><b>Показать остальные поля</b><small>Команды сборки и проверки, версия, контур</small></span></label>${detailed?`<div class="f"><label for="more">Остальные поля, JSON</label><textarea id="more" data-k="more" spellcheck="false">${esc(p.moreText??JSON.stringify(p.more||{},null,2))}</textarea><span class="err">${esc(errors.more)}</span></div>`:''}</div>
 <div class="acts"><button data-a="back">Отмена</button><button class="main" data-a="keep">Готово</button>${!p.main?`<button class="link push" data-a="remove">Убрать из проекта</button>`:''}</div>`},
 review:()=>{const T={added:'Добавится',changed:'Изменится',removed:'Будет убрана','declared-existing':'Запишется явно'};return `<h1>Проверьте изменения</h1><div class="sec"><dl>${review.changes.filter(c=>c.change!=='unchanged').map(c=>`<dt>${T[c.change]||esc(c.change)}</dt><dd>${esc((find(c.componentId)||removed.find(p=>p.id===c.componentId)||{name:c.componentId}).name)}</dd>`).join('')}${storages().map(s=>`<dt>Хранилище</dt><dd>${esc(find(s.componentId).name)}</dd>`).join('')}</dl>
 ${removed.length?'<p class="note">Убирается только описание. Файлы и базы останутся.</p>':''}</div>${review.preparation.length?`<div class="sec"><h2>Что останется сделать</h2><ul>${review.preparation.map(x=>`<li>${esc((find(x.componentId)||{name:x.componentId}).name)}: ${({'sources-missing':'добавить исходники','infobase-missing':'подключить базу 1С','check-missing':'описать сборку или проверку'})[x.code]||esc(x.nextAction)}</li>`).join('')}</ul></div>`:''}
 <div class="acts"><button data-a="back">Назад</button><button class="main" data-a="save">Сохранить</button></div>`}};
function draw(){const v=edit?'edit':review?'review':'list';
 host.innerHTML=V[v]()+(note?`<div class="note bad" role="alert">${esc(note)}${stale?'<div class="acts"><button data-a="reload">Перечитать состав</button></div>':''}</div>`:'')+(busy?`<p class="note ok" role="status">${esc(busy)}</p>`:'');
 if(busy)host.querySelectorAll('button,input,select,textarea').forEach(x=>x.disabled=true);if(v==='list')lines()}
function lines(){const box=host.querySelector('.map'),svg=box&&box.querySelector('svg');if(!svg)return;svg.setAttribute('width',box.scrollWidth);svg.setAttribute('height',box.clientHeight);
 const at=id=>box.querySelector(`[data-edit="${CSS.escape(id)}"]`);let d='';
 for(const p of parts)for(const n of new Set([...p.needs,...p.appliesTo])){const f=at(n),t=at(p.id);if(!f||!t)continue;const x1=f.offsetLeft+f.offsetWidth,y1=f.offsetTop+f.offsetHeight/2,x2=t.offsetLeft,y2=t.offsetTop+t.offsetHeight/2,m=(x1+x2)/2;d+=`<path d="M${x1} ${y1}C${m} ${y1} ${m} ${y2} ${x2} ${y2}" fill="none" stroke="#8fb5b0" stroke-width="2"/>`}
 svg.innerHTML=d}
addEventListener('resize',()=>{if(st&&!edit&&!review)lines()});
const show=()=>{errors={};note='';draw();host.focus()};
const copy=p=>({...structuredClone(p),was:p.was});
function keep(){const p=edit;errors={};p.name=p.name.trim()||p.id;p.id=p.id.trim();
 if(!/^[A-Za-z0-9][A-Za-z0-9._\/-]{0,89}$/.test(p.id))errors.id='Латинские буквы, цифры, точка и дефис';
 if(!p.was&&parts.some(x=>x.id.toLowerCase()===p.id.toLowerCase()))errors.id='Такой код уже есть';
 if(!p.was&&removed.some(x=>x.id===p.id))errors.id='Часть с этим кодом убирается сейчас. Сначала сохраните изменения';
 if(!p.paths.length)errors.path='Укажите папку';
 if(ONEC.includes(p.kind)&&!p.appliesTo.length)errors.appliesTo='Выберите конфигурацию';
 if(p.provider==='onec-storage'&&!p.main&&(p.storage.touched||!p.was)){p.storage.touched=true;if(!p.storage.path)errors.storagePath='Укажите адрес';if(!p.storage.user)errors.storageUser='Укажите пользователя'}
 if(p.moreText!=null)try{const o=JSON.parse(p.moreText||'{}');if(!o||Array.isArray(o)||typeof o!=='object')throw 0;const own=Object.keys(o).filter(k=>OWN.includes(k));if(own.length)errors.more='Для этих полей есть место выше: '+own.join(', ');else{p.more=o;delete p.moreText}}catch{errors.more='Это не похоже на JSON-объект';detailed=true}
 if(Object.keys(errors).length){draw();host.querySelector('[aria-invalid]')?.focus();return}
 const i=parts.findIndex(x=>x.id===p.id);i<0?parts.push(p):parts[i]=p;edit=null;show()}
const blank=()=>({id:'',name:'',kind:'service',paths:[],needs:[],appliesTo:[],provider:'local',repository:'',ref:'',more:{},main:false,storage:{path:'',user:'',saved:false}});
host.addEventListener('input',e=>{const k=e.target.dataset.k,v=e.target.value;if(!k||!edit)return;
 if(k==='path')edit.paths=v.split(';').map(x=>x.trim()).filter(Boolean);else if(k==='more')edit.moreText=v;
 else if(k.startsWith('storage')){edit.storage[k.slice(7).toLowerCase()]=v;edit.storage.touched=true}
 else edit[k]=v});
host.addEventListener('change',e=>{const d=e.target.dataset,v=e.target.value;if(!edit)return;
 if(d.list)edit[d.list]=e.target.checked?[...edit[d.list],v]:edit[d.list].filter(x=>x!==v);
 if(d.r){edit.provider=v;draw()}
 if(d.k==='kind'){const c=parts.filter(p=>p.kind==='onec-configuration');edit.appliesTo=ONEC.includes(v)&&c.length===1?[c[0].id]:[];edit.needs=edit.needs.filter(x=>!(ONEC.includes(v)&&c.some(p=>p.id===x)));if(!STORED.includes(v)&&edit.provider==='onec-storage')edit.provider='local';if(!edit.paths.length&&PATHS[v])edit.paths=[PATHS[v]];draw()}
 if(d.a==='detailed'){detailed=e.target.checked;draw()}});
async function send(title,job){errors={};note='';busy=title;draw();try{await job()}catch(e){note=e.message;stale=/ITL_COMPONENT_SET_STALE/.test(note);if(stale)note='Состав проекта изменился, пока страница была открыта. Ничего не записано.'}finally{busy='';if(st)draw()}}
host.addEventListener('click',async e=>{const b=e.target.closest('button');if(!b)return;const x=b.dataset;
 if(x.edit){edit=copy(find(x.edit));detailed=false;show()}
 if(x.take){const all=[x.take];for(let i=0;i<all.length;i++){const c=st.catalog.find(q=>q.id===all[i]);if(!c)continue;if(c.unavailable){note=`${c.name}: ${c.unavailable}`;draw();return}for(const n of [...c.needs,...c.appliesTo])if(!find(n)&&!all.includes(n))all.push(n)}
  for(const id of all.reverse()){const c=st.catalog.find(q=>q.id===id);if(c&&!find(id)){removed=removed.filter(p=>p.id!==id);parts.push(structuredClone({...c,was:undefined}))}}show()}
 if(x.a==='add'){edit=blank();detailed=false;show()}
 if(x.a==='back'){edit=null;review=null;show()}
 if(x.a==='keep')keep();
 if(x.a==='remove'){const u=usedBy(edit.id);if(u.length){note='Сначала уберите или измените: '+u.map(p=>p.name).join(', ')+'. Им нужна эта часть.';draw();return}const p=find(edit.id);parts=parts.filter(q=>q!==p);if(p&&p.was)removed.push(p);edit=null;show()}
 if(x.a==='reload')send('Читаю состав…',async()=>reset(await call(api+'state')));
 if(x.a==='review')send('Проверяю…',async()=>{review=await call(api+'preview',{request:request(),repositories:storages()})});
 if(x.a==='save')send('Сохраняю…',async()=>{await call(api+'save',{request:request(),repositories:storages()});st=null;end('Состав проекта сохранён','Осталось закоммитить файл .agent-1c/project.json: попросите об этом агента. Вкладку можно закрыть.')});
 if(x.a==='cancel'&&(!(changed().length||removed.length)||confirm('Закрыть без сохранения?'))){try{await call(api+'cancel')}catch{}st=null;end('Страница закрыта','Состав проекта не изменён.')}});
const end=done;
(async()=>{try{reset(await call(api+'state'));loaded(st);draw()}catch(e){end('Не удалось открыть состав',e.message)}})();
return{dirty:()=>!!st&&(!!edit||changed().length>0||removed.length>0)}
}
