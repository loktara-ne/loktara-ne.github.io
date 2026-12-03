-- =====================================================================
--  LOKTARA (ex-Guide de Pédiatrie) — version 13
--  À exécuter une fois dans Supabase > SQL Editor > New query > Run
--  (après les versions 3 à 12 ; peut être relancé sans risque)
--
--  1. Profils : étudiant, résident, généraliste, spécialiste.
--     Résidents et spécialistes ont une spécialité (11 au choix).
--     Les anciens « pédiatres » deviennent « spécialiste – pédiatrie »,
--     les anciens résidents « résident – pédiatrie ».
--  2. Avis de spécialiste : le demandeur choisit la spécialité ; seuls les
--     spécialistes et résidents AUTORISÉS de cette spécialité voient la
--     demande. Anonymat inchangé : aucune table d'avis ne contient
--     d'identifiant d'utilisateur.
--  3. « Où trouver ? » : annuaire participatif (imagerie, laboratoires,
--     consultations, pharmacies, hôpitaux). Lecture : tout membre connecté.
--     Écriture et confirmation : membres dont l'accès Avis est validé.
-- =====================================================================

-- ---------- 0. Liste des spécialités ----------
create or replace function public.specialite_ok(s text) returns boolean
language sql immutable as $$
  select s in ('pediatrie','infectiologie','nephrologie','pneumologie','cardiologie','traumatologie',
               'chirurgie','hematologie','medecine_interne','anesthesie','urgences') $$;

-- ---------- 1. Profils ----------
alter table public.profiles add column if not exists specialite text;
do $$ declare c text; begin
  for c in select conname from pg_constraint
            where conrelid = 'public.profiles'::regclass and contype = 'c'
              and (pg_get_constraintdef(oid) ilike '%profession%' or pg_get_constraintdef(oid) ilike '%specialite%') loop
    execute format('alter table public.profiles drop constraint %I', c);
  end loop; end $$;
update public.profiles set profession = 'specialiste', specialite = coalesce(specialite, 'pediatrie') where profession = 'pediatre';
update public.profiles set specialite = coalesce(specialite, 'pediatrie') where profession = 'resident';
update public.profiles set specialite = null where profession in ('etudiant', 'generaliste');
alter table public.profiles add constraint profiles_profession_check
  check (profession in ('etudiant', 'resident', 'generaliste', 'specialiste'));
alter table public.profiles add constraint profiles_specialite_check check (
  (profession in ('resident', 'specialiste') and specialite is not null and public.specialite_ok(specialite))
  or (profession in ('etudiant', 'generaliste') and specialite is null));
grant update (specialite) on public.profiles to authenticated;

create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  prof text := coalesce(nullif(new.raw_user_meta_data->>'profession', ''), 'etudiant');
  sp   text := nullif(new.raw_user_meta_data->>'specialite', '');
begin
  if prof = 'pediatre' then prof := 'specialiste'; sp := coalesce(sp, 'pediatrie'); end if;
  if prof not in ('resident', 'specialiste') then sp := null; end if;
  insert into public.profiles (id, nom, prenom, email, tel, profession, specialite)
  values (new.id,
          coalesce(new.raw_user_meta_data->>'nom', ''),
          coalesce(new.raw_user_meta_data->>'prenom', ''),
          new.email,
          new.raw_user_meta_data->>'tel',
          prof, sp);
  return new;
end; $$;

-- Dossiers patients et consultations : généralistes et spécialistes
create or replace function public.is_pediatre() returns boolean
language sql stable security definer set search_path = public as $$
  select exists(select 1 from public.profiles
                where id = auth.uid() and (profession in ('generaliste', 'specialiste') or is_admin)) $$;

