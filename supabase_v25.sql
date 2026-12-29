-- =====================================================================
-- Loktara : demandes anonymes entre soignants + types de structure (v25)
-- À exécuter UNE fois dans Supabase : SQL Editor > New query > coller > Run.
-- Peut être relancé sans risque.
--
-- ANONYMAT : aucune table de demandes ne contient d'identifiant de membre.
-- L'auteur prouve que la demande est la sienne avec un « ticket » secret
-- gardé dans son espace chiffré ; le serveur n'en garde que l'empreinte.
-- L'administrateur ne voit donc jamais qui a écrit.
-- =====================================================================

-- ---------- 1. « Où trouver » : types de structure séparés ----------
alter table public.annuaire drop constraint if exists annuaire_type_check;
alter table public.annuaire add constraint annuaire_type_check
  check (type in ('imagerie', 'laboratoire', 'consultation', 'pharmacie', 'hopital', 'clinique',
                  'centre', 'maternite', 'dentiste', 'special'));

update public.annuaire set type = 'maternite' where type = 'hopital' and nom = 'Maternité Issaka Gazobi';

-- Structures citées par des sources officielles, de presse ou des annuaires publics. Aucun téléphone
-- ni position inventé : elles s'affichent « à confirmer » et les soignants les complètent.
insert into public.annuaire(type, nom, secteur, ville, quartier, tel, offres, source, nb_confirm, confirme_le, cree_par)
select v.type, v.nom, v.secteur, 'Niamey', nullif(v.quartier, ''), nullif(v.tel, ''), v.offres, v.source, 0, now(), null
  from (values
  ('hopital','Centre hospitalier régional (CHR) Poudrière','public','Poudrière','','Stomatologie','Rapport WASH FIT, région de Niamey (07/2023)'),
  ('hopital','Hôpital de district Gaweye','public','Gaweye','','','Rapport WASH FIT, région de Niamey (07/2023)'),
  ('maternite','Centre de santé de la mère et de l''enfant','public','','','Santé de la mère et de l''enfant','Rapport WASH FIT, région de Niamey (07/2023)'),
  ('centre','CSI Boukoki','public','Boukoki','','','Rapport WASH FIT, région de Niamey (07/2023)'),
  ('centre','CSI Dar es Salam','public','Dar es Salam','','','Rapport WASH FIT, région de Niamey (07/2023)'),
  ('centre','CSI Foulan Koira','public','Foulan Koira','','Maternité','Rapport WASH FIT, région de Niamey (07/2023)'),
  ('centre','CSI Lazaret','public','Lazaret','','','Rapport WASH FIT, région de Niamey (07/2023)'),
  ('centre','CSI Aéroport II','public','Aéroport','','','Rapport WASH FIT, région de Niamey (07/2023)'),
  ('centre','CSI Médina','public','Médina','','','Rapport WASH FIT, région de Niamey (07/2023)'),
  ('centre','CSI Saga Gourma','public','Saga Gourma','','','Rapport WASH FIT, région de Niamey (07/2023)'),
  ('centre','CSI Goudel','public','Goudel','','','Rapport WASH FIT, région de Niamey (07/2023)'),
  ('centre','CSI Lossogoungou','public','Lossogoungou','','','le360 Afrique (12/2025)'),
  ('special','Centre national de transfusion sanguine (CNTS)','public','','','Transfusion sanguine','Annuaire des statistiques sanitaires du Niger'),
  ('special','Centre national de référence de la drépanocytose (CNRD)','public','','','Drépanocytose','OMS Niger'),
  ('special','Centre national de référence de la fistule obstétricale (CNRFO)','public','','','Fistule obstétricale','ONU Info (07/2018)'),
  ('special','Centre de néphrologie et dialyse, Hôpital national de Lamordé','public','Lamordé','','Dialyse, néphrologie','le360 Afrique (02/2022)'),
  ('laboratoire','Laboratoire d''analyses médicales Tsoho Labo','prive','Av. du Président Karl Carstens, en face du lycée Korombé','+227 20 72 23 47','Analyses médicales','goafricaonline.com ; nexpages.com (12/2026)'),
  ('laboratoire','Laboratoire Château 1 (Walio Labo)','prive','Château 1','+227 20 72 55 56 / 20 73 28 71','Analyses médicales','goafricaonline.com (12/2026)'),
  ('laboratoire','Centre de recherche médicale et sanitaire (CERMES)','public','','','Laboratoire de référence','Ambassade de Suisse — numéros utiles (2020)'),
  ('dentiste','Cabinet dentaire Tafadeck','prive','','+227 96 97 44 97','Soins dentaires','goafricaonline.com (12/2026)')
  ) as v(type, nom, secteur, quartier, tel, offres, source)
 where not exists (select 1 from public.annuaire a where lower(a.nom) = lower(v.nom) and lower(a.ville) = 'niamey');

