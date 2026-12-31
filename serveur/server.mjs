/* Guide de Pédiatrie — serveur de référence « API REST »
   Aucune dépendance : Node.js 22.13 ou plus récent (module node:sqlite intégré).
   Démarrage :  node server.mjs
   Serveur LOCAL : lancez-le depuis le dossier du dépôt avec  APP=..  pour qu'il serve aussi l'application
                (les téléphones ouvrent alors http://ADRESSE-DE-L-ORDINATEUR:8787 ; config.js : url "auto").
   Variables :  PORT=8787  DB=./guide.db  SECRET=<longue chaîne aléatoire>  ORIGINS=https://votre-site.github.io
                ADMINS=email1@x.com,email2@y.com   (comptes administrateurs)
   Pour MySQL / PostgreSQL / SQL Server / MongoDB : gardez les mêmes routes et remplacez
   les fonctions de la section « STOCKAGE » par les requêtes de votre base. */
import http from "node:http";
import { readFile } from "node:fs/promises";
import { join, normalize, extname, resolve } from "node:path";
import { DatabaseSync } from "node:sqlite";
import { scryptSync, randomBytes, timingSafeEqual, createHmac, createHash, randomUUID } from "node:crypto";

const PORT = +(process.env.PORT || 8787);
const SECRET = process.env.SECRET || (console.warn("⚠️  Définissez SECRET en production."), randomBytes(32).toString("hex"));
const ORIGINS = (process.env.ORIGINS || "*").split(",").map(s => s.trim());
const ADMINS = (process.env.ADMINS || "").toLowerCase().split(",").map(s => s.trim()).filter(Boolean);
const COLS = new Set(["observations", "patients", "consultations", "entrainement", "examens", "presentations", "publications", "theses", "carnet", "evc", "cames", "notes", "coffre", "avis_hist"]);
const APP = process.env.APP ? resolve(process.env.APP) : null; // dossier de l'application à servir (facultatif)
const MIME = { ".html": "text/html; charset=utf-8", ".js": "text/javascript; charset=utf-8", ".json": "application/json", ".png": "image/png", ".svg": "image/svg+xml", ".css": "text/css", ".webmanifest": "application/manifest+json" };
const SHARED_READ = new Set(["examens", "evc"]); // classement et banque EVC visibles par tous les connectés
const MAX_REC = 1_000_000;            // taille maximale d'un enregistrement privé (1 Mo)
const MAX_SHARED = 120_000;          // taille maximale d'un enregistrement partagé (120 Ko)

/* ===== STOCKAGE (SQLite) ===== */
const db = new DatabaseSync(process.env.DB || "./guide.db");
db.exec(`PRAGMA journal_mode=WAL;
CREATE TABLE IF NOT EXISTS users(id TEXT PRIMARY KEY, nom TEXT, prenom TEXT, email TEXT UNIQUE, tel TEXT UNIQUE, profession TEXT, hash TEXT, is_admin INTEGER DEFAULT 0, created_at TEXT);
CREATE TABLE IF NOT EXISTS records(col TEXT, id TEXT, user_id TEXT, data TEXT, updated_at TEXT, PRIMARY KEY(col,id,user_id));
CREATE INDEX IF NOT EXISTS rec_user ON records(col,user_id,updated_at);
CREATE TABLE IF NOT EXISTS avis_acces(user_id TEXT PRIMARY KEY, groupe TEXT, statut TEXT, carte TEXT, message TEXT, demande_le TEXT, decide_le TEXT, motif TEXT);
CREATE TABLE IF NOT EXISTS avis(id TEXT PRIMARY KEY, groupe TEXT, cree_le TEXT, ticket_hash TEXT, contenu TEXT, nb_rep INTEGER DEFAULT 0, derniere_rep TEXT);
CREATE TABLE IF NOT EXISTS avis_reponses(id TEXT PRIMARY KEY, avis_id TEXT, cree_le TEXT, ticket_hash TEXT, par_demandeur INTEGER, contenu TEXT);
CREATE TABLE IF NOT EXISTS contenus(id TEXT PRIMARY KEY, data TEXT, maj TEXT);
CREATE TABLE IF NOT EXISTS avis_quota(user_id TEXT, jour TEXT, n_avis INTEGER DEFAULT 0, n_rep INTEGER DEFAULT 0, PRIMARY KEY(user_id,jour));
CREATE TABLE IF NOT EXISTS annuaire(id TEXT PRIMARY KEY, type TEXT, nom TEXT, secteur TEXT, ville TEXT, quartier TEXT, tel TEXT, horaires TEXT, offres TEXT, specialites TEXT, prix TEXT, infos TEXT,
  cree_le TEXT, maj_le TEXT, confirme_le TEXT, nb_confirm INTEGER DEFAULT 1, nb_signal INTEGER DEFAULT 0, masque INTEGER DEFAULT 0, cree_par TEXT);
CREATE TABLE IF NOT EXISTS annuaire_votes(entree TEXT, user_id TEXT, sorte TEXT, motif TEXT, le TEXT, PRIMARY KEY(entree,user_id,sorte));
CREATE TABLE IF NOT EXISTS connexions(id INTEGER PRIMARY KEY AUTOINCREMENT, user_id TEXT, at TEXT, type TEXT, appareil TEXT);
CREATE INDEX IF NOT EXISTS connexions_user ON connexions(user_id, at);`);
/* Loktara (v13) : colonnes ajoutées aux bases existantes */
for (const [t, c] of [["users", "specialite TEXT"], ["avis_acces", "specialite TEXT"], ["avis", "specialite TEXT"], ["avis_reponses", "role TEXT"], ["avis_quota", "n_annu INTEGER DEFAULT 0"], ["annuaire", "lat REAL"], ["annuaire", "lng REAL"], ["annuaire", "source TEXT"], ["annuaire", "mots TEXT"], ["annuaire", "donne_le TEXT"]])
  try { db.exec(`ALTER TABLE ${t} ADD COLUMN ${c}`); } catch { /* déjà présente */ }
db.exec(`UPDATE users SET profession='specialiste', specialite=COALESCE(specialite,'pediatrie') WHERE profession='pediatre';
UPDATE users SET specialite=COALESCE(specialite,'pediatrie') WHERE profession='resident';
UPDATE avis_acces SET groupe='specialiste', specialite=COALESCE(specialite,'pediatrie') WHERE groupe='pediatre';
UPDATE avis_acces SET specialite=COALESCE(specialite,'pediatrie') WHERE groupe='resident';
UPDATE avis SET groupe='specialiste' WHERE groupe='pediatre'; UPDATE avis SET specialite='pediatrie' WHERE specialite IS NULL;`);
const SPECS = ["pediatrie", "infectiologie", "nephrologie", "pneumologie", "cardiologie", "traumatologie", "chirurgie", "hematologie", "medecine_interne", "anesthesie", "urgences", "rhumatologie", "radiologie", "neurologie", "ophtalmologie", "gyneco_obstetrique", "anatomopathologie", "mpr", "dermatologie", "chirurgie_viscerale", "endocrinologie", "sante_publique"];
const PROFS = ["etudiant", "resident", "generaliste", "specialiste"];
const q = {
  userByEmail: db.prepare("SELECT * FROM users WHERE email=?"),
  userByIdent: db.prepare("SELECT * FROM users WHERE email=? OR replace(tel,' ','')=?"),
  userById: db.prepare("SELECT * FROM users WHERE id=?"),
  addUser: db.prepare("INSERT INTO users(id,nom,prenom,email,tel,profession,specialite,hash,is_admin,created_at) VALUES(?,?,?,?,?,?,?,?,?,?)"),
  updUser: db.prepare("UPDATE users SET nom=?,prenom=?,tel=?,specialite=? WHERE id=?"),
  setHash: db.prepare("UPDATE users SET hash=? WHERE id=?"),
  allUsers: db.prepare("SELECT * FROM users ORDER BY created_at DESC"),
  list: db.prepare("SELECT data FROM records WHERE col=? AND user_id=? ORDER BY updated_at DESC"),
  listAll: db.prepare("SELECT data FROM records WHERE col=? ORDER BY updated_at DESC"),
  put: db.prepare("INSERT INTO records(col,id,user_id,data,updated_at) VALUES(?,?,?,?,?) ON CONFLICT(col,id,user_id) DO UPDATE SET data=excluded.data,updated_at=excluded.updated_at"),
  del: db.prepare("DELETE FROM records WHERE col=? AND id=? AND user_id=?"),
};

