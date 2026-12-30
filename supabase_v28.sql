-- Loktara : transmettre le dossier d'un patient à un collègue (v28)
-- À coller une seule fois dans Supabase, SQL Editor, puis Run. Peut être relancé sans risque.
-- Le dossier arrive ici déjà chiffré par le téléphone de l'expéditeur. La clé est dans le lien, jamais dans la base :
-- ni l'administrateur, ni Supabase ne peuvent lire un dossier transmis. Il est effacé au bout de 7 jours.

create table if not exists public.transferts (
  id text primary key check (id ~ '^[a-z0-9]{24}$'),
  de uuid not null references auth.users(id) on delete cascade,
  cree_le timestamptz not null default now(),
  expire_le timestamptz not null default now() + interval '7 days',
  contenu text not null check (length(contenu) between 40 and 6000000),
  ouvert_par uuid references auth.users(id) on delete set null,
  ouvert_le timestamptz
);
create index if not exists transferts_de on public.transferts(de, cree_le);
create index if not exists transferts_exp on public.transferts(expire_le);
alter table public.transferts enable row level security;
revoke all on public.transferts from public, anon, authenticated;

-- Déposer un dossier chiffré
create or replace function public.trf_creer(p_id text, p_contenu text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_exp timestamptz;
begin
  if not public.soignant_ok() then raise exception 'Réservé aux soignants vérifiés'; end if;
  delete from transferts where expire_le < now();
  if coalesce(p_id, '') !~ '^[a-z0-9]{24}$' or coalesce(length(p_contenu), 0) < 40 then raise exception 'Envoi incomplet'; end if;
  if length(p_contenu) > 6000000 then raise exception 'Dossier trop lourd : choisissez moins de documents'; end if;
  if (select count(*) from transferts where de = auth.uid()) >= 20 then
    raise exception 'Vous avez déjà 20 envois en cours. Annulez-en un, ou attendez leur fin.'; end if;
  insert into transferts(id, de, contenu) values (p_id, auth.uid(), p_contenu) returning expire_le into v_exp;
  return jsonb_build_object('id', p_id, 'expire', v_exp);
end $$;

-- Ouvrir : le premier soignant qui ouvre est le seul à pouvoir rouvrir
create or replace function public.trf_lire(p_id text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare t transferts; n text;
begin
  if not public.soignant_ok() then raise exception 'Réservé aux soignants vérifiés'; end if;
  select * into t from transferts where id = p_id and expire_le > now() for update;
  if not found then raise exception 'Ce dossier n''est plus disponible : il a expiré ou il a été annulé'; end if;
  if t.de <> auth.uid() then
    if t.ouvert_par is not null and t.ouvert_par <> auth.uid() then
      raise exception 'Ce dossier a déjà été ouvert par un autre soignant. Demandez un nouvel envoi.'; end if;
    if t.ouvert_le is null then
      update transferts set ouvert_par = auth.uid(), ouvert_le = now() where id = p_id;
    end if;
  end if;
  select trim(coalesce(prenom, '') || ' ' || coalesce(nom, '')) into n from profiles where id = t.de;
  return jsonb_build_object('contenu', t.contenu, 'cree', t.cree_le, 'expire', t.expire_le, 'de', n, 'moi', t.de = auth.uid());
end $$;

-- Mes envois : ouvert ou non, et par qui
create or replace function public.trf_mes() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'cree', t.cree_le, 'expire', t.expire_le, 'ouvert', t.ouvert_le,
    'par', case when t.ouvert_le is null then null else coalesce(nullif(trim(coalesce(p.prenom, '') || ' ' || coalesce(p.nom, '')), ''), 'un soignant') end)
    order by t.cree_le desc), '[]'::jsonb)
  from transferts t left join profiles p on p.id = t.ouvert_par
  where t.de = auth.uid() and t.expire_le > now() $$;

create or replace function public.trf_annuler(p_id text) returns void
language sql security definer set search_path = public as $$
  delete from transferts where id = p_id and de = auth.uid() $$;

do $$ declare f text; begin
  foreach f in array array['trf_creer(text,text)', 'trf_lire(text)', 'trf_mes()', 'trf_annuler(text)'] loop
    execute 'revoke all on function public.' || f || ' from public, anon';
    execute 'grant execute on function public.' || f || ' to authenticated';
  end loop;
end $$;

-- Effacement automatique chaque nuit, si l'extension pg_cron est activée (sinon l'effacement se fait à l'envoi suivant)
do $$ begin
  if exists(select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('loktara_transferts', '17 3 * * *', 'delete from public.transferts where expire_le < now()');
  end if;
exception when others then raise notice 'pg_cron non utilisé : %', sqlerrm;
end $$;

-- Espace privé pour les photos et PDF des dossiers (déjà présent si supabase_v4.sql a été exécuté).
-- Chaque compte n'atteint que son propre répertoire ; les fichiers y arrivent chiffrés.
do $$ declare r record; begin
  if to_regclass('storage.buckets') is null then return; end if;
  insert into storage.buckets (id, name, public, file_size_limit) values ('cours', 'cours', false, 52428800) on conflict (id) do nothing;
  for r in select * from (values ('cours_lecture_proprio', 'select', 'using'), ('cours_ajout_proprio', 'insert', 'with check'),
                                 ('cours_modif_proprio', 'update', 'using'), ('cours_suppr_proprio', 'delete', 'using')) v(nom, act, cl) loop
    if not exists(select 1 from pg_policies where schemaname = 'storage' and tablename = 'objects' and policyname = r.nom) then
      execute format('create policy %I on storage.objects for %s to authenticated %s (bucket_id = ''cours'' and (storage.foldername(name))[1] = auth.uid()::text)', r.nom, r.act, r.cl);
    end if;
  end loop;
exception when insufficient_privilege then raise notice 'Stockage : exécuter supabase_v4.sql (%)', sqlerrm;
end $$;

-- Vérification : doit afficher « true, true, true »
select to_regclass('public.transferts') is not null as table_ok,
       not has_table_privilege('authenticated', 'public.transferts', 'select') as table_fermee,
       has_function_privilege('authenticated', 'public.trf_creer(text,text)', 'execute')
         and not has_function_privilege('anon', 'public.trf_lire(text)', 'execute') as fonctions_ok;
