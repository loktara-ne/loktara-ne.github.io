/* Guide de Pédiatrie — cache pour un chargement rapide et l'accès hors ligne */
const V="gp-20261231152012";
const CORE=["./","index.html","a.js?v=20261231152012","data/croissance.json","manifest.json","icon-168.webp","icon-192.png","apple-touch-icon.png","favicon-32.png","config.js","vendor/supabase.js","fonts/manrope-latin-wght-normal.woff2","fonts/sora-latin-wght-normal.woff2"];
/* Empreintes des fichiers (écrites à la construction) : ce qui n'a pas changé est repris de l'ancienne copie, sans téléchargement */
const S={"data/croissance.json":"32e65055ba","icon-168.webp":"d57bc991a7","icon-192.png":"c6bdc8bc82","apple-touch-icon.png":"623d39195c","favicon-32.png":"aee2e6e669","vendor/supabase.js":"8816af04d9","fonts/manrope-latin-wght-normal.woff2":"a30ddcd349","fonts/sora-latin-wght-normal.woff2":"fa26406eed"};
const M=["mods/affiche.js?v=bbcdf3792b","mods/analyse.js?v=fb7688c4a2","mods/avis.js?v=7d51f59707","mods/cames.js?v=57e3288ed2","mods/diag.js?v=29e0dcf529","mods/dossier.js?v=6a710efc02","mods/garde.js?v=79045f8874","mods/install.js?v=959a57eb0f","mods/notes.js?v=aaf36aa6b1","mods/pres.js?v=09c7dd9437","mods/pro.js?v=f455bc9ff7","mods/sante.js?v=afddc95bb9","mods/trouver.js?v=f9f651cb58"];
async function anciennes(){for(const k of await caches.keys()){if(k===V)continue;const m=await(await caches.open(k)).match("__empreintes");if(m)try{return await m.json()}catch(x){}}return {}}
async function installer(){const c=await caches.open(V),old=await anciennes();
 await Promise.all(CORE.map(async u=>{let m=null;if(u.startsWith("a.js")||(S[u]&&old[u]===S[u]))m=await caches.match(u);
  if(!m){m=await fetch(new Request(u,{cache:"reload"}));if(!m.ok)throw new Error(u)}await c.put(u,m)}));
 for(const u of M){const m=await caches.match(u);if(m)await c.put(u,m)}
 await c.put("__empreintes",new Response(JSON.stringify(S),{headers:{"Content-Type":"application/json"}}))}
self.addEventListener("install",e=>{e.waitUntil(installer().then(()=>self.skipWaiting()))});
self.addEventListener("activate",e=>{e.waitUntil(caches.keys().then(k=>Promise.all(k.filter(x=>x!==V).map(x=>caches.delete(x)))).then(()=>self.clients.claim()))});
self.addEventListener("fetch",e=>{const r=e.request;if(r.method!=="GET")return;const u=new URL(r.url);if(u.pathname.endsWith("version.json"))return;
 if(u.origin!==self.location.origin)return;
 if(u.searchParams.has("maj")||r.cache==="reload")return; // téléchargement explicite d'une mise à jour : toujours le réseau // serveurs de données, PubMed… : jamais mis en cache
 if(/^\/(auth|data|admin|health|avis|contenu|paquet)(\/|$)/.test(u.pathname)||u.pathname.includes("/paquet/"))return; // API du serveur local
 /* les autres pages du site (ex. confidentialite.html) ne doivent jamais remplacer l'application en cache */
 const nav=r.mode==="navigate"&&(u.pathname.endsWith("/")||u.pathname.endsWith("index.html"));
 if(r.mode==="navigate"&&!nav){e.respondWith(fetch(r).then(res=>{if(res.ok){const cl=res.clone();caches.open(V).then(c=>c.put(r,cl))}return res}).catch(()=>caches.match(r,{ignoreSearch:true}).then(m=>m||caches.match("index.html"))));return}
 const isPage=nav||u.pathname.endsWith("index.html")||u.pathname.endsWith(".json")||u.pathname.endsWith("config.js");
 if(isPage){ // copie locale d'abord (ouverture instantanée), mise à jour en arrière-plan pour la prochaine ouverture
  const key=nav?"index.html":r;
  e.respondWith(caches.open(V).then(async c=>{const m=await c.match(key,{ignoreSearch:true})||(nav?await c.match("./"):null);
   const net=fetch(nav?new Request(r.url,{cache:"no-cache",credentials:"same-origin"}):r).then(res=>{if(res&&res.ok)c.put(key,res.clone());return res}).catch(()=>null);
   if(m){e.waitUntil(net);return m}const n=await net;return n||c.match("index.html")}));return}
 e.respondWith(caches.match(r).then(m=>m||fetch(r).then(res=>{if(res.ok||res.type==="opaque"){const cl=res.clone();caches.open(V).then(c=>c.put(r,cl))}return res})));
});
/* Notifications push (Avis, Où trouver) : le message est chiffré de bout en bout jusqu'au téléphone.
   Pastille : n = non lus connus par l'application, k = reçus depuis, un par question */
const pst=f=>new Promise(ok=>{let q;try{q=indexedDB.open("loktara-pastille",1)}catch(x){return ok(null)}q.onupgradeneeded=()=>q.result.createObjectStore("p");q.onerror=()=>ok(null);
 q.onsuccess=()=>{const d=q.result,t=d.transaction("p","readwrite"),s=t.objectStore("p"),g=s.get("e");let v=null;g.onsuccess=()=>{v=f(g.result||{n:0,k:[]});s.put(v,"e")};t.oncomplete=()=>{d.close();ok(v)};t.onerror=t.onabort=()=>{d.close();ok(null)}}});
const montre=v=>{const n=v?v.n+v.k.length:1;try{if(self.navigator.setAppBadge)return(n?self.navigator.setAppBadge(n):self.navigator.clearAppBadge()).catch(()=>{})}catch(x){}};
async function recu(d){const g=d.g||"pg-push",u=d.u||"#avis",doux=/^(avis-tous|annu|dem)$/.test(g),c=g+"|"+u;
 const v=await pst(e=>{if(!e.k.includes(c))e.k=e.k.concat(c).slice(-99);return e});await montre(v);
 let t=d.t||"Loktara",b=d.b||"",l=u;const m=v?v.k.filter(x=>x.startsWith("avis-tous|")).length:1;
 if(g==="avis-tous"&&m>1){t=m+" questions de confrères";b="Ouvrez Loktara pour les lire";l="#avis"}
 await self.registration.showNotification(t,{body:b,icon:"icon-192.png",badge:"icon-192.png",tag:g,renotify:!doux,silent:doux,data:{url:l}});
 for(const w of await self.clients.matchAll({type:"window",includeUncontrolled:true}))w.postMessage({maj:1})}
self.addEventListener("push",e=>{let d={};try{d=e.data?e.data.json():{}}catch(x){d={t:"Loktara",b:e.data?e.data.text():""}}e.waitUntil(recu(d))});
self.addEventListener("message",e=>{if(e.data&&typeof e.data.pastille==="number")e.waitUntil(pst(()=>({n:Math.max(0,e.data.pastille),k:[]})))});
self.addEventListener("notificationclick",e=>{e.notification.close();const u=new URL((e.notification.data&&e.notification.data.url)||"#notes",self.registration.scope).href;
 e.waitUntil(self.clients.matchAll({type:"window",includeUncontrolled:true}).then(cs=>{for(const c of cs){if("focus"in c){if(c.navigate)c.navigate(u).catch(()=>{});return c.focus()}}return self.clients.openWindow(u)}))});