/* ===== Sécurité ===== */
const hashPw = pw => { const s = randomBytes(16); return s.toString("hex") + ":" + scryptSync(pw, s, 64).toString("hex"); };
const checkPw = (pw, h) => { const [s, k] = (h || ":").split(":"); try { return timingSafeEqual(Buffer.from(k, "hex"), scryptSync(pw, Buffer.from(s, "hex"), 64)); } catch { return false; } };
const b64 = s => Buffer.from(s).toString("base64url");
const sign = uid => { const p = b64(JSON.stringify({ uid, exp: Date.now() + 7 * 864e5 })); return p + "." + createHmac("sha256", SECRET).update(p).digest("base64url"); };
const verify = t => { const [p, s] = (t || "").split("."); if (!p || !s) return null; const ok = createHmac("sha256", SECRET).update(p).digest("base64url");
  if (ok.length !== s.length || !timingSafeEqual(Buffer.from(ok), Buffer.from(s))) return null; const j = JSON.parse(Buffer.from(p, "base64url")); return j.exp > Date.now() ? j.uid : null; };
const PW_RE = /^(?=.*[a-z])(?=.*[A-Z])(?=.*\d).{8,}$/;
const pub = u => ({ id: u.id, nom: u.nom, prenom: u.prenom, email: u.email, tel: u.tel, profession: u.profession, specialite: u.specialite || null, isAdmin: !!u.is_admin || ADMINS.includes(u.email), createdAt: u.created_at });
const hits = new Map(); // limite simple des tentatives de connexion
const limited = ip => { const n = Date.now(), a = (hits.get(ip) || []).filter(t => n - t < 15 * 60e3); a.push(n); hits.set(ip, a); return a.length > 20; };


/* ===== SOIGNANTS VÉRIFIÉS (mêmes règles que supabase_v26.sql) ===== */
if (!db.prepare("SELECT 1 FROM sqlite_master WHERE name='acces_ancien'").get()) db.exec("CREATE TABLE acces_ancien(user_id TEXT PRIMARY KEY); INSERT INTO acces_ancien SELECT id FROM users;");
/* Accès libre (mêmes règles que supabase_v33.sql) : un nom d'utilisateur suffit, l'administrateur referme quand il veut */
db.exec("CREATE TABLE IF NOT EXISTS reglages(cle TEXT PRIMARY KEY, valeur TEXT); INSERT OR IGNORE INTO reglages VALUES('acces_libre','oui'); CREATE TABLE IF NOT EXISTS invites(id TEXT PRIMARY KEY, cree_le TEXT)");
const libre = () => (db.prepare("SELECT valeur FROM reglages WHERE cle='acces_libre'").get() || {}).valeur === "oui";
const invite = id => ({ id, nom: "", prenom: "", email: "", tel: "", profession: "generaliste", specialite: null, is_admin: 0, invite: true });
const LECTURE = ["reglage_acces", "avis_liste", "dem_liste", "annu_liste", "avis_photo_lire"];
db.exec(`INSERT OR IGNORE INTO reglages VALUES('acces_ouvert_le','${new Date().toISOString()}')`);
const ouvertLe = db.prepare("SELECT valeur FROM reglages WHERE cle='acces_ouvert_le'").get().valeur;
const libreEtat = () => ({ libre: libre(), invites: db.prepare("SELECT COUNT(*) n FROM invites").get().n, semaine: db.prepare("SELECT COUNT(*) n FROM invites WHERE cree_le>?").get(new Date(Date.now() - 7 * 864e5).toISOString()).n });
const soignantOk = me => { const st = (AV.acces.get(me.id) || {}).statut; return pub(me).isAdmin || (libre() && st !== "suspendu") || st === "actif" || (st !== "suspendu" && !!db.prepare("SELECT 1 FROM acces_ancien WHERE user_id=?").get(me.id)); };
const soignantEtat = me => { const a = AV.acces.get(me.id) || {}; return { ok: soignantOk(me), libre: libre(), statut: a.statut || "aucun", motif: a.motif || null, demande_le: a.demande_le || null,
  attente: pub(me).isAdmin ? db.prepare("SELECT COUNT(*) n FROM avis_acces WHERE statut='attente'").get().n : null }; };

/* ===== DEMANDES ENTRE SOIGNANTS (mêmes règles que supabase_v25.sql) : aucun identifiant d'utilisateur ===== */
db.exec("CREATE TABLE IF NOT EXISTS transferts(id TEXT PRIMARY KEY, de TEXT, cree_le TEXT, expire_le TEXT, contenu TEXT, ouvert_par TEXT, ouvert_le TEXT)");
/* Dossier transmis à un collègue : déjà chiffré par l'expéditeur, effacé au bout de 7 jours */
function trfRpc(name, b, me) {
  if (["trf_creer", "trf_lire"].includes(name) && !soignantOk(me)) throw avErr("Réservé aux soignants vérifiés");
  const now = new Date().toISOString(), nom = id => { const u = db.prepare("SELECT prenom,nom FROM users WHERE id=?").get(id); return u ? (u.prenom + " " + u.nom).trim() : ""; };
  db.prepare("DELETE FROM transferts WHERE expire_le < ?").run(now);
  switch (name) {
    case "trf_creer": { const id = String(b.p_id || ""), c = String(b.p_contenu || ""), ex = new Date(Date.now() + 7 * 864e5).toISOString();
      if (!/^[a-z0-9]{24}$/.test(id) || c.length < 40) throw avErr("Envoi incomplet");
      if (c.length > 6e6) throw avErr("Dossier trop lourd : choisissez moins de documents");
      if (db.prepare("SELECT COUNT(*) n FROM transferts WHERE de=?").get(me.id).n >= 20) throw avErr("Vous avez déjà 20 envois en cours. Annulez-en un, ou attendez leur fin.");
      db.prepare("INSERT INTO transferts(id,de,cree_le,expire_le,contenu) VALUES(?,?,?,?,?)").run(id, me.id, now, ex, c); return { id, expire: ex }; }
    case "trf_lire": { const t = db.prepare("SELECT * FROM transferts WHERE id=?").get(String(b.p_id || ""));
      if (!t) throw avErr("Ce dossier n'est plus disponible : il a expiré ou il a été annulé");
      if (t.de !== me.id) { if (t.ouvert_par && t.ouvert_par !== me.id) throw avErr("Ce dossier a déjà été ouvert par un autre soignant. Demandez un nouvel envoi.");
        if (!t.ouvert_le) db.prepare("UPDATE transferts SET ouvert_par=?, ouvert_le=? WHERE id=?").run(me.id, now, t.id); }
      return { contenu: t.contenu, cree: t.cree_le, expire: t.expire_le, de: nom(t.de) || null, moi: t.de === me.id }; }
    case "trf_mes": return db.prepare("SELECT * FROM transferts WHERE de=? ORDER BY cree_le DESC").all(me.id).map(t => ({ id: t.id, cree: t.cree_le, expire: t.expire_le, ouvert: t.ouvert_le, par: t.ouvert_le ? nom(t.ouvert_par) || "un soignant" : null }));
    case "trf_annuler": db.prepare("DELETE FROM transferts WHERE id=? AND de=?").run(String(b.p_id || ""), me.id); return null;
  }
  throw Object.assign(new Error("Fonction inconnue"), { status: 404 });
}
db.exec(`CREATE TABLE IF NOT EXISTS demandes(id TEXT PRIMARY KEY, cree_le TEXT, ticket_hash TEXT, cat TEXT, ville TEXT, texte TEXT, nb_rep INTEGER DEFAULT 0, nb_signal INTEGER DEFAULT 0, masque INTEGER DEFAULT 0, resolu INTEGER DEFAULT 0);
CREATE TABLE IF NOT EXISTS demandes_reponses(id TEXT PRIMARY KEY, demande_id TEXT, cree_le TEXT, ticket_hash TEXT, par_demandeur INTEGER, verifie INTEGER, texte TEXT, lieu TEXT, nb_signal INTEGER DEFAULT 0, masque INTEGER DEFAULT 0);
CREATE TABLE IF NOT EXISTS demandes_signal(demande_id TEXT, cible TEXT, qui TEXT, PRIMARY KEY(cible,qui));`);
for (const c of ["n_dem", "n_drep"]) try { db.exec(`ALTER TABLE avis_quota ADD COLUMN ${c} INTEGER DEFAULT 0`); } catch {}
const dmQuota = (me, c) => db.prepare(`INSERT INTO avis_quota(user_id,jour,${c}) VALUES(?,?,1) ON CONFLICT(user_id,jour) DO UPDATE SET ${c}=${c}+1 RETURNING ${c} n`).get(me.id, nowIso().slice(0, 10)).n;
const dmGet = id => db.prepare("SELECT * FROM demandes WHERE id=?").get(String(id));
const dmJson = (d, adm) => ({ id: d.id, cree_le: d.cree_le, cat: d.cat, ville: d.ville, texte: d.texte, nb_rep: d.nb_rep, resolu: !!d.resolu, masque: !!d.masque,
  reponses: db.prepare("SELECT * FROM demandes_reponses WHERE demande_id=? ORDER BY cree_le").all(d.id).filter(r => adm || !r.masque)
    .map(r => ({ id: r.id, cree_le: r.cree_le, p: r.ticket_hash.slice(0, 10), par_demandeur: !!r.par_demandeur, verifie: !!r.verifie, texte: r.texte, lieu: r.lieu, masque: !!r.masque })) });
