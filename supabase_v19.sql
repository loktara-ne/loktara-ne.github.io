-- =====================================================================
--  LOKTARA — version 19
--   1. Nouvelles spécialités : Médecine physique et réadaptation (mpr),
--      Dermatologie, Chirurgie viscérale et digestive
--   2. « Où trouver ? » : type « Clinique », position GPS, source,
--      premières cliniques et pharmacies de Niamey (annuaires publics, à confirmer)
--   3. Notifications push (Avis de spécialiste et Où trouver ?) — sans lien
--      entre un téléphone et le nom d'un membre (anonymat des avis préservé)
--  À exécuter une fois dans Supabase > SQL Editor > New query > Run
--  (après supabase_v18.sql ; peut être relancé sans risque)
-- =====================================================================

-- ---------- 1. Liste des spécialités acceptées ----------
create or replace function public.specialite_ok(s text) returns boolean
language sql immutable as $$
  select s in ('pediatrie','infectiologie','nephrologie','pneumologie','cardiologie','traumatologie',
               'chirurgie','hematologie','medecine_interne','anesthesie','urgences',
               'rhumatologie','radiologie','neurologie',
               'ophtalmologie','gyneco_obstetrique','anatomopathologie',
               'mpr','dermatologie','chirurgie_viscerale') $$;

do $$ declare c text; begin
  for c in select conname from pg_constraint
            where conrelid = 'public.annuaire'::regclass and contype = 'c'
              and (pg_get_constraintdef(oid) ilike '%specialites%' or pg_get_constraintdef(oid) ilike '%''imagerie''%') loop
    execute format('alter table public.annuaire drop constraint %I', c);
  end loop; end $$;
alter table public.annuaire add constraint annuaire_specialites_check check (
  specialites <@ array['pediatrie','infectiologie','nephrologie','pneumologie','cardiologie','traumatologie',
                       'chirurgie','hematologie','medecine_interne','anesthesie','urgences',
                       'rhumatologie','radiologie','neurologie',
                       'ophtalmologie','gyneco_obstetrique','anatomopathologie',
                       'mpr','dermatologie','chirurgie_viscerale']::text[]);

-- ---------- 2. « Où trouver ? » : cliniques, GPS, source ----------
alter table public.annuaire add constraint annuaire_type_check
  check (type in ('imagerie', 'laboratoire', 'consultation', 'pharmacie', 'hopital', 'clinique'));
alter table public.annuaire add column if not exists lat double precision;
alter table public.annuaire add column if not exists lng double precision;
alter table public.annuaire add column if not exists source text;
do $$ begin
  alter table public.annuaire add constraint annuaire_gps_check
    check ((lat is null and lng is null) or (lat between -90 and 90 and lng between -180 and 180));
exception when duplicate_object then null; end $$;
do $$ begin
  alter table public.annuaire add constraint annuaire_source_check check (source is null or length(source) <= 200);
exception when duplicate_object then null; end $$;

create or replace function public.annu_json(e public.annuaire) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('id', e.id, 'type', e.type, 'nom', e.nom, 'secteur', e.secteur, 'ville', e.ville,
    'quartier', e.quartier, 'tel', e.tel, 'horaires', e.horaires, 'offres', e.offres, 'specialites', to_jsonb(e.specialites),
    'prix', e.prix, 'infos', e.infos, 'cree_le', e.cree_le, 'maj_le', e.maj_le, 'confirme_le', e.confirme_le,
    'nb_confirm', e.nb_confirm, 'nb_signal', e.nb_signal, 'masque', e.masque,
    'lat', e.lat, 'lng', e.lng, 'source', e.source,
    'confirme_par_moi', exists(select 1 from public.annuaire_votes v where v.entree = e.id and v.user_id = auth.uid()
                               and v.sorte = 'ok' and v.le > now() - interval '7 days'),
    'signale_par_moi', exists(select 1 from public.annuaire_votes v where v.entree = e.id and v.user_id = auth.uid() and v.sorte = 'signal')) $$;

create or replace function public.annu_num(t text) returns double precision
language sql immutable as $$
  select case when btrim(coalesce(t, '')) ~ '^-?[0-9]{1,3}(\.[0-9]{1,8})?$' then btrim(t)::double precision end $$;