-- ---------- 2. Avis de spécialiste ----------
alter table public.avis_acces add column if not exists specialite text;
alter table public.avis add column if not exists specialite text;
alter table public.avis_reponses add column if not exists role text;
do $$ declare t text; c text; begin
  foreach t in array array['avis_acces', 'avis'] loop
    for c in select conname from pg_constraint
              where conrelid = ('public.' || t)::regclass and contype = 'c' and pg_get_constraintdef(oid) ilike '%groupe%' loop
      execute format('alter table public.%I drop constraint %I', t, c);
    end loop;
  end loop; end $$;
update public.avis_acces set groupe = 'specialiste', specialite = coalesce(specialite, 'pediatrie') where groupe = 'pediatre';
update public.avis_acces set specialite = coalesce(specialite, 'pediatrie') where groupe = 'resident';
update public.avis set groupe = 'specialiste' where groupe = 'pediatre';
update public.avis set specialite = 'pediatrie' where specialite is null;
alter table public.avis_acces add constraint avis_acces_groupe_check
  check (groupe in ('etudiant', 'resident', 'generaliste', 'specialiste'));
alter table public.avis add constraint avis_groupe_check
  check (groupe in ('etudiant', 'resident', 'generaliste', 'specialiste'));
alter table public.avis drop constraint if exists avis_specialite_check;
alter table public.avis add constraint avis_specialite_check check (public.specialite_ok(specialite));
alter table public.avis alter column specialite set not null;
alter table public.avis_reponses drop constraint if exists avis_rep_role_check;
alter table public.avis_reponses add constraint avis_rep_role_check
  check (role is null or role in ('demandeur', 'specialiste', 'resident', 'generaliste', 'etudiant'));
create index if not exists avis_spec_idx on public.avis (specialite, cree_le desc);

-- Profession de l'appelant si son accès est validé ET cohérent avec son profil
create or replace function public.avis_groupe() returns text
language sql stable security definer set search_path = public as $$
  select a.groupe from public.avis_acces a join public.profiles p on p.id = a.user_id
   where a.user_id = auth.uid() and a.statut = 'actif' and a.groupe = p.profession
     and a.specialite is not distinct from p.specialite $$;

-- Spécialité pour laquelle l'appelant peut répondre (spécialistes et résidents autorisés)
create or replace function public.avis_repondant() returns text
language sql stable security definer set search_path = public as $$
  select p.specialite from public.profiles p
   where p.id = auth.uid() and public.avis_groupe() in ('specialiste', 'resident') $$;

create or replace function public.avis_json(a public.avis) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('id', a.id, 'groupe', a.groupe, 'specialite', a.specialite, 'cree_le', a.cree_le,
    'nb_rep', a.nb_rep, 'contenu', a.contenu,
    'reponses', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'cree_le', r.cree_le, 'p', left(r.ticket_hash, 10),
       'par_demandeur', r.par_demandeur, 'role', r.role, 'contenu', r.contenu) order by r.cree_le)
       from public.avis_reponses r where r.avis_id = a.id), '[]'::jsonb)) $$;

create or replace function public.avis_mon_acces() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('profession', p.profession, 'specialite', p.specialite, 'statut', coalesce(a.statut, 'aucun'),
     'groupe', a.groupe, 'actif', public.avis_groupe() is not null, 'repondant', public.avis_repondant(),
     'motif', a.motif, 'demande_le', a.demande_le, 'decide_le', a.decide_le, 'carte', a.carte is not null)
    from public.profiles p left join public.avis_acces a on a.user_id = p.id where p.id = auth.uid() $$;

