-- =====================================================================
-- Loktara : espace réservé aux soignants vérifiés (v26)
-- À exécuter UNE fois dans Supabase : SQL Editor > New query > coller > Run.
-- Peut être relancé sans risque.
--
-- * Tous les comptes déjà inscrits le jour où ce fichier est exécuté gardent
--   l'accès au contenu soignants (avis compris), sans rien envoyer.
-- * Un nouveau compte envoie la photo de sa carte ; l'administrateur valide.
--   La photo est effacée dès la décision (règle déjà en place).
-- * La règle est appliquée par la base, pas seulement par l'écran.
-- =====================================================================

-- ---------- 1. Comptes déjà inscrits ----------
-- La liste n'est remplie qu'à la création de la table : relancer le fichier
-- n'ouvre donc pas l'accès aux nouveaux comptes.
do $$ begin
  if to_regclass('public.acces_ancien') is null then
    create table public.acces_ancien (
      user_id uuid primary key references auth.users(id) on delete cascade,
      le      timestamptz not null default now());
    insert into public.acces_ancien(user_id) select id from public.profiles on conflict do nothing;
  end if;
end $$;
alter table public.acces_ancien enable row level security;       -- aucune politique : accès par fonctions
revoke all on public.acces_ancien from anon, authenticated;

-- ---------- 2. Qui a accès ? ----------
create or replace function public.soignant_ok() returns boolean
language sql stable security definer set search_path = public as $$
  select auth.uid() is not null and (
    public.is_admin()
    or exists(select 1 from public.avis_acces a where a.user_id = auth.uid() and a.statut = 'actif')
    or (exists(select 1 from public.acces_ancien c where c.user_id = auth.uid())
        and not exists(select 1 from public.avis_acces a where a.user_id = auth.uid() and a.statut = 'suspendu'))) $$;

create or replace function public.soignant_etat() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('ok', public.soignant_ok(), 'statut', coalesce(a.statut, 'aucun'), 'motif', a.motif, 'demande_le', a.demande_le,
     'attente', case when public.is_admin() then (select count(*) from public.avis_acces x where x.statut = 'attente') end)
    from public.profiles p left join public.avis_acces a on a.user_id = p.id where p.id = auth.uid() $$;

-- Avis : un compte déjà inscrit pose ses questions sans envoyer de carte.
-- Répondre au nom d'une spécialité demande toujours la validation de l'administrateur.
create or replace function public.avis_groupe() returns text
language sql stable security definer set search_path = public as $$
  select coalesce(
    (select a.groupe from public.avis_acces a join public.profiles p on p.id = a.user_id
      where a.user_id = auth.uid() and a.statut = 'actif' and a.groupe = p.profession
        and a.specialite is not distinct from p.specialite),
    (select 'generaliste' from public.acces_ancien c where c.user_id = auth.uid()
        and not exists(select 1 from public.avis_acces a where a.user_id = auth.uid() and a.statut in ('suspendu', 'refuse')))) $$;

-- ---------- 3. Fiches, cours et protocoles : soignants vérifiés seulement ----------
drop policy if exists "contenus_lecture_connectes" on public.contenus;
drop policy if exists "contenus_lecture_soignants" on public.contenus;
create policy "contenus_lecture_soignants" on public.contenus
  for select to authenticated using ((select public.soignant_ok()));

-- ---------- 4. Demandes entre soignants : même règle ----------
create or replace function public.dem_liste() returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not public.soignant_ok() then raise exception 'Réservé aux soignants vérifiés'; end if;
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
  if not public.soignant_ok() then raise exception 'Réservé aux soignants vérifiés'; end if;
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
  if not public.soignant_ok() then raise exception 'Réservé aux soignants vérifiés'; end if;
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
    values (p_id, d.id, th, dem, exists(select 1 from public.avis_acces a where a.user_id = auth.uid() and a.statut = 'actif'), x, li);
  update public.demandes set nb_rep = nb_rep + (case when dem then 0 else 1 end) where id = d.id returning * into d;
  return public.dem_json(d);
end $$;

-- ---------- 5. Droits ----------
do $$ declare f text; begin
  foreach f in array array['soignant_ok()', 'soignant_etat()', 'dem_liste()', 'dem_publier(text,text,text,text,text)', 'dem_repondre(text,text,text,uuid,text)'] loop
    execute 'revoke all on function public.' || f || ' from public, anon';
    execute 'grant execute on function public.' || f || ' to authenticated';
  end loop;
end $$;

-- Vérification. La première fois, « comptes » et « acces_garde » sont égaux ; « contenu_protege » = true
select (select count(*) from public.profiles) as comptes,
       (select count(*) from public.acces_ancien) as acces_garde,
       (select count(*) = 1 from pg_policies where schemaname = 'public' and tablename = 'contenus' and cmd = 'SELECT'
          and policyname = 'contenus_lecture_soignants') as contenu_protege;