create or replace function public.annu_enregistrer(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare e public.annuaire; n int; sps text[]; vid uuid; deja boolean;
  t text := nullif(btrim(p->>'type'), ''); nm text := nullif(btrim(p->>'nom'), ''); vi text := nullif(btrim(p->>'ville'), '');
  la double precision := public.annu_num(p->>'lat'); lo double precision := public.annu_num(p->>'lng');
begin
  if not public.annu_peut() then raise exception 'Seuls les soignants dont l''accès est validé peuvent compléter l''annuaire'; end if;
  if jsonb_typeof(p) <> 'object' then raise exception 'Fiche invalide'; end if;
  if t is null or nm is null or vi is null then raise exception 'Type, nom et ville sont obligatoires'; end if;
  if la is null or lo is null or la not between -90 and 90 or lo not between -180 and 180 then la := null; lo := null; end if;
  insert into public.avis_quota(user_id, jour, n_annu) values (auth.uid(), current_date, 1)
    on conflict (user_id, jour) do update set n_annu = avis_quota.n_annu + 1 returning n_annu into n;
  if n > 40 then raise exception 'Limite de 40 enregistrements par jour atteinte'; end if;
  select coalesce(array_agg(distinct x), '{}') into sps
    from jsonb_array_elements_text(case when jsonb_typeof(p->'specialites') = 'array' then p->'specialites' else '[]'::jsonb end) x
   where public.specialite_ok(x);
  if p ? 'id' and nullif(p->>'id', '') is not null then
    vid := (p->>'id')::uuid;
    update public.annuaire set type = t, nom = left(nm, 120), secteur = nullif(p->>'secteur', ''), ville = left(vi, 60),
      quartier = left(nullif(btrim(p->>'quartier'), ''), 80), tel = left(nullif(btrim(p->>'tel'), ''), 40),
      horaires = left(nullif(btrim(p->>'horaires'), ''), 160), offres = left(coalesce(btrim(p->>'offres'), ''), 1500),
      specialites = sps, prix = left(nullif(btrim(p->>'prix'), ''), 300), infos = left(nullif(btrim(p->>'infos'), ''), 500),
      lat = coalesce(la, case when p ? 'lat' then null else lat end), lng = coalesce(lo, case when p ? 'lng' then null else lng end),
      maj_le = now(), confirme_le = now(), nb_signal = 0
     where id = vid and (not masque or public.is_admin()) returning * into e;
    if e.id is null then raise exception 'Fiche introuvable'; end if;
    delete from public.annuaire_votes where entree = vid and sorte = 'signal';
    select exists(select 1 from public.annuaire_votes where entree = vid and user_id = auth.uid() and sorte = 'ok') into deja;
    if not deja then update public.annuaire set nb_confirm = nb_confirm + 1 where id = vid returning * into e; end if;
  else
    insert into public.annuaire(type, nom, secteur, ville, quartier, tel, horaires, offres, specialites, prix, infos, lat, lng, cree_par)
    values (t, left(nm, 120), nullif(p->>'secteur', ''), left(vi, 60), left(nullif(btrim(p->>'quartier'), ''), 80),
      left(nullif(btrim(p->>'tel'), ''), 40), left(nullif(btrim(p->>'horaires'), ''), 160), left(coalesce(btrim(p->>'offres'), ''), 1500),
      sps, left(nullif(btrim(p->>'prix'), ''), 300), left(nullif(btrim(p->>'infos'), ''), 500), la, lo, auth.uid())
    returning * into e;
  end if;
  insert into public.annuaire_votes(entree, user_id, sorte) values (e.id, auth.uid(), 'ok')
    on conflict (entree, user_id, sorte) do update set le = now();
  return public.annu_json(e);
end $$;

-- Premières fiches de Niamey, relevées dans des annuaires publics (décembre 2026).
-- Elles s'affichent « À confirmer » tant qu'aucun soignant ne les a vérifiées.
-- Position GPS seulement quand l'annuaire donne un « plus code » Google ; sinon vide,
-- à compléter sur place avec le bouton « Ma position actuelle ».
insert into public.annuaire(type, nom, secteur, ville, quartier, tel, horaires, offres, lat, lng, source, nb_confirm, confirme_le, cree_par)
select v.type, v.nom, nullif(v.secteur, ''), 'Niamey', nullif(v.quartier, ''), nullif(v.tel, ''), nullif(v.horaires, ''), v.offres,
       v.lat, v.lng, v.source, 0, now(), null
  from (values
  -- Hôpitaux
  ('hopital','Hôpital National de Niamey','public','Goudel (plus code G472+5F2)','+227 20 72 38 10','','Urgences, hospitalisation, spécialités',13.51289::float8,2.10114::float8,'goafricaonline.com — Hôpitaux (12/2026)'),
  ('hopital','Hôpital des enfants CURE (CURE Children''s Hospital)','confessionnel','Lazaret','+227 20 35 15 94','','Chirurgie orthopédique et plastique de l''enfant (WhatsApp +227 92 21 12 61)',null,null,'Annuaire public de l''hôpital CURE (12/2026)'),
  ('hopital','Hôpital Général de Référence','public','','+227 90 37 06 05 / 92 22 06 22','','Urgences, hospitalisation, spécialités',null,null,'Ambassade de Suisse — numéros utiles (2020)'),
  ('hopital','Maternité Issaka Gazobi','public','','+227 20 73 35 50','','Maternité, accouchements, gynécologie-obstétrique',null,null,'goafricaonline.com (12/2026)'),
  -- Cliniques
  ('clinique','Polyclinique Magori','prive','Av. de la Liberté, rond-point 6e','+227 20 74 12 91','','Clinique pluridisciplinaire',null,null,'goafricaonline.com ; Ambassade de Suisse'),
  ('clinique','Clinique Gamkalley','prive','Corniche Gamkalley','+227 94 25 95 82 / 80 07 56 04','Urgences 24 h/24','Urgences, examens courants, transferts',null,null,'Ministère japonais des Affaires étrangères (12/2026)'),
  ('clinique','Clinique Jean Kaba','prive','Rue Pdt Heinrich Lübke, Terminus','+227 20 73 21 08 / 20 73 26 52','8 h-12 h 30 et 15 h 30-18 h 30 ; urgences 24 h/24','Consultations, spécialistes sur rendez-vous',null,null,'Ministère japonais des Affaires étrangères (12/2026)'),
  ('clinique','Clinique pédiatrique Fanta','prive','Gaweye, av. de l''Africa (F4PH+9V5)','+227 20 74 11 72 / 21 76 77 32','','Pédiatrie',13.48589,2.12973,'goafricaonline.com (12/2026)'),
  ('clinique','Clinique La Mathère','prive','','+227 20 75 38 70','','',null,null,'goafricaonline.com (12/2026)'),
  ('clinique','Clinique médicale Afoua','prive','','+227 20 75 34 39','','',null,null,'goafricaonline.com (12/2026)'),
  ('clinique','Clinique médicale Lacouroussou','prive','','+227 20 73 39 39','','',null,null,'goafricaonline.com (12/2026)'),
  ('clinique','Clinique Talfi','prive','','+227 20 73 31 54','','',null,null,'goafricaonline.com (12/2026)'),
  ('clinique','Clinique médicale Sonuci','prive','Koubia, Yantala','+227 92 32 09 00','','Médecine générale',null,null,'goafricaonline.com (12/2026)'),
  ('clinique','Clinique de la Cité','prive','Poudrière','+227 20 74 07 42','','',null,null,'goafricaonline.com (12/2026)'),
  ('clinique','Clinique Rahama','prive','Lazaret (H44F+59V)','+227 81 79 58 18','','',13.55549,2.12342,'goafricaonline.com (12/2026)'),
  ('clinique','Clinique Couronne Nord','prive','','+227 20 73 42 10','','',null,null,'goafricaonline.com (12/2026)'),
  ('clinique','Polyclinique Alhamdoulilahi','prive','','+227 20 73 38 90','','',null,null,'goafricaonline.com (12/2026)'),
  ('clinique','Polyclinique Al-Affiya','prive','Aéroport','+227 99 36 60 24','','Médecine générale',null,null,'goafricaonline.com (12/2026)'),
  ('consultation','Cabinet médical Gremadi','prive','Yantala (H37X+M59)','+227 20 32 09 31','','Consultations',13.56416,2.09798,'goafricaonline.com (12/2026)'),
  -- Pharmacies
  ('pharmacie','ONPPC — Pharmacie populaire Rive droite','public','Rive droite','+227 20 73 54 40','','Médicaments',null,null,'goafricaonline.com (12/2026)'),
  ('pharmacie','ONPPC — Pharmacie populaire Soni Ali Ber','public','','+227 20 73 49 71','','Médicaments',null,null,'goafricaonline.com (12/2026)'),
  ('pharmacie','ONPPC — Pharmacie populaire Talladjé','public','Talladjé','+227 20 74 14 52','','Médicaments',null,null,'goafricaonline.com (12/2026)'),
  ('pharmacie','ONPPC — Pharmacie populaire Banizoumbou','public','Banizoumbou','+227 20 73 81 97','','Médicaments',null,null,'goafricaonline.com (12/2026)'),
  ('pharmacie','Pharmacie 2e Forage','prive','Yantala','+227 20 73 33 38','','Médicaments',null,null,'goafricaonline.com (12/2026)'),
  ('pharmacie','Pharmacie 7 Thérapies','prive','Bobiel','+227 21 66 21 58','','Médicaments',null,null,'goafricaonline.com (12/2026)'),
  ('pharmacie','Pharmacie Arewa','prive','Abidjan (G4JF+H7M)','+227 20 73 35 05','','Médicaments',13.53146,2.12317,'goafricaonline.com (12/2026)'),
  ('pharmacie','Pharmacie Carrefour Sixième','prive','','+227 20 74 18 18','','Médicaments',null,null,'goafricaonline.com (12/2026)'),
  ('pharmacie','Pharmacie Château 1','prive','Deizeibon','+227 20 75 31 25','','Médicaments',null,null,'goafricaonline.com (12/2026)'),
  ('pharmacie','Pharmacie Château 8','prive','Boukoki','+227 20 75 24 02','','Médicaments',null,null,'goafricaonline.com (12/2026)'),
  ('pharmacie','Pharmacie Dan Gao','prive','Filingué','+227 20 74 03 36','','Médicaments',null,null,'goafricaonline.com (12/2026)'),
  ('pharmacie','Pharmacie de l''Avenir','prive','Plateau','+227 20 75 58 69','','Médicaments',null,null,'goafricaonline.com (12/2026)'),
  ('pharmacie','Pharmacie Dar-es-Salam','prive','Av. Mounio','+227 20 35 08 60','','Médicaments',null,null,'goafricaonline.com (12/2026)'),
  ('pharmacie','Pharmacie des Arènes','prive','Nouveau marché','+227 20 74 16 11','','Médicaments',null,null,'goafricaonline.com (12/2026)'),
  ('pharmacie','Pharmacie du Collège Lako','prive','Face au marché de Katako','+227 20 73 33 77','','Médicaments',null,null,'goafricaonline.com (12/2026)'),
  ('pharmacie','Pharmacie Mouloud','prive','Village de la Francophonie (H483+GGP)','+227 20 32 02 73','','Médicaments',13.56634,2.10383,'goafricaonline.com (12/2026)'),
  ('pharmacie','Pharmacie Recasement','prive','Yantala','+227 20 35 03 88','','Médicaments',null,null,'goafricaonline.com (12/2026)'),
  ('pharmacie','Central Pharm','prive','Av. du Travail, zone industrielle','+227 20 74 15 89','','Médicaments',null,null,'goafricaonline.com (12/2026)'),
  ('pharmacie','Pharmacie Saye','prive','','+227 96 96 05 47','','Médicaments',null,null,'Annuaire Ubipharm (12/2026)'),
  ('pharmacie','Dogoney Pharmacie','prive','Yantala (G3WW+J97)','','','Médicaments',13.54654,2.09592,'goafricaonline.com (12/2026)'),
  ('pharmacie','Pharmacie Bourja','prive','Yantala, RN1 (G3MH+XF7)','','','Médicaments',13.53491,2.07867,'goafricaonline.com (12/2026)'),
  ('pharmacie','Pharmacie Francophonie','prive','Village de la Francophonie (H486+V52)','','','Médicaments',13.56714,2.11039,'goafricaonline.com (12/2026)')
  ) as v(type, nom, secteur, quartier, tel, horaires, offres, lat, lng, source)
 where not exists (select 1 from public.annuaire a where lower(a.nom) = lower(v.nom) and lower(a.ville) = 'niamey');

-- ---------- 3. Notifications push ----------
-- Aucune table ne relie un téléphone à un membre : l'abonnement garde seulement
-- la spécialité pour laquelle le téléphone reçoit les nouvelles demandes.
create table if not exists public.push_config (
  id        int primary key default 1 check (id = 1),
  vapid_pub text,
  vapid_jwk jsonb,
  fn_url    text,
  annu_le   timestamptz);
insert into public.push_config(id) values (1) on conflict (id) do nothing;

create table if not exists public.push_abos (
  endpoint    text primary key check (endpoint ~ '^https://' and length(endpoint) <= 800),
  p256dh      text not null check (length(p256dh) between 60 and 120),
  auth        text not null check (length(auth) between 16 and 40),
  specialite  text,
  avis        boolean not null default true,
  annu        boolean not null default false,
  maj_le      timestamptz not null default now());

create table if not exists public.push_tickets (
  ticket_hash text not null,
  endpoint    text not null references public.push_abos(endpoint) on delete cascade,
  cree_le     timestamptz not null default now(),
  primary key (ticket_hash, endpoint));

create table if not exists public.push_file (
  id      bigserial primary key,
  sorte   text not null check (sorte in ('avis', 'ticket', 'annu')),
  filtre  jsonb not null default '{}',
  titre   text not null,
  corps   text not null default '',
  url     text not null default '#avis',
  tag     text not null default 'pg-push',
  cree_le timestamptz not null default now());

alter table public.push_config  enable row level security;
alter table public.push_abos    enable row level security;
alter table public.push_tickets enable row level security;
alter table public.push_file    enable row level security;
revoke all on public.push_config, public.push_abos, public.push_tickets, public.push_file from anon, authenticated;
revoke all on sequence public.push_file_id_seq from anon, authenticated;

create or replace function public.push_spec_label(k text) returns text
language sql immutable as $$
  select case k when 'pediatrie' then 'pédiatrie' when 'infectiologie' then 'infectiologie' when 'nephrologie' then 'néphrologie'
    when 'pneumologie' then 'pneumologie' when 'cardiologie' then 'cardiologie' when 'traumatologie' then 'traumatologie-orthopédie'
    when 'chirurgie' then 'chirurgie' when 'hematologie' then 'hématologie' when 'medecine_interne' then 'médecine interne'
    when 'anesthesie' then 'anesthésie-réanimation' when 'urgences' then 'médecine d''urgence' when 'rhumatologie' then 'rhumatologie'
    when 'radiologie' then 'radiologie' when 'neurologie' then 'neurologie' when 'ophtalmologie' then 'ophtalmologie'
    when 'gyneco_obstetrique' then 'gynécologie-obstétrique' when 'anatomopathologie' then 'anatomie pathologique'
    when 'mpr' then 'médecine physique et réadaptation' when 'dermatologie' then 'dermatologie'
    when 'chirurgie_viscerale' then 'chirurgie viscérale' else coalesce(k, '') end $$;

-- Réveille la fonction d'envoi (si l'extension pg_net est active) ; sinon l'application s'en charge
create or replace function public.push_reveil() returns void
language plpgsql security definer set search_path = public as $$
declare u text;
begin
  select fn_url into u from public.push_config where id = 1;
  if u is null or to_regproc('net.http_post') is null then return; end if;
  begin
    execute 'select net.http_post(url := $1, body := ''{}''::jsonb, headers := ''{"Content-Type":"application/json"}''::jsonb)' using u;
  exception when others then null; end;