create or replace function public.avis_demander(p_carte text, p_message text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare prof text; sp text; st text;
begin
  select profession, specialite into prof, sp from public.profiles where id = auth.uid();
  if prof is null then raise exception 'Profil introuvable'; end if;
  if p_carte is not null and (p_carte !~ '^data:image/(jpeg|png|webp);base64,' or octet_length(p_carte) > 1400000) then
    raise exception 'Image invalide ou trop lourde'; end if;
  select statut into st from public.avis_acces where user_id = auth.uid();
  if st = 'actif' and public.avis_groupe() is not null then return public.avis_mon_acces(); end if;
  if st = 'suspendu' then raise exception 'Accès suspendu par l''administrateur'; end if;
  insert into public.avis_acces(user_id, groupe, specialite, statut, carte, message, demande_le, decide_le, motif)
    values (auth.uid(), prof, sp, 'attente', p_carte, left(p_message, 500), now(), null, null)
  on conflict (user_id) do update set groupe = excluded.groupe, specialite = excluded.specialite, statut = 'attente',
    carte = excluded.carte, message = excluded.message, demande_le = now(), decide_le = null, motif = null;
  return public.avis_mon_acces();
end $$;

create or replace function public.avis_admin_liste() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Réservé à l''administrateur'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('user_id', p.id, 'nom', p.nom, 'prenom', p.prenom, 'email', p.email,
     'profession', p.profession, 'specialite', p.specialite, 'statut', coalesce(a.statut, 'aucun'), 'carte', a.carte is not null,
     'message', a.message, 'demande_le', a.demande_le, 'decide_le', a.decide_le, 'motif', a.motif,
     'coherent', a.groupe is null or (a.groupe = p.profession and a.specialite is not distinct from p.specialite))
     order by (a.statut = 'attente') desc nulls last, a.demande_le desc nulls last, p.nom)
   from public.profiles p left join public.avis_acces a on a.user_id = p.id), '[]'::jsonb);
end $$;

create or replace function public.avis_admin_decider(p_user uuid, p_statut text, p_motif text) returns void
language plpgsql security definer set search_path = public as $$
declare prof text; sp text;
begin
  if not public.is_admin() then raise exception 'Réservé à l''administrateur'; end if;
  if p_statut not in ('actif', 'refuse', 'suspendu') then raise exception 'Statut invalide'; end if;
  select profession, specialite into prof, sp from public.profiles where id = p_user;
  if prof is null then raise exception 'Utilisateur introuvable'; end if;
  insert into public.avis_acces(user_id, groupe, specialite, statut, carte, decide_le, motif)
    values (p_user, prof, sp, p_statut, null, now(), left(p_motif, 300))
  on conflict (user_id) do update set groupe = prof, specialite = sp, statut = p_statut, carte = null,
    decide_le = now(), motif = left(p_motif, 300);
end $$;

-- Demandes adressées à MA spécialité
create or replace function public.avis_liste() returns jsonb
language plpgsql security definer set search_path = public as $$
declare g text := public.avis_groupe(); sp text := public.avis_repondant();
begin
  if g is null then raise exception 'Accès à l''option Avis non autorisé'; end if;
  perform public.avis_purge();
  if sp is null then return '[]'::jsonb; end if;
  return coalesce((select jsonb_agg(public.avis_json(a) order by a.cree_le desc)
    from (select * from public.avis a where a.specialite = sp and public.avis_visible(a)
          order by a.cree_le desc limit 150) a), '[]'::jsonb);
end $$;