const dmTexte = (t, tel, max) => { const x = String(t ?? "").replace(/\s+/g, " ").trim(); if (EMAIL_RE.test(x)) throw avErr("Adresse e-mail interdite (anonymat)"); if (/(https?:\/\/|www\.)/i.test(x)) throw avErr("Les liens ne sont pas acceptés");
  if (!tel && /(\+?[0-9][ .\-]?){8,}/.test(x)) throw avErr("Pas de numéro de téléphone dans une demande (anonymat)"); if (x.length > max) throw avErr("Texte trop long"); return x; };
const dmPurge = () => { const l = ago(15 * 864e5); for (const t of ["demandes_reponses", "demandes_signal"]) db.prepare(`DELETE FROM ${t} WHERE demande_id IN (SELECT id FROM demandes WHERE cree_le<?)`).run(l); db.prepare("DELETE FROM demandes WHERE cree_le<?").run(l); };

/* ===== AVIS DE SPÉCIALISTE (mêmes règles que supabase_v9.sql + v13) =====
   Les tables d'avis ne stockent aucun identifiant d'utilisateur. */
const H = t => createHash("sha256").update(String(t), "utf8").digest("hex");
const nowIso = () => new Date().toISOString(), ago = ms => new Date(Date.now() - ms).toISOString();
const EMAIL_RE = /[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}/i;
const AV = {
  acces: db.prepare("SELECT * FROM avis_acces WHERE user_id=?"),
  upAcces: db.prepare("INSERT INTO avis_acces(user_id,groupe,specialite,statut,carte,message,demande_le,decide_le,motif) VALUES(?,?,?,?,?,?,?,?,?) ON CONFLICT(user_id) DO UPDATE SET groupe=excluded.groupe,specialite=excluded.specialite,statut=excluded.statut,carte=excluded.carte,message=COALESCE(excluded.message,avis_acces.message),demande_le=COALESCE(excluded.demande_le,avis_acces.demande_le),decide_le=excluded.decide_le,motif=excluded.motif"),
  get: db.prepare("SELECT * FROM avis WHERE id=?"),
  ins: db.prepare("INSERT INTO avis(id,groupe,specialite,cree_le,ticket_hash,contenu,nb_rep) VALUES(?,?,?,?,?,?,0)"),
  reps: db.prepare("SELECT * FROM avis_reponses WHERE avis_id=? ORDER BY cree_le"),
  insRep: db.prepare("INSERT INTO avis_reponses(id,avis_id,cree_le,ticket_hash,par_demandeur,role,contenu) VALUES(?,?,?,?,?,?,?)"),
  incRep: db.prepare("UPDATE avis SET nb_rep=nb_rep+?, derniere_rep=? WHERE id=?"),
  tous: db.prepare("SELECT * FROM avis ORDER BY cree_le DESC LIMIT 400"),
  recent: db.prepare("SELECT * FROM avis WHERE cree_le>? ORDER BY cree_le DESC"),
  del: db.prepare("DELETE FROM avis WHERE id=? AND ticket_hash=?"),
  delReps: db.prepare("DELETE FROM avis_reponses WHERE avis_id NOT IN (SELECT id FROM avis)"),
  purge: db.prepare("DELETE FROM avis WHERE cree_le<?"),
  quota: db.prepare("INSERT INTO avis_quota(user_id,jour,n_avis,n_rep,n_annu) VALUES(?,?,?,?,?) ON CONFLICT(user_id,jour) DO UPDATE SET n_avis=n_avis+excluded.n_avis,n_rep=n_rep+excluded.n_rep,n_annu=n_annu+excluded.n_annu RETURNING n_avis,n_rep,n_annu"),
};
const avGroupe = me => { const a = AV.acces.get(me.id); return libre() && !["actif", "suspendu"].includes((a || {}).statut) ? "generaliste" : a && a.statut === "actif" && a.groupe === me.profession && (a.specialite || null) === (me.specialite || null) ? a.groupe : !["suspendu", "refuse"].includes((a || {}).statut) && db.prepare("SELECT 1 FROM acces_ancien WHERE user_id=?").get(me.id) ? "generaliste" : null; };
const avRepondant = me => ["specialiste", "resident"].includes(avGroupe(me)) ? me.specialite : null;
const avVisible = a => (a.nb_rep === 0 && a.cree_le > ago(7 * 864e5)) || a.cree_le > ago(864e5);
db.exec("CREATE TABLE IF NOT EXISTS avis_photos(id TEXT PRIMARY KEY, avis_id TEXT, cree_le TEXT, image TEXT)");
const avPhotos = id => db.prepare("SELECT id FROM avis_photos WHERE avis_id=? ORDER BY cree_le,id").all(id).map(x => x.id);
const avJson = a => ({ id: a.id, photos: avPhotos(a.id), groupe: a.groupe, specialite: a.specialite, cree_le: a.cree_le, nb_rep: a.nb_rep, contenu: JSON.parse(a.contenu),
  reponses: AV.reps.all(a.id).map(r => ({ id: r.id, cree_le: r.cree_le, p: r.ticket_hash.slice(0, 10), par_demandeur: !!r.par_demandeur, role: r.role || null, contenu: JSON.parse(r.contenu) })) });