end $$;

create or replace function public.push_t_avis() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.push_file(sorte, filtre, titre, corps, url, tag)
  values ('avis', jsonb_build_object('sp', new.specialite, 'exclure', new.ticket_hash), '💬 Nouvelle demande d''avis',
          'Un confrère sollicite un avis en ' || public.push_spec_label(new.specialite), '#avis-' || new.id, 'avis-' || new.id);
  perform public.push_reveil();
  return null;
end $$;
drop trigger if exists push_avis on public.avis;
create trigger push_avis after insert on public.avis for each row execute function public.push_t_avis();

create or replace function public.push_t_reponse() returns trigger
language plpgsql security definer set search_path = public as $$
declare a public.avis; ts text[];
begin
  select * into a from public.avis where id = new.avis_id;
  if a.id is null then return null; end if;
  if new.par_demandeur then
    select coalesce(array_agg(distinct r.ticket_hash), '{}') into ts from public.avis_reponses r
     where r.avis_id = a.id and not r.par_demandeur;
    if cardinality(ts) = 0 then return null; end if;
    insert into public.push_file(sorte, filtre, titre, corps, url, tag)
    values ('ticket', jsonb_build_object('t', to_jsonb(ts)), '💬 Le demandeur a ajouté une précision',
            'Sur une demande d''avis en ' || public.push_spec_label(a.specialite), '#avis-' || a.id, 'avis-' || a.id);
  else
    insert into public.push_file(sorte, filtre, titre, corps, url, tag)
    values ('ticket', jsonb_build_object('t', jsonb_build_array(a.ticket_hash)), '✅ Nouvelle réponse à votre demande d''avis',
            'Un confrère en ' || public.push_spec_label(a.specialite) || ' vous a répondu', '#avis-mes', 'avis-mes');
  end if;
  perform public.push_reveil();
  return null;
