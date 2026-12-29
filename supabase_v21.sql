-- =====================================================================
-- LOKTARA — supabase_v21.sql : journal des connexions (administrateur)
-- À exécuter une fois dans Supabase › SQL Editor (projet Loktara).
-- Ce qui est enregistré : l'identifiant du compte, la date et l'heure,
-- le type (« connexion » avec mot de passe ou « ouverture » de l'application
-- déjà connectée) et le type d'appareil (ex. « Android · téléphone »).
-- Aucun contenu, aucune adresse IP, aucune position.
-- Conservation : 12 mois. Lecture : administrateur uniquement.
-- =====================================================================

create table if not exists public.connexions (
  id        bigint generated always as identity primary key,
  user_id   uuid not null references auth.users(id) on delete cascade,
  at        timestamptz not null default now(),
  type      text not null default 'ouverture' check (type in ('connexion','ouverture')),
  appareil  text check (char_length(appareil) <= 40)
);
create index if not exists connexions_user_at on public.connexions (user_id, at desc);
create index if not exists connexions_at on public.connexions (at desc);

-- Aucune lecture ni écriture directe : tout passe par les fonctions ci-dessous.
alter table public.connexions enable row level security;
revoke all on public.connexions from anon, authenticated;

-- 1) Enregistrement d'une connexion par l'utilisateur lui-même (date fixée par le serveur)
create or replace function public.log_connexion(p_type text, p_appareil text default null)
returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return; end if;
  if p_type is null or p_type not in ('connexion','ouverture') then p_type := 'ouverture'; end if;
  -- anti-abus : une ligne par minute et par compte au plus
  if exists (select 1 from public.connexions where user_id = auth.uid() and at > now() - interval '1 minute') then return; end if;
  insert into public.connexions (user_id, type, appareil)
  values (auth.uid(), p_type, left(nullif(trim(coalesce(p_appareil, '')), ''), 40));
  -- conservation limitée à 12 mois
  delete from public.connexions where at < now() - interval '12 months';
end $$;
revoke all on function public.log_connexion(text, text) from public, anon;
grant execute on function public.log_connexion(text, text) to authenticated;

-- 2) Synthèse par inscrit (administrateur seulement)
create or replace function public.admin_connexions(p_jours int default 30)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r jsonb; j int := greatest(1, least(coalesce(p_jours, 30), 366));
begin
  if not public.is_admin() then raise exception 'Réservé à l''administrateur'; end if;
  select coalesce(jsonb_agg(x order by (x->>'derniere') desc nulls last), '[]'::jsonb) into r
  from (
    select jsonb_build_object(
      'id', p.id, 'nom', p.nom, 'prenom', p.prenom, 'profession', p.profession, 'specialite', p.specialite,
      'derniere', (select max(c.at) from public.connexions c where c.user_id = p.id),
      'nb_periode', (select count(*) from public.connexions c where c.user_id = p.id and c.at > now() - make_interval(days => j)),
      'nb_total', (select count(*) from public.connexions c where c.user_id = p.id),
      'appareil', (select c.appareil from public.connexions c where c.user_id = p.id order by c.at desc limit 1),
      'derniere_auth', (select u.last_sign_in_at from auth.users u where u.id = p.id)
    ) as x
    from public.profiles p
  ) s;
  return r;
end $$;
revoke all on function public.admin_connexions(int) from public, anon;
grant execute on function public.admin_connexions(int) to authenticated;

-- 3) Détail des connexions d'un inscrit (administrateur seulement)
create or replace function public.admin_connexions_detail(p_user uuid, p_limit int default 100)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r jsonb;
begin
  if not public.is_admin() then raise exception 'Réservé à l''administrateur'; end if;
  select coalesce(jsonb_agg(jsonb_build_object('at', at, 'type', type, 'appareil', appareil) order by at desc), '[]'::jsonb) into r
  from (select at, type, appareil from public.connexions where user_id = p_user order by at desc
        limit greatest(1, least(coalesce(p_limit, 100), 500))) d;
  return r;
end $$;
revoke all on function public.admin_connexions_detail(uuid, int) from public, anon;
grant execute on function public.admin_connexions_detail(uuid, int) to authenticated;

-- 4) Activité par jour (administrateur seulement)
create or replace function public.admin_connexions_jours(p_jours int default 30)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r jsonb; j int := greatest(1, least(coalesce(p_jours, 30), 366));
begin
  if not public.is_admin() then raise exception 'Réservé à l''administrateur'; end if;
  select coalesce(jsonb_agg(jsonb_build_object('jour', jour, 'utilisateurs', u, 'connexions', n) order by jour), '[]'::jsonb) into r
  from (select (at at time zone 'Africa/Niamey')::date as jour, count(distinct user_id) as u, count(*) as n
        from public.connexions where at > now() - make_interval(days => j) group by 1) d;
  return r;
end $$;
revoke all on function public.admin_connexions_jours(int) from public, anon;
grant execute on function public.admin_connexions_jours(int) to authenticated;

select 'connexions_ok' as etat,
       exists (select 1 from pg_proc where proname = 'log_connexion') as log_ok,
       exists (select 1 from pg_proc where proname = 'admin_connexions') as admin_ok;