-- ---------- 2. Demandes entre soignants ----------
create table if not exists public.demandes (
  id          text primary key check (id ~ '^dm-[a-z0-9]{10,40}$'),
  cree_le     timestamptz not null default now(),
  ticket_hash text not null,
  cat         text check (cat is null or cat in ('medicament', 'examen', 'specialiste', 'structure', 'autre')),
  ville       text not null check (length(ville) between 2 and 60),
  texte       text not null check (length(texte) between 5 and 400),
  nb_rep      int not null default 0,
  nb_signal   int not null default 0,
  masque      boolean not null default false,
  resolu      boolean not null default false);
create index if not exists demandes_idx on public.demandes (cree_le desc);

create table if not exists public.demandes_reponses (
  id            text primary key check (id ~ '^dr-[a-z0-9]{10,40}$'),
  demande_id    text not null references public.demandes(id) on delete cascade,
  cree_le       timestamptz not null default now(),
  ticket_hash   text not null,
  par_demandeur boolean not null default false,
  verifie       boolean not null default false,          -- accès professionnel validé, sans dire qui
  texte         text not null check (length(texte) between 1 and 600),
  lieu          uuid references public.annuaire(id) on delete set null,
  nb_signal     int not null default 0,
  masque        boolean not null default false);
create index if not exists demandes_rep_idx on public.demandes_reponses (demande_id, cree_le);

-- Un membre ne signale qu'une fois : empreinte illisible, effacée avec la demande
create table if not exists public.demandes_signal (
  demande_id text not null references public.demandes(id) on delete cascade,
  cible      text not null,
  qui        text not null,
  primary key (cible, qui));

alter table public.demandes          enable row level security;   -- aucune politique : accès par fonctions
alter table public.demandes_reponses enable row level security;
alter table public.demandes_signal   enable row level security;
revoke all on public.demandes, public.demandes_reponses, public.demandes_signal from anon, authenticated;

alter table public.avis_quota  add column if not exists n_dem  int not null default 0;
alter table public.avis_quota  add column if not exists n_drep int not null default 0;
alter table public.push_config add column if not exists dem_le timestamptz;

create or replace function public.dem_json(d public.demandes) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('id', d.id, 'cree_le', d.cree_le, 'cat', d.cat, 'ville', d.ville, 'texte', d.texte,
    'nb_rep', d.nb_rep, 'resolu', d.resolu, 'masque', d.masque,
    'reponses', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'cree_le', r.cree_le, 'p', left(r.ticket_hash, 10),
        'par_demandeur', r.par_demandeur, 'verifie', r.verifie, 'texte', r.texte, 'lieu', r.lieu, 'masque', r.masque) order by r.cree_le)
      from public.demandes_reponses r where r.demande_id = d.id and (not r.masque or public.is_admin())), '[]'::jsonb)) $$;

-- Ni adresse e-mail ni lien ; pas de numéro de téléphone dans une demande
create or replace function public.dem_texte(t text, p_tel boolean, p_max int) returns text
language plpgsql immutable as $$
declare x text := btrim(regexp_replace(coalesce(t, ''), '\s+', ' ', 'g'));
begin
  if x ~* '[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}' then raise exception 'Adresse e-mail interdite (anonymat)'; end if;
  if x ~* '(https?://|www\.)' then raise exception 'Les liens ne sont pas acceptés'; end if;
  if not p_tel and x ~ '(\+?[0-9][ .\-]?){8,}' then raise exception 'Pas de numéro de téléphone dans une demande (anonymat)'; end if;
  if length(x) > p_max then raise exception 'Texte trop long'; end if;
  return x;
end $$;

create or replace function public.dem_liste() returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Connexion requise'; end if;
  delete from public.demandes where cree_le < now() - interval '15 days';
  delete from public.avis_quota where jour < current_date - 2;
  return coalesce((select jsonb_agg(public.dem_json(d) order by d.cree_le desc)
    from (select * from public.demandes d where (not d.masque or public.is_admin()) and d.cree_le > now() - interval '7 days'
          order by d.cree_le desc limit 80) d), '[]'::jsonb);
end $$;