end $$;
drop trigger if exists push_reponse on public.avis_reponses;
create trigger push_reponse after insert on public.avis_reponses for each row execute function public.push_t_reponse();

-- Nouveau lieu ajouté par un soignant : au plus une notification toutes les 3 heures
create or replace function public.push_t_annu() returns trigger
language plpgsql security definer set search_path = public as $$
declare d timestamptz;
begin
  if new.cree_par is null then return null; end if;
  select annu_le into d from public.push_config where id = 1 for update;
  if d is not null and d > now() - interval '3 hours' then return null; end if;
  update public.push_config set annu_le = now() where id = 1;
  insert into public.push_file(sorte, filtre, titre, corps, url, tag)
  values ('annu', '{}', '📍 Nouveau lieu dans « Où trouver ? »', new.nom || ' — ' || new.ville, '#trouver', 'annu');
  perform public.push_reveil();
  return null;
end $$;
drop trigger if exists push_annu on public.annuaire;
create trigger push_annu after insert on public.annuaire for each row execute function public.push_t_annu();

-- Clé publique pour s'abonner (null tant que la fonction d'envoi n'est pas installée)
create or replace function public.push_cle() returns text
language sql stable security definer set search_path = public as $$
  select vapid_pub from public.push_config where id = 1 and auth.uid() is not null $$;