const avPurge = () => { AV.purge.run(ago(15 * 864e5)); AV.delReps.run(); db.prepare("DELETE FROM avis_photos WHERE cree_le<? OR avis_id NOT IN (SELECT id FROM avis)").run(ago(8 * 864e5)); };
const avErr = m => Object.assign(new Error(m), { status: 400 });
const AN_TYPES = ["imagerie", "laboratoire", "consultation", "pharmacie", "hopital", "clinique", "centre", "maternite", "dentiste", "special", "medecin"];
/* Les mots de la question restent avec la fiche (supabase_v30.sql) */
const anMots = (a, t) => [...new Set((String(a || "") + " " + t).normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase().split(/[^a-z]+/).filter(w => w.length > 2 && w.length < 31))].slice(0, 60).join(" ").slice(0, 600);
const AN = {
  all: db.prepare("SELECT * FROM annuaire ORDER BY confirme_le DESC"),
  get: db.prepare("SELECT * FROM annuaire WHERE id=?"),
  ins: db.prepare("INSERT INTO annuaire(id,type,nom,secteur,ville,quartier,tel,horaires,offres,specialites,prix,infos,cree_le,maj_le,confirme_le,nb_confirm,nb_signal,masque,cree_par) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,1,0,0,?)"),
  upd: db.prepare("UPDATE annuaire SET type=?,nom=?,secteur=?,ville=?,quartier=?,tel=?,horaires=?,offres=?,specialites=?,prix=?,infos=?,maj_le=?,confirme_le=?,nb_signal=0 WHERE id=?"),
  vote: db.prepare("INSERT INTO annuaire_votes(entree,user_id,sorte,motif,le) VALUES(?,?,?,?,?) ON CONFLICT(entree,user_id,sorte) DO UPDATE SET le=excluded.le"),
  myVote: db.prepare("SELECT * FROM annuaire_votes WHERE entree=? AND user_id=? AND sorte=?"),
  conf: db.prepare("UPDATE annuaire SET nb_confirm=nb_confirm+1, confirme_le=? WHERE id=?"),
  sig: db.prepare("UPDATE annuaire SET nb_signal=nb_signal+1, masque=CASE WHEN nb_signal+1>=3 THEN 1 ELSE masque END WHERE id=?"),
};
const anJson = (e, me) => { const ok = AN.myVote.get(e.id, me.id, "ok"); return { id: e.id, type: e.type, nom: e.nom, secteur: e.secteur, ville: e.ville, quartier: e.quartier, tel: e.tel, horaires: e.horaires,
  offres: e.offres || "", specialites: JSON.parse(e.specialites || "[]"), prix: e.prix, infos: e.infos, cree_le: e.cree_le, maj_le: e.maj_le, confirme_le: e.confirme_le, nb_confirm: e.nb_confirm,
  nb_signal: e.nb_signal, masque: !!e.masque, lat: e.lat ?? null, lng: e.lng ?? null, source: e.source || null, mots: e.mots || null, donne_le: e.donne_le || null, confirme_par_moi: !!ok && ok.le > ago(7 * 864e5), signale_par_moi: !!AN.myVote.get(e.id, me.id, "signal") }; };