create or replace function public.dem_publier(p_id text, p_texte text, p_ville text, p_cat text, p_ticket text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare n int; d public.demandes; x text := public.dem_texte(p_texte, false, 400);
begin
  if auth.uid() is null then raise exception 'Connexion requise'; end if;
  if length(coalesce(p_ticket, '')) < 32 then raise exception 'Ticket invalide'; end if;
  if length(x) < 5 then raise exception 'Écrivez ce que vous cherchez'; end if;
  insert into public.avis_quota(user_id, jour, n_dem) values (auth.uid(), current_date, 1)
    on conflict (user_id, jour) do update set n_dem = avis_quota.n_dem + 1 returning n_dem into n;
  if n > 10 then raise exception 'Limite de 10 demandes par jour atteinte'; end if;
  insert into public.demandes(id, ticket_hash, cat, ville, texte)
    values (p_id, public.avis_h(p_ticket), nullif(p_cat, ''), left(btrim(p_ville), 60), x) returning * into d;
  return public.dem_json(d);
end $$;

create or replace function public.dem_repondre(p_id text, p_demande text, p_texte text, p_lieu uuid, p_ticket text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare n int; d public.demandes; th text := public.avis_h(p_ticket); dem boolean; li uuid; x text := public.dem_texte(p_texte, true, 600);
begin
  if auth.uid() is null then raise exception 'Connexion requise'; end if;
  if length(coalesce(p_ticket, '')) < 32 then raise exception 'Ticket invalide'; end if;
  select * into d from public.demandes where id = p_demande for update;
  dem := (d.ticket_hash = th);
  if d.id is null or (not dem and (d.masque or d.cree_le <= now() - interval '7 days')) then
    raise exception 'Demande introuvable ou expirée'; end if;
  select a.id into li from public.annuaire a where a.id = p_lieu and not a.masque;
  if length(x) < 1 and li is null then raise exception 'Écrivez votre réponse ou choisissez un lieu'; end if;
  if length(x) < 1 then x := 'Voir ce lieu'; end if;
  insert into public.avis_quota(user_id, jour, n_drep) values (auth.uid(), current_date, 1)
    on conflict (user_id, jour) do update set n_drep = avis_quota.n_drep + 1 returning n_drep into n;
  if n > 60 then raise exception 'Limite de réponses du jour atteinte'; end if;
  insert into public.demandes_reponses(id, demande_id, ticket_hash, par_demandeur, verifie, texte, lieu)
    values (p_id, d.id, th, dem, public.avis_groupe() is not null, x, li);
  update public.demandes set nb_rep = nb_rep + (case when dem then 0 else 1 end) where id = d.id returning * into d;
  return public.dem_json(d);
end $$;

-- Mes demandes : prouvées par leurs tickets, jamais par mon compte
create or replace function public.dem_mes(p_items jsonb) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(public.dem_json(d) order by d.cree_le desc), '[]'::jsonb)
    from public.demandes d
    join (select x->>'id' as id, x->>'ticket' as t
            from jsonb_array_elements(case when jsonb_typeof(p_items) = 'array' then p_items else '[]'::jsonb end) x limit 200) i
      on i.id = d.id and d.ticket_hash = public.avis_h(i.t)
   where auth.uid() is not null $$;

create or replace function public.dem_clore(p_id text, p_ticket text, p_supprimer boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Connexion requise'; end if;
  if p_supprimer then delete from public.demandes where id = p_id and ticket_hash = public.avis_h(p_ticket);
  else update public.demandes set resolu = true where id = p_id and ticket_hash = public.avis_h(p_ticket); end if;
end $$;

-- 3 signalements : masqué automatiquement
create or replace function public.dem_signaler(p_cible text) returns void
language plpgsql security definer set search_path = public as $$
declare did text;
begin
  if auth.uid() is null then raise exception 'Connexion requise'; end if;
  select id into did from public.demandes where id = p_cible;
  if did is null then select demande_id into did from public.demandes_reponses where id = p_cible; end if;
  if did is null then raise exception 'Message introuvable'; end if;
  insert into public.demandes_signal(demande_id, cible, qui) values (did, p_cible, public.avis_h(auth.uid()::text || ':' || p_cible))
    on conflict do nothing;
  if found then
    update public.demandes set nb_signal = nb_signal + 1, masque = masque or nb_signal + 1 >= 3 where id = p_cible;
    update public.demandes_reponses set nb_signal = nb_signal + 1, masque = masque or nb_signal + 1 >= 3 where id = p_cible;
  end if;
end $$;

-- Modération : l'administrateur retire ou rétablit un message, sans savoir qui l'a écrit
create or replace function public.dem_admin(p_cible text, p_action text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Réservé à l''administrateur'; end if;
  if p_action not in ('retirer', 'retablir') then raise exception 'Action inconnue'; end if;
  update public.demandes set masque = (p_action = 'retirer'), nb_signal = 0 where id = p_cible;
  update public.demandes_reponses set masque = (p_action = 'retirer'), nb_signal = 0 where id = p_cible;
  if p_action = 'retablir' then delete from public.demandes_signal where cible = p_cible; end if;
end $$;

-- ---------- 3. Notifications (le texte de la demande n'y figure jamais) ----------
create or replace function public.push_suivre(p_ticket text, p_endpoint text) returns boolean
language plpgsql security definer set search_path = public as $$
declare th text := public.avis_h(p_ticket);
begin
  if auth.uid() is null then raise exception 'Connexion requise'; end if;
  if length(coalesce(p_ticket, '')) < 32 then return false; end if;
  if not exists(select 1 from public.push_abos where endpoint = p_endpoint) then return false; end if;
  if not exists(select 1 from public.avis where ticket_hash = th)
     and not exists(select 1 from public.avis_reponses where ticket_hash = th)
     and not exists(select 1 from public.demandes where ticket_hash = th)
     and not exists(select 1 from public.demandes_reponses where ticket_hash = th) then return false; end if;
  insert into public.push_tickets(ticket_hash, endpoint) values (th, p_endpoint) on conflict do nothing;
  return true;
end $$;

create or replace function public.push_t_demande() returns trigger
language plpgsql security definer set search_path = public as $$
declare d timestamptz;
begin
  select dem_le into d from public.push_config where id = 1 for update;
  if d is not null and d > now() - interval '1 hour' then return null; end if;
  update public.push_config set dem_le = now() where id = 1;
  insert into public.push_file(sorte, filtre, titre, corps, url, tag)
  values ('annu', '{}', '🔎 Un confrère cherche un renseignement', 'Vous pouvez l''aider sans donner votre nom', '#demandes', 'dem');
  perform public.push_reveil();
  return null;
end $$;
drop trigger if exists push_demande on public.demandes;
create trigger push_demande after insert on public.demandes for each row execute function public.push_t_demande();

create or replace function public.push_t_dem_rep() returns trigger
language plpgsql security definer set search_path = public as $$
declare d public.demandes;
begin
  if new.par_demandeur then return null; end if;
  select * into d from public.demandes where id = new.demande_id;
  if d.id is null then return null; end if;
  insert into public.push_file(sorte, filtre, titre, corps, url, tag)
  values ('ticket', jsonb_build_object('t', jsonb_build_array(d.ticket_hash)), '✅ Réponse à votre demande',
          'Un confrère vous a répondu', '#demande-' || d.id, 'dem-' || d.id);
  perform public.push_reveil();
  return null;
end $$;
drop trigger if exists push_dem_rep on public.demandes_reponses;
create trigger push_dem_rep after insert on public.demandes_reponses for each row execute function public.push_t_dem_rep();

-- ---------- 4. Droits ----------
do $$ declare f text; begin
  foreach f in array array['dem_liste()', 'dem_publier(text,text,text,text,text)', 'dem_repondre(text,text,text,uuid,text)', 'dem_mes(jsonb)',
    'dem_clore(text,text,boolean)', 'dem_signaler(text)', 'dem_admin(text,text)', 'push_suivre(text,text)'] loop
    execute 'revoke all on function public.' || f || ' from public, anon';
    execute 'grant execute on function public.' || f || ' to authenticated';
  end loop;
  foreach f in array array['dem_json(public.demandes)', 'dem_texte(text,boolean,int)', 'push_t_demande()', 'push_t_dem_rep()'] loop
    execute 'revoke all on function public.' || f || ' from public, anon, authenticated';
  end loop;
end $$;

-- Vérification : doit afficher une ligne « true, true, true » et le nombre de lieux par type
select to_regclass('public.demandes') is not null as demandes_ok,
       not has_table_privilege('authenticated', 'public.demandes', 'select') as tables_fermees,
       not exists(select 1 from information_schema.columns where table_schema = 'public'
                  and table_name in ('demandes', 'demandes_reponses') and column_name ~ 'user|email|nom') as anonyme_ok,
       (select string_agg(type || ' ' || n, ', ' order by type) from (select type, count(*) n from public.annuaire group by type) t) as lieux;