-- Abonner ce téléphone. La spécialité est déterminée par le serveur (accès Avis validé), jamais par l'appareil.
create or replace function public.push_abonner(p_sub jsonb, p_avis boolean, p_annu boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare ep text := p_sub->>'endpoint'; k1 text := p_sub->'keys'->>'p256dh'; k2 text := p_sub->'keys'->>'auth';
  sp text := public.avis_repondant();
begin
  if auth.uid() is null then raise exception 'Connexion requise'; end if;
  if ep is null or ep !~ '^https://' or k1 is null or k2 is null then raise exception 'Abonnement invalide'; end if;
  insert into public.push_abos(endpoint, p256dh, auth, specialite, avis, annu, maj_le)
  values (left(ep, 800), k1, k2, sp, coalesce(p_avis, true), coalesce(p_annu, false), now())
  on conflict (endpoint) do update set p256dh = excluded.p256dh, auth = excluded.auth, specialite = excluded.specialite,
    avis = excluded.avis, annu = excluded.annu, maj_le = now();
  return jsonb_build_object('ok', true, 'specialite', sp);
end $$;

create or replace function public.push_desabonner(p_endpoint text) returns void
language sql security definer set search_path = public as $$
  delete from public.push_abos where endpoint = p_endpoint and auth.uid() is not null $$;

-- Suivre une demande (demandeur) ou une discussion (répondant) avec le ticket secret de l'appareil
create or replace function public.push_suivre(p_ticket text, p_endpoint text) returns boolean
language plpgsql security definer set search_path = public as $$
declare th text := public.avis_h(p_ticket);
begin
  if auth.uid() is null then raise exception 'Connexion requise'; end if;
  if length(coalesce(p_ticket, '')) < 32 then return false; end if;
  if not exists(select 1 from public.push_abos where endpoint = p_endpoint) then return false; end if;
  if not exists(select 1 from public.avis where ticket_hash = th)
     and not exists(select 1 from public.avis_reponses where ticket_hash = th) then return false; end if;
  insert into public.push_tickets(ticket_hash, endpoint) values (th, p_endpoint) on conflict do nothing;
  return true;
end $$;

-- ----- Réservé à la fonction d'envoi (clé secrète côté serveur) -----
create or replace function public.push_srv_config() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('vapid_pub', vapid_pub, 'vapid_jwk', vapid_jwk, 'fn_url', fn_url) from public.push_config where id = 1 $$;

create or replace function public.push_srv_init(p_pub text, p_jwk jsonb, p_url text) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  update public.push_config set vapid_pub = coalesce(vapid_pub, p_pub), vapid_jwk = coalesce(vapid_jwk, p_jwk),
    fn_url = coalesce(nullif(p_url, ''), fn_url) where id = 1;
  return public.push_srv_config() - 'vapid_jwk';
end $$;

create or replace function public.push_srv_lot() returns jsonb
language plpgsql security definer set search_path = public as $$
declare f record; out jsonb := '[]'::jsonb; subs jsonb;
begin
  delete from public.push_tickets where cree_le < now() - interval '15 days';
  delete from public.push_abos where maj_le < now() - interval '90 days';
  delete from public.push_file where cree_le < now() - interval '1 day';
  for f in select * from public.push_file order by id limit 40 for update skip locked loop
    if f.sorte = 'avis' then
      select coalesce(jsonb_agg(jsonb_build_object('endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth)), '[]') into subs
        from public.push_abos s where s.avis and s.specialite = f.filtre->>'sp'
         and not exists(select 1 from public.push_tickets t where t.endpoint = s.endpoint and t.ticket_hash = f.filtre->>'exclure');
    elsif f.sorte = 'ticket' then
      select coalesce(jsonb_agg(distinct jsonb_build_object('endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth)), '[]') into subs
        from public.push_abos s join public.push_tickets t on t.endpoint = s.endpoint
       where t.ticket_hash in (select jsonb_array_elements_text(f.filtre->'t'));
    else
      select coalesce(jsonb_agg(jsonb_build_object('endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth)), '[]') into subs
        from public.push_abos s where s.annu;
    end if;
    if jsonb_array_length(subs) > 0 then
      out := out || jsonb_build_array(jsonb_build_object('t', f.titre, 'b', f.corps, 'u', f.url, 'g', f.tag, 'subs', subs));
    end if;
    delete from public.push_file where id = f.id;
  end loop;
  return out;
end $$;

create or replace function public.push_srv_morts(p_endpoints text[]) returns void
language sql security definer set search_path = public as $$
  delete from public.push_abos where endpoint = any(p_endpoints) $$;

-- ---------- 4. Droits ----------
do $$ declare f text; begin
  foreach f in array array['push_cle()', 'push_abonner(jsonb,boolean,boolean)', 'push_desabonner(text)', 'push_suivre(text,text)'] loop
    execute 'revoke all on function public.' || f || ' from public, anon';
    execute 'grant execute on function public.' || f || ' to authenticated';
  end loop;
  foreach f in array array['push_srv_config()', 'push_srv_init(text,jsonb,text)', 'push_srv_lot()', 'push_srv_morts(text[])'] loop
    execute 'revoke all on function public.' || f || ' from public, anon, authenticated';
    execute 'grant execute on function public.' || f || ' to service_role';
  end loop;
  foreach f in array array['push_reveil()', 'push_t_avis()', 'push_t_reponse()', 'push_t_annu()', 'annu_num(text)'] loop
    execute 'revoke all on function public.' || f || ' from public, anon, authenticated';
  end loop;
end $$;

-- Extension d'appel HTTP (envoi immédiat des notifications). Sans elle, l'envoi se fait
-- quand un membre ouvre l'application : rien ne se bloque.
do $$ begin create extension if not exists pg_net; exception when others then null; end $$;

-- Vérification : doit afficher une ligne avec des valeurs « true » et un nombre de lieux
select public.specialite_ok('mpr') as mpr_ok,
       public.specialite_ok('dermatologie') as dermato_ok,
       public.specialite_ok('chirurgie_viscerale') as visc_ok,
       (select count(*) from public.annuaire where source is not null) as lieux_importes,
       to_regclass('public.push_abos') is not null as push_ok;