const monAcces = me => { const a = AV.acces.get(me.id) || {}; return { profession: me.profession, specialite: me.specialite || null, statut: a.statut || "aucun", groupe: a.groupe || null, actif: !!avGroupe(me), repondant: avRepondant(me), motif: a.motif || null, demande_le: a.demande_le || null, decide_le: a.decide_le || null, carte: !!a.carte }; };
function avRpc(name, b, me) {
  const isAdm = pub(me).isAdmin, annuPeut = () => !!avGroupe(me) || isAdm, adm = () => { if (!isAdm) throw Object.assign(new Error("Réservé à l'administrateur"), { status: 403 }); };
  const need = () => { const g = avGroupe(me); if (!g) throw Object.assign(new Error("Accès à l'option Avis non autorisé"), { status: 403 }); return g; };
  const okContenu = c => { if (!c || typeof c !== "object" || Array.isArray(c)) throw avErr("Contenu invalide"); const t = JSON.stringify(c); if (EMAIL_RE.test(t)) throw avErr("Adresse e-mail interdite dans un avis (anonymat)"); return t; };
  if (me.anon && !LECTURE.includes(name)) throw Object.assign(new Error("Session expirée, reconnectez-vous."), { status: 401 });
  switch (name) {
    case "reglage_acces": return { libre: libre() };
    case "admin_acces_libre": adm(); if (typeof b.p_libre === "boolean") db.prepare("UPDATE reglages SET valeur=? WHERE cle='acces_libre'").run(b.p_libre ? "oui" : "non"); return libreEtat();
    case "avis_mon_acces": return monAcces(me);
    case "avis_demander": {
      const carte = b.p_carte ?? null;
      if (carte !== null && (!/^data:image\/(jpeg|png|webp);base64,/.test(carte) || carte.length > 1_400_000)) throw avErr("Image invalide ou trop lourde");
      const a = AV.acces.get(me.id);
      if (a && a.statut === "actif" && avGroupe(me)) return monAcces(me);
      if (a && a.statut === "suspendu") throw avErr("Accès suspendu par l'administrateur");
      AV.upAcces.run(me.id, me.profession, me.specialite || null, "attente", carte, String(b.p_message || "").slice(0, 500), nowIso(), null, null); return monAcces(me);
    }
    case "avis_admin_liste": adm(); return q.allUsers.all().map(u => { const a = AV.acces.get(u.id) || {}; return { user_id: u.id, nom: u.nom, prenom: u.prenom, email: u.email, profession: u.profession, specialite: u.specialite || null, statut: a.statut || "aucun", carte: !!a.carte, message: a.message || null, demande_le: a.demande_le || null, decide_le: a.decide_le || null, motif: a.motif || null, coherent: !a.groupe || (a.groupe === u.profession && (a.specialite || null) === (u.specialite || null)) }; })
      .sort((x, y) => (y.statut === "attente") - (x.statut === "attente") || String(y.demande_le || "").localeCompare(String(x.demande_le || "")));
    case "avis_admin_carte": adm(); return (AV.acces.get(b.p_user) || {}).carte || null;
    case "admin_changer_profil": { adm(); const pr = b.p_profession; let sp = b.p_specialite || null; if (!PROFS.includes(pr)) throw avErr("Profession invalide");
      if (["resident", "specialiste"].includes(pr)) { if (!SPECS.includes(sp)) throw avErr("Choisissez une spécialité valide"); } else sp = null;
      if (!q.userById.get(b.p_user)) throw avErr("Utilisateur introuvable");
      db.prepare("UPDATE users SET profession=?, specialite=? WHERE id=?").run(pr, sp, b.p_user);
      db.prepare("UPDATE avis_acces SET groupe=?, specialite=? WHERE user_id=?").run(pr, sp, b.p_user);
      return { id: b.p_user, profession: pr, specialite: sp }; }
    case "avis_admin_decider": { adm(); if (!["actif", "refuse", "suspendu"].includes(b.p_statut)) throw avErr("Statut invalide"); const u = q.userById.get(b.p_user); if (!u) throw avErr("Utilisateur introuvable");
      AV.upAcces.run(u.id, u.profession, u.specialite || null, b.p_statut, null, null, null, nowIso(), String(b.p_motif || "").slice(0, 300)); return null; }
    case "avis_admin_avis": adm(); return AV.recent.all(ago(864e5)).map(avJson);
    case "avis_liste": { need(); avPurge(); const sp = avRepondant(me); return AV.tous.all().filter(avVisible).sort((x, y) => (!!sp && y.specialite === sp) - (!!sp && x.specialite === sp)).slice(0, 150).map(avJson); }
    case "avis_publier": { const g = need(); if (b.p_specialite && !SPECS.includes(b.p_specialite)) throw avErr("Spécialité inconnue"); if (String(b.p_ticket || "").length < 32) throw avErr("Ticket invalide"); if (!/^av-[a-z0-9]{10,40}$/.test(b.p_id || "")) throw avErr("Identifiant invalide");
      const t = okContenu(b.p_contenu); if (Buffer.byteLength(t) >= 40000) throw avErr("Avis trop long");
      if (AV.quota.get(me.id, nowIso().slice(0, 10), 1, 0, 0).n_avis > 20) throw avErr("Limite de 20 demandes par jour atteinte");
      avPurge(); AV.ins.run(b.p_id, g, b.p_specialite || null, nowIso(), H(b.p_ticket), t); return avJson(AV.get.get(b.p_id)); }
    case "avis_repondre": { if (String(b.p_ticket || "").length < 32) throw avErr("Ticket invalide"); if (!/^rp-[a-z0-9]{10,40}$/.test(b.p_id || "")) throw avErr("Identifiant invalide");
      const a = AV.get.get(b.p_avis); if (!a) throw avErr("Avis introuvable ou expiré"); const th = H(b.p_ticket), dem = a.ticket_hash === th, sp = avRepondant(me);
      if (!dem && (!avGroupe(me) || !avVisible(a))) throw avErr("Avis introuvable ou expiré");
      const t = okContenu(b.p_contenu); if (Buffer.byteLength(t) >= 20000) throw avErr("Réponse trop longue");
      if (AV.quota.get(me.id, nowIso().slice(0, 10), 0, 1, 0).n_rep > 200) throw avErr("Limite de réponses du jour atteinte");
      AV.insRep.run(b.p_id, a.id, nowIso(), th, dem ? 1 : 0, dem ? "demandeur" : sp && sp === a.specialite ? avGroupe(me) : "generaliste", t); AV.incRep.run(dem ? 0 : 1, nowIso(), a.id); return avJson(AV.get.get(a.id)); }
    case "avis_mes": return (Array.isArray(b.p_items) ? b.p_items.slice(0, 300) : []).map(x => { const a = x && AV.get.get(String(x.id)); return a && a.ticket_hash === H(x.ticket) ? avJson(a) : null; }).filter(Boolean);
    case "avis_supprimer": AV.del.run(String(b.p_id), H(b.p_ticket)); avPurge(); return null;
    case "avis_photo_pret": return !!avGroupe(me);
    case "avis_photo_ajouter": { need(); const a = AV.get.get(String(b.p_avis)), im = String(b.p_image || ""); if (!a || a.ticket_hash !== H(b.p_ticket) || !avVisible(a)) throw avErr("Cette demande n'est plus ouverte");
      if (avPhotos(a.id).length >= 4) throw avErr("4 photos au plus par demande"); if (!/^ph-[a-z0-9]{10,40}$/.test(b.p_id || "")) throw avErr("Identifiant invalide");
      if (im.length > 1e6 || !/^data:image\/jpeg;base64,[A-Za-z0-9+/]+=*$/.test(im)) throw avErr("Photo invalide ou trop lourde");
      db.prepare("INSERT INTO avis_photos(id,avis_id,cree_le,image) VALUES(?,?,?,?)").run(b.p_id, a.id, nowIso(), im); return avJson(a); }
    case "avis_photo_lire": { const f = db.prepare("SELECT * FROM avis_photos WHERE id=?").get(String(b.p_id)); if (!f) throw avErr("Photo effacée"); const a = AV.get.get(f.avis_id);
      if ((b.p_ticket && a.ticket_hash === H(b.p_ticket)) || (avGroupe(me) && avVisible(a))) return f.image; throw avErr("Photo réservée aux soignants vérifiés"); }
    case "avis_photo_retirer": { const f = db.prepare("SELECT * FROM avis_photos WHERE id=?").get(String(b.p_id)), a = f && AV.get.get(f.avis_id); if (a && a.ticket_hash === H(b.p_ticket)) db.prepare("DELETE FROM avis_photos WHERE id=?").run(f.id); return null; }
    /* ----- « Où trouver ? » (mêmes règles que supabase_v13.sql) ----- */
    case "annu_liste": if (!soignantOk(me)) throw Object.assign(new Error("Réservé aux soignants vérifiés"), { status: 403 }); return { peut: annuPeut() && !me.anon, entrees: AN.all.all().filter(e => (!e.masque && (e.type !== "medecin" || (soignantOk(me) && !me.anon && (!me.invite || e.cree_le >= ouvertLe)))) || isAdm).slice(0, 3000).map(e => anJson(e, me)) };
    case "annu_enregistrer": { if (!annuPeut()) throw Object.assign(new Error("Seuls les soignants dont l'accès est validé peuvent compléter l'annuaire"), { status: 403 });
      const p = b.p && typeof b.p === "object" && !Array.isArray(b.p) ? b.p : null; if (!p) throw avErr("Fiche invalide");
      const T = (k, n) => { const v = String(p[k] ?? "").trim(); return v ? v.slice(0, n) : null; };
      const type = T("type", 20), nom = T("nom", 120), ville = T("ville", 60);
      if (!type || !nom || !ville) throw avErr("Type, nom et ville sont obligatoires");
      if (!AN_TYPES.includes(type)) throw avErr("Type invalide"); if (nom.length < 2 || ville.length < 2) throw avErr("Nom ou ville trop court");
      if (type === "medecin") { if (String(p.tel || "").replace(/\D/g, "").length < 8) throw avErr("Indiquez le numéro professionnel du médecin"); if (p.accord !== "oui") throw avErr("Confirmez que ce médecin accepte que les soignants aient son numéro"); }
      const secteur = T("secteur", 20); if (secteur && !["public", "prive", "confessionnel"].includes(secteur)) throw avErr("Secteur invalide");
      if (AV.quota.get(me.id, nowIso().slice(0, 10), 0, 0, 1).n_annu > 40) throw avErr("Limite de 40 enregistrements par jour atteinte");
      const sps = JSON.stringify([...new Set((Array.isArray(p.specialites) ? p.specialites : []).filter(x => SPECS.includes(x)))]);
      const v = [type, nom, secteur, ville, T("quartier", 80), T("tel", 40), T("horaires", 160), T("offres", 1500) || "", sps, T("prix", 300), T("infos", 500)];
      let id = p.id ? String(p.id) : null;
      if (id) { const e = AN.get.get(id); if (!e || (e.masque && !isAdm)) throw avErr("Fiche introuvable");
        AN.upd.run(...v, nowIso(), nowIso(), id); db.prepare("DELETE FROM annuaire_votes WHERE entree=? AND sorte='signal'").run(id); }
      else { id = randomUUID(); AN.ins.run(id, ...v, nowIso(), nowIso(), nowIso(), me.id); }
      const num = k => { const x = String(p[k] ?? "").trim(); return /^-?\d{1,3}(\.\d{1,8})?$/.test(x) ? Number(x) : null; };
      let la = num("lat"), lo = num("lng"); if (la === null || lo === null || Math.abs(la) > 90 || Math.abs(lo) > 180) { la = null; lo = null; }
      if (la !== null || "lat" in p) db.prepare("UPDATE annuaire SET lat=?, lng=? WHERE id=?").run(la, lo, id);
      if (!AN.myVote.get(id, me.id, "ok") && p.id) AN.conf.run(nowIso(), id);
      AN.vote.run(id, me.id, "ok", null, nowIso()); return anJson(AN.get.get(id), me); }
    case "annu_confirmer": { if (!annuPeut()) throw Object.assign(new Error("Seuls les soignants dont l'accès est validé peuvent confirmer"), { status: 403 });
      const e = AN.get.get(String(b.p_id)); if (!e || e.masque) throw avErr("Fiche introuvable");
      const v = AN.myVote.get(e.id, me.id, "ok"); if (!v || v.le < ago(7 * 864e5)) { AN.vote.run(e.id, me.id, "ok", null, nowIso()); AN.conf.run(nowIso(), e.id); }
      return anJson(AN.get.get(e.id), me); }
    case "annu_signaler": { const e = AN.get.get(String(b.p_id)); if (!soignantOk(me)) throw Object.assign(new Error("Réservé aux soignants vérifiés"), { status: 403 }); if (!e || e.masque) throw avErr("Fiche introuvable");
      if (!AN.myVote.get(e.id, me.id, "signal")) { AN.vote.run(e.id, me.id, "signal", String(b.p_motif || "").slice(0, 200) || null, nowIso()); AN.sig.run(e.id); if (e.type === "medecin" && /^Ce médecin ne veut plus/.test(b.p_motif || "")) db.prepare("UPDATE annuaire SET masque=1 WHERE id=?").run(e.id); }
      return anJson(AN.get.get(e.id), me); }
    case "annu_admin": adm(); return AN.all.all().filter(e => e.masque || e.nb_signal > 0).sort((x, y) => y.masque - x.masque || y.nb_signal - x.nb_signal)
      .map(e => ({ ...anJson(e, me), motifs: db.prepare("SELECT motif FROM annuaire_votes WHERE entree=? AND sorte='signal' AND motif IS NOT NULL").all(e.id).map(r => r.motif) }));
    case "annu_admin_action": { adm(); const id = String(b.p_id);
      if (b.p_action === "supprimer") { db.prepare("DELETE FROM annuaire WHERE id=?").run(id); db.prepare("DELETE FROM annuaire_votes WHERE entree=?").run(id); }
      else if (b.p_action === "masquer") db.prepare("UPDATE annuaire SET masque=1 WHERE id=?").run(id);
      else if (b.p_action === "retablir") { db.prepare("UPDATE annuaire SET masque=0, nb_signal=0 WHERE id=?").run(id); db.prepare("DELETE FROM annuaire_votes WHERE entree=? AND sorte='signal'").run(id); }
      else throw avErr("Action inconnue"); return null; }
  }
  if (name === "soignant_etat") return soignantEtat(me);
  if (["dem_liste", "dem_publier", "dem_repondre", "dem_numero"].includes(name) && !soignantOk(me)) throw Object.assign(new Error("Réservé aux soignants vérifiés"), { status: 403 });
  if (name.startsWith("trf_")) return trfRpc(name, b, me);
  if (name.startsWith("dem_")) return demRpc(name, b, me, isAdm, adm);
  throw Object.assign(new Error("Fonction inconnue"), { status: 404 });
}
function demRpc(name, b, me, isAdm, adm) {
  const tk = () => { if (String(b.p_ticket || "").length < 32) throw avErr("Ticket invalide"); return H(b.p_ticket); };
  switch (name) {
    case "dem_liste": dmPurge(); return db.prepare("SELECT * FROM demandes WHERE cree_le>? ORDER BY cree_le DESC LIMIT 200").all(ago(7 * 864e5)).filter(d => isAdm || !d.masque).slice(0, 80).map(d => dmJson(d, isAdm));
    case "dem_publier": { const x = dmTexte(b.p_texte, false, 400), th = tk(), v = String(b.p_ville || "").trim().slice(0, 60); if (x.length < 5) throw avErr("Écrivez ce que vous cherchez");
      if (!/^dm-[a-z0-9]{10,40}$/.test(b.p_id || "")) throw avErr("Identifiant invalide"); if (v.length < 2) throw avErr("Indiquez la ville");
      if (b.p_cat && !["medicament", "examen", "specialiste", "structure", "autre"].includes(b.p_cat)) throw avErr("Type invalide");
      if (dmQuota(me, "n_dem") > 10) throw avErr("Limite de 10 demandes par jour atteinte");
      db.prepare("INSERT INTO demandes(id,cree_le,ticket_hash,cat,ville,texte) VALUES(?,?,?,?,?,?)").run(b.p_id, nowIso(), th, b.p_cat || null, v, x); return dmJson(dmGet(b.p_id), isAdm); }
    case "dem_repondre": { let x = dmTexte(b.p_texte, true, 600); const th = tk(), d = dmGet(b.p_demande), dem = !!d && d.ticket_hash === th;
      if (!/^dr-[a-z0-9]{10,40}$/.test(b.p_id || "")) throw avErr("Identifiant invalide");
      if (!d || (!dem && (d.masque || d.cree_le <= ago(7 * 864e5)))) throw avErr("Demande introuvable ou expirée");
      const l = b.p_lieu ? AN.get.get(String(b.p_lieu)) : null, li = l && !l.masque ? l.id : null;
      if (!x && !li) throw avErr("Écrivez votre réponse ou choisissez un lieu"); x = x || "Voir ce lieu";
      if (dmQuota(me, "n_drep") > 60) throw avErr("Limite de réponses du jour atteinte");
      db.prepare("INSERT INTO demandes_reponses(id,demande_id,cree_le,ticket_hash,par_demandeur,verifie,texte,lieu) VALUES(?,?,?,?,?,?,?,?)").run(b.p_id, d.id, nowIso(), th, dem ? 1 : 0, (AV.acces.get(me.id) || {}).statut === "actif" ? 1 : 0, x, li);
      if (li && !dem) db.prepare("UPDATE annuaire SET mots=?, donne_le=? WHERE id=?").run(anMots(l.mots, d.texte), nowIso(), li);
      if (!dem) db.prepare("UPDATE demandes SET nb_rep=nb_rep+1 WHERE id=?").run(d.id); return dmJson(dmGet(d.id), isAdm); }
    case "dem_numero": { const f = b.p_fiche || {}, d = dmGet(b.p_demande), T = (k, n) => String(f[k] ?? "").trim().slice(0, n), t = T("type", 20), nm = T("nom", 120), tl = T("tel", 40), vi = T("ville", 60) || (d && d.ville), qu = T("quartier", 80) || null;
      if (!d || d.masque || d.cree_le <= ago(7 * 864e5)) throw avErr("Demande introuvable ou expirée"); if (!AN_TYPES.includes(t)) throw avErr("Choisissez un médecin ou un type de structure"); if (nm.length < 2) throw avErr("Écrivez le nom");
      const c8 = x => x.replace(/\D/g, "").slice(-8), ch = c8(tl.split("/")[0]); if (ch.length < 8) throw avErr("Écrivez un numéro complet"); if (t === "medecin" && f.accord !== "oui") throw avErr("Confirmez que ce médecin accepte que les soignants aient son numéro");
      const sps = (Array.isArray(f.specialites) ? f.specialites : []).filter(x => SPECS.includes(x));
      let e = AN.all.all().find(a => !a.masque && (a.type === "medecin") === (t === "medecin") && (String(a.tel || "").split("/").some(n => c8(n) === ch) || (a.nom.trim().toLowerCase() === nm.toLowerCase() && a.ville.toLowerCase() === vi.toLowerCase())));
      if (e) db.prepare("UPDATE annuaire SET specialites=?, quartier=COALESCE(quartier,?), tel=?, confirme_le=? WHERE id=?").run(JSON.stringify([...new Set([...JSON.parse(e.specialites || "[]"), ...sps])]), qu, !e.tel ? tl : e.tel.replace(/\D/g, "").includes(ch) || (e.tel + " / " + tl).length > 40 ? e.tel : e.tel + " / " + tl, nowIso(), e.id);
      else { e = { id: randomUUID() }; AN.ins.run(e.id, t, nm, null, vi, qu, tl, null, "", JSON.stringify(sps), null, null, nowIso(), nowIso(), nowIso(), null); if (!["medecin", "consultation"].includes(t)) db.prepare("UPDATE annuaire SET source=? WHERE id=?").run("Donné par un soignant (" + nowIso().slice(5, 7) + "/" + nowIso().slice(0, 4) + ")", e.id); }
      const r = demRpc("dem_repondre", { p_id: b.p_id, p_demande: d.id, p_texte: b.p_texte || "", p_lieu: e.id, p_ticket: b.p_ticket }, me, isAdm, adm); return { demande: r, fiche: anJson(AN.get.get(e.id), me) }; }
    case "dem_mes": return (Array.isArray(b.p_items) ? b.p_items.slice(0, 200) : []).map(x => { const d = x && dmGet(x.id); return d && d.ticket_hash === H(x.ticket) ? dmJson(d, isAdm) : null; }).filter(Boolean);
    case "dem_clore": { const d = dmGet(b.p_id); if (d && d.ticket_hash === H(b.p_ticket)) { if (b.p_supprimer) { db.prepare("DELETE FROM demandes WHERE id=?").run(d.id); db.prepare("DELETE FROM demandes_reponses WHERE demande_id=?").run(d.id); } else db.prepare("UPDATE demandes SET resolu=1 WHERE id=?").run(d.id); } return null; }
    case "dem_signaler": { const c = String(b.p_cible), d = dmGet(c) || dmGet((db.prepare("SELECT demande_id FROM demandes_reponses WHERE id=?").get(c) || {}).demande_id); if (!d) throw avErr("Message introuvable");
      if (db.prepare("INSERT OR IGNORE INTO demandes_signal(demande_id,cible,qui) VALUES(?,?,?)").run(d.id, c, H(me.id + ":" + c)).changes)
        for (const t of ["demandes", "demandes_reponses"]) db.prepare(`UPDATE ${t} SET nb_signal=nb_signal+1, masque=CASE WHEN nb_signal+1>=3 THEN 1 ELSE masque END WHERE id=?`).run(c);
      return null; }
    case "dem_admin": { adm(); if (!["retirer", "retablir"].includes(b.p_action)) throw avErr("Action inconnue"); const c = String(b.p_cible), m = b.p_action === "retirer" ? 1 : 0;
      for (const t of ["demandes", "demandes_reponses"]) db.prepare(`UPDATE ${t} SET masque=?, nb_signal=0 WHERE id=?`).run(m, c); if (!m) db.prepare("DELETE FROM demandes_signal WHERE cible=?").run(c); return null; }
  }
  throw Object.assign(new Error("Fonction inconnue"), { status: 404 });
}

