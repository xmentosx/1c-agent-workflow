const $=s=>document.querySelector(s),esc=s=>String(s??'').replace(/[&<>"']/g,c=>'&#'+c.charCodeAt()+';');
async function call(path,body={}){
 let r;try{r=await fetch('/api/'+path,{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(body)})}
 catch{throw Error('Страница уже закрыта. Запустите её ещё раз.')}
 const text=await r.text(),v=text?JSON.parse(text):{};if(!r.ok)throw Error(v.error||'Страница не ответила.');return v}