drop function if exists public.avis_publier(text, jsonb, text);
create or replace function public.avis_publier(p_id text, p_contenu jsonb, p_ticket text, p_specialite text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare g text := public.avis_groupe(); n int; a public.avis;
begin
  if g is null then raise exception 'Accès à l''option Avis non autorisé'; end if;
  if not coalesce(public.specialite_ok(p_specialite), false) then raise exception 'Choisissez la spécialité sollicitée'; end if;
  if length(coalesce(p_ticket, '')) < 32 then raise exception 'Ticket invalide'; end if;
  if jsonb_typeof(p_contenu) <> 'object' then raise exception 'Contenu invalide'; end if;
  if p_contenu::text ~* '[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}' then raise exception 'Adresse e-mail interdite dans un avis (anonymat)'; end if;
  insert into public.avis_quota(user_id, jour, n_avis) values (auth.uid(), current_date, 1)
    on conflict (user_id, jour) do update set n_avis = avis_quota.n_avis + 1 returning n_avis into n;
  if n > 20 then raise exception 'Limite de 20 demandes par jour atteinte'; end if;
  perform public.avis_purge();
  insert into public.avis(id, groupe, specialite, ticket_hash, contenu)
    values (p_id, g, p_specialite, public.avis_h(p_ticket), p_contenu) returning * into a;
  return public.avis_json(a);
end $$;

create or replace function public.avis_repondre(p_id text, p_avis text, p_contenu jsonb, p_ticket text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare sp text := public.avis_repondant(); n int; a public.avis; th text := public.avis_h(p_ticket); dem boolean;
begin
  if length(coalesce(p_ticket, '')) < 32 then raise exception 'Ticket invalide'; end if;
  select * into a from public.avis where id = p_avis for update;
  if a.id is null then raise exception 'Avis introuvable ou expiré'; end if;
  dem := (a.ticket_hash = th);
  if not dem and (sp is null or sp <> a.specialite or not public.avis_visible(a)) then
    raise exception 'Avis introuvable ou expiré'; end if;
  if jsonb_typeof(p_contenu) <> 'object' then raise exception 'Contenu invalide'; end if;
  if p_contenu::text ~* '[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}' then raise exception 'Adresse e-mail interdite (anonymat)'; end if;
  insert into public.avis_quota(user_id, jour, n_rep) values (auth.uid(), current_date, 1)
    on conflict (user_id, jour) do update set n_rep = avis_quota.n_rep + 1 returning n_rep into n;
  if n > 200 then raise exception 'Limite de réponses du jour atteinte'; end if;
  insert into public.avis_reponses(id, avis_id, ticket_hash, par_demandeur, role, contenu)
    values (p_id, p_avis, th, dem, case when dem then 'demandeur' else public.avis_groupe() end, p_contenu);
  update public.avis set nb_rep = nb_rep + (case when dem then 0 else 1 end), derniere_rep = now()
   where id = p_avis returning * into a;
  return public.avis_json(a);
end $$;

-- ---------- 3. « Où trouver ? » : annuaire participatif ----------
create table if not exists public.annuaire (
  id          uuid primary key default gen_random_uuid(),
  type        text not null check (type in ('imagerie', 'laboratoire', 'consultation', 'pharmacie', 'hopital')),
  nom         text not null check (length(nom) between 2 and 120),
  secteur     text check (secteur is null or secteur in ('public', 'prive', 'confessionnel')),
  ville       text not null check (length(ville) between 2 and 60),
  quartier    text check (quartier is null or length(quartier) <= 80),
  tel         text check (tel is null or length(tel) <= 40),
  horaires    text check (horaires is null or length(horaires) <= 160),
  offres      text not null default '' check (length(offres) <= 1500),
  specialites text[] not null default '{}' check (specialites <@ array['pediatrie','infectiologie','nephrologie','pneumologie',
                'cardiologie','traumatologie','chirurgie','hematologie','medecine_interne','anesthesie','urgences']::text[]),
  prix        text check (prix is null or length(prix) <= 300),
  infos       text check (infos is null or length(infos) <= 500),
  cree_le     timestamptz not null default now(),
  maj_le      timestamptz not null default now(),
  confirme_le timestamptz not null default now(),
  nb_confirm  int not null default 1,
  nb_signal   int not null default 0,
  masque      boolean not null default false,
  cree_par    uuid references auth.users(id) on delete set null);
create index if not exists annuaire_idx on public.annuaire (type, ville);
alter table public.annuaire enable row level security;           -- aucune politique : accès par fonctions

create table if not exists public.annuaire_votes (
  entree  uuid not null references public.annuaire(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  sorte   text not null check (sorte in ('ok', 'signal')),
  motif   text check (motif is null or length(motif) <= 200),
  le      timestamptz not null default now(),
  primary key (entree, user_id, sorte));
alter table public.annuaire_votes enable row level security;
alter table public.avis_quota add column if not exists n_annu int not null default 0;
revoke all on public.annuaire, public.annuaire_votes from anon, authenticated;

-- Peut écrire dans l'annuaire : accès Avis validé, ou administrateur
create or replace function public.annu_peut() returns boolean
language sql stable security definer set search_path = public as $$
  select public.avis_groupe() is not null or public.is_admin() $$;

create or replace function public.annu_json(e public.annuaire) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('id', e.id, 'type', e.type, 'nom', e.nom, 'secteur', e.secteur, 'ville', e.ville,
    'quartier', e.quartier, 'tel', e.tel, 'horaires', e.horaires, 'offres', e.offres, 'specialites', to_jsonb(e.specialites),
    'prix', e.prix, 'infos', e.infos, 'cree_le', e.cree_le, 'maj_le', e.maj_le, 'confirme_le', e.confirme_le,
    'nb_confirm', e.nb_confirm, 'nb_signal', e.nb_signal, 'masque', e.masque,
    'confirme_par_moi', exists(select 1 from public.annuaire_votes v where v.entree = e.id and v.user_id = auth.uid()
                               and v.sorte = 'ok' and v.le > now() - interval '7 days'),
    'signale_par_moi', exists(select 1 from public.annuaire_votes v where v.entree = e.id and v.user_id = auth.uid() and v.sorte = 'signal')) $$;

create or replace function public.annu_liste() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Connexion requise'; end if;
  return jsonb_build_object('peut', public.annu_peut(), 'entrees',
    coalesce((select jsonb_agg(public.annu_json(e) order by e.confirme_le desc)
      from (select * from public.annuaire e where not e.masque or public.is_admin()
            order by e.confirme_le desc limit 3000) e), '[]'::jsonb));
end $$;

create or replace function public.annu_enregistrer(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare e public.annuaire; n int; sps text[]; vid uuid;
  t text := nullif(btrim(p->>'type'), ''); nm text := nullif(btrim(p->>'nom'), ''); vi text := nullif(btrim(p->>'ville'), '');
begin
  if not public.annu_peut() then raise exception 'Seuls les soignants dont l''accès est validé peuvent compléter l''annuaire'; end if;
  if jsonb_typeof(p) <> 'object' then raise exception 'Fiche invalide'; end if;
  if t is null or nm is null or vi is null then raise exception 'Type, nom et ville sont obligatoires'; end if;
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
      maj_le = now(), confirme_le = now(), nb_signal = 0
     where id = vid and (not masque or public.is_admin()) returning * into e;
    if e.id is null then raise exception 'Fiche introuvable'; end if;
    delete from public.annuaire_votes where entree = vid and sorte = 'signal';
  else
    insert into public.annuaire(type, nom, secteur, ville, quartier, tel, horaires, offres, specialites, prix, infos, cree_par)
    values (t, left(nm, 120), nullif(p->>'secteur', ''), left(vi, 60), left(nullif(btrim(p->>'quartier'), ''), 80),
      left(nullif(btrim(p->>'tel'), ''), 40), left(nullif(btrim(p->>'horaires'), ''), 160), left(coalesce(btrim(p->>'offres'), ''), 1500),
      sps, left(nullif(btrim(p->>'prix'), ''), 300), left(nullif(btrim(p->>'infos'), ''), 500), auth.uid())
    returning * into e;
  end if;
  insert into public.annuaire_votes(entree, user_id, sorte) values (e.id, auth.uid(), 'ok')
    on conflict (entree, user_id, sorte) do update set le = now();
  return public.annu_json(e);
end $$;

create or replace function public.annu_confirmer(p_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare e public.annuaire; deja boolean;
begin
  if not public.annu_peut() then raise exception 'Seuls les soignants dont l''accès est validé peuvent confirmer'; end if;
  select * into e from public.annuaire where id = p_id and not masque for update;
  if e.id is null then raise exception 'Fiche introuvable'; end if;
  select exists(select 1 from public.annuaire_votes where entree = p_id and user_id = auth.uid() and sorte = 'ok'
                and le > now() - interval '7 days') into deja;
  if not deja then
    insert into public.annuaire_votes(entree, user_id, sorte) values (p_id, auth.uid(), 'ok')
      on conflict (entree, user_id, sorte) do update set le = now();
    update public.annuaire set nb_confirm = nb_confirm + 1, confirme_le = now() where id = p_id returning * into e;
  end if;
  return public.annu_json(e);
end $$;

create or replace function public.annu_signaler(p_id uuid, p_motif text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare e public.annuaire;
begin
  if auth.uid() is null then raise exception 'Connexion requise'; end if;
  select * into e from public.annuaire where id = p_id and not masque for update;
  if e.id is null then raise exception 'Fiche introuvable'; end if;
  insert into public.annuaire_votes(entree, user_id, sorte, motif) values (p_id, auth.uid(), 'signal', left(p_motif, 200))
    on conflict (entree, user_id, sorte) do nothing;
  if found then
    update public.annuaire set nb_signal = nb_signal + 1, masque = (nb_signal + 1 >= 3) where id = p_id returning * into e;
  end if;
  return public.annu_json(e);
end $$;

create or replace function public.annu_admin() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Réservé à l''administrateur'; end if;
  return coalesce((select jsonb_agg(public.annu_json(e) || jsonb_build_object('motifs',
      coalesce((select jsonb_agg(v.motif) from public.annuaire_votes v where v.entree = e.id and v.sorte = 'signal' and v.motif is not null), '[]'::jsonb))
      order by e.masque desc, e.nb_signal desc, e.maj_le desc)
    from public.annuaire e where e.masque or e.nb_signal > 0), '[]'::jsonb);
end $$;

create or replace function public.annu_admin_action(p_id uuid, p_action text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Réservé à l''administrateur'; end if;
  if p_action = 'supprimer' then delete from public.annuaire where id = p_id;
  elsif p_action = 'masquer' then update public.annuaire set masque = true where id = p_id;
  elsif p_action = 'retablir' then
    update public.annuaire set masque = false, nb_signal = 0 where id = p_id;
    delete from public.annuaire_votes where entree = p_id and sorte = 'signal';
  else raise exception 'Action inconnue'; end if;
end $$;

-- ---------- 4. Droits ----------
do $$ declare f text; begin
  foreach f in array array['avis_mon_acces()', 'avis_demander(text,text)', 'avis_admin_liste()', 'avis_admin_carte(uuid)',
    'avis_admin_decider(uuid,text,text)', 'avis_admin_avis()', 'avis_liste()', 'avis_publier(text,jsonb,text,text)',
    'avis_repondre(text,text,jsonb,text)', 'avis_mes(jsonb)', 'avis_supprimer(text,text)',
    'annu_liste()', 'annu_enregistrer(jsonb)', 'annu_confirmer(uuid)', 'annu_signaler(uuid,text)', 'annu_admin()',
    'annu_admin_action(uuid,text)'] loop
    execute 'revoke all on function public.' || f || ' from public, anon';
    execute 'grant execute on function public.' || f || ' to authenticated';
  end loop;
  -- fonctions internes : jamais appelables depuis l'application
  foreach f in array array['avis_json(public.avis)', 'avis_groupe()', 'avis_repondant()', 'avis_purge()',
    'avis_visible(public.avis)', 'annu_json(public.annuaire)', 'annu_peut()'] loop
    execute 'revoke all on function public.' || f || ' from public, anon, authenticated';
  end loop;
end $$;

-- Vérification : doit afficher 3 lignes
select 'profils' as controle, count(*)::text as resultat from public.profiles where profession not in ('etudiant','resident','generaliste','specialiste')
union all select 'annuaire (rls)', rowsecurity::text from pg_tables where schemaname = 'public' and tablename = 'annuaire'
union all select 'fonction avis_publier', pg_get_function_identity_arguments(p.oid)
  from pg_proc p join pg_namespace s on s.oid = p.pronamespace where s.nspname = 'public' and p.proname = 'avis_publier';