/* ===== HTTP ===== */
const send = (res, code, body) => { res.writeHead(code, { "Content-Type": "application/json; charset=utf-8" }); res.end(body === undefined ? "" : JSON.stringify(body)); };
const err = (res, code, message) => send(res, code, { message });
const readJSON = req => new Promise((ok, ko) => { let d = ""; req.on("data", c => { d += c; if (d.length > 8e6) { ko(new Error("Requête trop volumineuse")); req.destroy(); } }); req.on("end", () => { try { ok(d ? JSON.parse(d) : {}); } catch { ko(new Error("JSON invalide")); } }); });

http.createServer(async (req, res) => {
  const origin = req.headers.origin || "";
  res.setHeader("Access-Control-Allow-Origin", ORIGINS.includes("*") ? "*" : (ORIGINS.includes(origin) ? origin : ORIGINS[0]));
  res.setHeader("Vary", "Origin");
  res.setHeader("X-Content-Type-Options", "nosniff");
  res.setHeader("X-Frame-Options", "DENY");
  res.setHeader("Referrer-Policy", "strict-origin-when-cross-origin");
  res.setHeader("Permissions-Policy", "camera=(), microphone=(), geolocation=()");
  res.setHeader("Access-Control-Allow-Headers", "Content-Type, Authorization, X-API-Key");
  res.setHeader("Access-Control-Allow-Methods", "GET, POST, PUT, PATCH, DELETE, OPTIONS");
  if (req.method === "OPTIONS") return send(res, 204);
  const url = new URL(req.url, "http://x"), p = url.pathname.replace(/\/+$/, "") || "/", ip = req.socket.remoteAddress;
  try {
    const isApi = /^\/(health|auth|data|admin|avis|contenu)(\/|$)/.test(p);
    if (APP && !isApi && req.method === "GET") {
      const f = normalize(join(APP, p === "/" ? "index.html" : decodeURIComponent(p)));
      if (!f.startsWith(APP) || /(^|[\\/])\.|serveur|\.db/.test(f.slice(APP.length))) return err(res, 404, "Introuvable");
      try { const b = await readFile(f); res.writeHead(200, { "Content-Type": MIME[extname(f)] || "application/octet-stream", "Cache-Control": "no-cache" }); return res.end(b); }
      catch { return err(res, 404, "Introuvable"); }
    }
    if (p === "/health") return send(res, 200, { ok: true, nom: "Serveur Loktara" });

    if (p === "/auth/register" && req.method === "POST") {
      const b = await readJSON(req), email = String(b.email || "").trim().toLowerCase();
      if (!b.nom || !b.prenom || !/^\S+@\S+\.\S+$/.test(email) || !b.tel) return err(res, 400, "Champs obligatoires manquants.");
      if (!PW_RE.test(b.password || "")) return err(res, 400, "Mot de passe : 8 caractères minimum, avec majuscule, minuscule et chiffre.");
      let prof = b.profession, sp = b.specialite || null; if (prof === "pediatre") { prof = "specialiste"; sp = sp || "pediatrie"; }
      if (!PROFS.includes(prof)) return err(res, 400, "Profession invalide.");
      if (["resident", "specialiste"].includes(prof)) { if (!SPECS.includes(sp)) return err(res, 400, "Choisissez votre spécialité."); } else sp = null;
      if (q.userByIdent.get(email, String(b.tel).replace(/\s/g, ""))) return err(res, 409, "Un compte existe déjà avec cet e-mail ou ce téléphone.");
      const id = randomUUID(); q.addUser.run(id, b.nom, b.prenom, email, String(b.tel), prof, sp, hashPw(b.password), ADMINS.includes(email) ? 1 : 0, new Date().toISOString());
      return send(res, 201, { token: sign(id), user: pub(q.userById.get(id)) });
    }
    if (p === "/auth/login" && req.method === "POST") {
      if (limited(ip)) return err(res, 429, "Trop de tentatives, réessayez dans 15 minutes.");
      const b = await readJSON(req), id = String(b.identifiant || "").trim().toLowerCase();
      const u = q.userByIdent.get(id, id.replace(/\s/g, ""));
      if (!u || !checkPw(b.password || "", u.hash)) return err(res, 401, "Identifiant ou mot de passe incorrect.");
      return send(res, 200, { token: sign(u.id), user: pub(u) });
    }
    if (p === "/auth/invite" && req.method === "POST") {
      if (!libre()) return err(res, 403, "Un compte est maintenant nécessaire."); const id = "inv:" + randomUUID();
      db.prepare("INSERT INTO invites(id,cree_le) VALUES(?,?)").run(id, new Date().toISOString()); return send(res, 201, { token: sign(id) });
    }
    if (p === "/auth/reset") return err(res, 501, "Réinitialisation par e-mail non configurée : contactez l'administrateur.");

    /* Annuaire public, sans compte (mêmes règles que supabase_v24.sql) */

    /* Routes protégées */
    const uid = verify((req.headers.authorization || "").replace(/^Bearer /, ""));
    const sans = /^\/contenu/.test(p) ? req.method === "GET" : LECTURE.includes(p.replace("/avis/rpc/", ""));
    const me = uid && uid.startsWith("inv:") ? invite(uid) : (uid && q.userById.get(uid)) || (sans ? { ...invite("anon"), anon: true } : null);
    /* Les dossiers d'un invité restent sur son téléphone */
    if (me && me.invite && !/^\/(contenu|avis\/rpc|traduire)/.test(p)) return err(res, 403, "Un compte est nécessaire.");
    if (!me || (me.anon && !libre() && p !== "/avis/rpc/reglage_acces")) return err(res, 401, "Session expirée, reconnectez-vous.");
    if (p === "/auth/logout") return send(res, 204);
    if (p === "/auth/me" && req.method === "GET") return send(res, 200, pub(me));
    if (p === "/auth/me" && req.method === "PATCH") { const b = await readJSON(req); let sp = me.specialite || null;
      if (b.specialite !== undefined && ["resident", "specialiste"].includes(me.profession)) { if (!SPECS.includes(b.specialite)) return err(res, 400, "Spécialité invalide."); sp = b.specialite; }
      q.updUser.run(b.nom ?? me.nom, b.prenom ?? me.prenom, b.tel ?? me.tel, sp, me.id); return send(res, 200, pub(q.userById.get(me.id))); }
    if (p === "/auth/password" && req.method === "POST") { const b = await readJSON(req);
      if (!checkPw(b.ancien || "", me.hash)) return err(res, 400, "Mot de passe actuel incorrect."); if (!PW_RE.test(b.nouveau || "")) return err(res, 400, "Nouveau mot de passe trop faible.");
      q.setHash.run(hashPw(b.nouveau), me.id); return send(res, 204); }
    if (p === "/auth/supprimer" && req.method === "POST") { const b = await readJSON(req);
      if (!checkPw(b.mot_de_passe || "", me.hash)) return err(res, 400, "Mot de passe incorrect.");
      for (const t of ["records", "avis_acces", "avis_quota", "annuaire_votes", "connexions"]) db.prepare(`DELETE FROM ${t} WHERE user_id=?`).run(me.id);
      db.prepare("UPDATE annuaire SET cree_par=NULL WHERE cree_par=?").run(me.id);
      db.prepare("DELETE FROM users WHERE id=?").run(me.id); return send(res, 204); }
    /* Journal des connexions : enregistrement par l'utilisateur, lecture par l'administrateur seulement */
    if (p === "/connexions" && req.method === "POST") { const b = await readJSON(req);
      const type = b.type === "connexion" ? "connexion" : "ouverture", app = String(b.appareil || "").slice(0, 40) || null;
      const der = db.prepare("SELECT at FROM connexions WHERE user_id=? ORDER BY at DESC LIMIT 1").get(me.id);
      if (!der || Date.now() - Date.parse(der.at) > 60e3) db.prepare("INSERT INTO connexions(user_id,at,type,appareil) VALUES(?,?,?,?)").run(me.id, new Date().toISOString(), type, app);
      db.prepare("DELETE FROM connexions WHERE at < ?").run(new Date(Date.now() - 365 * 864e5).toISOString()); return send(res, 204); }
    if (p.startsWith("/admin/connexions")) { if (!pub(me).isAdmin) return err(res, 403, "Réservé à l'administrateur.");
      const jours = Math.max(1, Math.min(366, +(url.searchParams.get("jours") || 30))), depuis = new Date(Date.now() - jours * 864e5).toISOString();
      if (p === "/admin/connexions") return send(res, 200, q.allUsers.all().map(u => { const c = db.prepare("SELECT MAX(at) d, COUNT(*) n, SUM(at > ?) np FROM connexions WHERE user_id=?").get(depuis, u.id), a = db.prepare("SELECT appareil FROM connexions WHERE user_id=? ORDER BY at DESC LIMIT 1").get(u.id);
        return { id: u.id, nom: u.nom, prenom: u.prenom, profession: u.profession, specialite: u.specialite || null, derniere: c.d || null, nb_periode: c.np || 0, nb_total: c.n || 0, appareil: a ? a.appareil : null }; }).sort((x, y) => (y.derniere || "").localeCompare(x.derniere || "")));
      if (p === "/admin/connexions/jours") return send(res, 200, db.prepare("SELECT substr(at,1,10) jour, COUNT(DISTINCT user_id) utilisateurs, COUNT(*) connexions FROM connexions WHERE at > ? GROUP BY 1 ORDER BY 1").all(depuis));
      const m = p.match(/^\/admin\/connexions\/([\w-]+)$/); if (m) return send(res, 200, db.prepare("SELECT at, type, appareil FROM connexions WHERE user_id=? ORDER BY at DESC LIMIT 200").all(m[1])); }
    if (p === "/admin/users") { if (!pub(me).isAdmin) return err(res, 403, "Réservé à l'administrateur."); return send(res, 200, q.allUsers.all().map(pub)); }

    /* Traduction anglais → français (facultatif) : DEEPL_API_KEY dans l'environnement du serveur */
    if (p === "/traduire" && req.method === "POST") {
      const key = process.env.DEEPL_API_KEY;
      if (!key) return err(res, 501, "Traduction non configurée sur ce serveur.");
      const b = await readJSON(req), textes = Array.isArray(b.textes) ? b.textes.filter(t => typeof t === "string").slice(0, 60) : [];
      if (!textes.length) return err(res, 400, "Aucun texte à traduire.");
      if (textes.reduce((a, t) => a + t.length, 0) > 30000) return err(res, 413, "Texte trop long (30 000 caractères maximum).");
      const base = key.endsWith(":fx") ? "https://api-free.deepl.com" : "https://api.deepl.com";
      const r = await fetch(base + "/v2/translate", { method: "POST", headers: { Authorization: "DeepL-Auth-Key " + key, "Content-Type": "application/json" },
        body: JSON.stringify({ text: textes, target_lang: "FR", formality: "prefer_more", preserve_formatting: true, context: String(b.contexte || "").slice(0, 500) || undefined }) });
      if (!r.ok) return err(res, 502, r.status === 456 ? "Quota DeepL du mois atteint." : "DeepL : erreur " + r.status);
      const j = await r.json();
      return send(res, 200, { traductions: j.translations.map(t => t.text), moteur: "DeepL" });
    }
    /* Contenu pédagogique protégé : lecture pour les connectés, écriture pour l'administrateur */
    if (p === "/contenu/meta" && req.method === "GET") { const r = db.prepare("SELECT data FROM contenus WHERE id='meta'").get(); return send(res, 200, r && soignantOk(me) ? { data: JSON.parse(r.data) } : null); }
    if (p === "/contenu" && req.method === "GET") { if (!soignantOk(me)) return send(res, 200, []); const ids = url.searchParams.get("ids"), que = url.searchParams.get("in"), choix = que === null ? null : new Set(que.split(",")); return send(res, 200, db.prepare("SELECT id, data FROM contenus").all().filter(r => !choix || choix.has(r.id)).map(r => ids ? { id: r.id } : { id: r.id, data: JSON.parse(r.data) })); }
    const cm = p.match(/^\/contenu\/(.+)$/);
    if (cm && (req.method === "PUT" || req.method === "DELETE")) {
      if (!pub(me).isAdmin) return err(res, 403, "Réservé à l'administrateur.");
      const id = decodeURIComponent(cm[1]); if (!/^(meta|[A-Z_]+#\d+)$/.test(id)) return err(res, 400, "Identifiant invalide.");
      if (req.method === "DELETE") { db.prepare("DELETE FROM contenus WHERE id=?").run(id); return send(res, 204); }
      const b = await readJSON(req); if (b.data == null) return err(res, 400, "Données manquantes.");
      db.prepare("INSERT INTO contenus(id,data,maj) VALUES(?,?,?) ON CONFLICT(id) DO UPDATE SET data=excluded.data,maj=excluded.maj").run(id, JSON.stringify(b.data), new Date().toISOString()); return send(res, 204);
    }
    const ar = p.match(/^\/avis\/rpc\/([a-z_]+)$/);
    if (ar && req.method === "POST") { try { return send(res, 200, avRpc(ar[1], await readJSON(req), me) ?? null); } catch (e) { if (e.status) return err(res, e.status, e.message); throw e; } }
    const m = p.match(/^\/data\/([a-z_]+)(?:\/(.+))?$/);
    if (m && COLS.has(m[1])) {
      const [, col, rid] = m, id = rid && decodeURIComponent(rid);
      if (req.method === "GET" && !id) { const rows = SHARED_READ.has(col) ? q.listAll.all(col) : q.list.all(col, me.id); return send(res, 200, rows.map(r => JSON.parse(r.data))); }
      if (col === "evc" && req.method !== "GET" && !["generaliste", "specialiste"].includes(me.profession) && !pub(me).isAdmin) return err(res, 403, "Seuls les médecins peuvent modifier la banque EVC.");
      if (req.method === "PUT" && id) {
        const o = await readJSON(req);
        if (!o || typeof o !== "object" || Array.isArray(o)) return err(res, 400, "Données invalides.");
        o.id = id; o.updatedAt = new Date().toISOString();
        const body = JSON.stringify(o);
        const lim = SHARED_READ.has(col) ? MAX_SHARED : MAX_REC;
        if (Buffer.byteLength(body) > lim) return err(res, 413, `Enregistrement trop volumineux (max ${Math.round(lim / 1000)} Ko).`);
        q.put.run(col, id, me.id, body, o.updatedAt);
        return send(res, 200, o);
      }
      if (req.method === "DELETE" && id) { q.del.run(col, id, me.id); return send(res, 204); }
    }
    return err(res, 404, "Route inconnue.");
  } catch (e) { console.error(e); return err(res, 500, e.message || "Erreur interne"); }
}).listen(PORT, () => console.log(`Loktara — API prête sur http://localhost:${PORT}`));
