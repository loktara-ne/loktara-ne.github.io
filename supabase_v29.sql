-- Loktara : photos dans les demandes d'avis (v29)
-- À coller une seule fois dans Supabase, SQL Editor, puis Run. Peut être relancé sans risque.
-- Les photos arrivent déjà masquées et sans métadonnées (nettoyées sur le téléphone).
-- Comme les avis, elles ne portent aucun nom ni identifiant de compte. Elles sont effacées au bout de 8 jours.

create table if not exists public.avis_photos (
  id text primary key check (id ~ '^ph-[a-z0-9]{10,40}$'),
  avis_id text not null references public.avis(id) on delete cascade,
  cree_le timestamptz not null default now(),
  image text not null check (length(image) between 100 and 1000000 and image like 'data:image/jpeg;base64,%')
);
create index if not exists avis_photos_avis on public.avis_photos(avis_id, cree_le);
create index if not exists avis_photos_date on public.avis_photos(cree_le);
alter table public.avis_photos enable row level security;
revoke all on public.avis_photos from public, anon, authenticated;

-- La fiche d'un avis annonce ses photos (leurs numéros seulement, pas les images)
create or replace function public.avis_json(a public.avis) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('id', a.id, 'groupe', a.groupe, 'specialite', a.specialite, 'cree_le', a.cree_le,
    'nb_rep', a.nb_rep, 'contenu', a.contenu,
    'photos', coalesce((select jsonb_agg(f.id order by f.cree_le, f.id) from public.avis_photos f where f.avis_id = a.id), '[]'::jsonb),
    'reponses', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'cree_le', r.cree_le, 'p', left(r.ticket_hash, 10),
       'par_demandeur', r.par_demandeur, 'role', r.role, 'contenu', r.contenu) order by r.cree_le)
       from public.avis_reponses r where r.avis_id = a.id), '[]'::jsonb)) $$;

create or replace function public.avis_purge() returns void
language sql security definer set search_path = public as $$
  delete from public.avis where cree_le < now() - interval '15 days';
  delete from public.avis_photos where cree_le < now() - interval '8 days';
  delete from public.avis_quota where jour < current_date - 2; $$;

-- Le service est-il installé, et ai-je le droit de demander un avis ?
create or replace function public.avis_photo_pret() returns boolean
language sql stable security definer set search_path = public as $$ select public.avis_groupe() is not null $$;

-- Joindre : seulement l'auteur de la demande, reconnu par son ticket secret
create or replace function public.avis_photo_ajouter(p_avis text, p_ticket text, p_id text, p_image text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare a public.avis;
begin
  if public.avis_groupe() is null then raise exception 'Accès à l''option Avis non autorisé'; end if;
  select * into a from public.avis where id = p_avis and ticket_hash = public.avis_h(p_ticket) for update;
  if not found or not public.avis_visible(a) then raise exception 'Cette demande n''est plus ouverte'; end if;
  if (select count(*) from public.avis_photos where avis_id = a.id) >= 4 then raise exception '4 photos au plus par demande'; end if;
  if coalesce(p_image, '') !~ '^data:image/jpeg;base64,[A-Za-z0-9+/]+=*$' or length(p_image) > 1000000 then raise exception 'Photo invalide ou trop lourde'; end if;
  insert into public.avis_photos(id, avis_id, image) values (p_id, a.id, p_image);
  return public.avis_json(a);
end $$;

-- Voir : les soignants de la spécialité sollicitée tant que la demande est ouverte, et l'auteur
create or replace function public.avis_photo_lire(p_id text, p_ticket text default null) returns text
language plpgsql stable security definer set search_path = public as $$
declare f public.avis_photos; a public.avis;
begin
  if auth.uid() is null then raise exception 'Connexion nécessaire'; end if;
  select * into f from public.avis_photos where id = p_id;
  if not found then raise exception 'Photo effacée'; end if;
  select * into a from public.avis where id = f.avis_id;
  if (p_ticket is not null and a.ticket_hash = public.avis_h(p_ticket))
     or (a.specialite = public.avis_repondant() and public.avis_visible(a)) then return f.image; end if;
  raise exception 'Photo réservée aux spécialistes sollicités';
end $$;

create or replace function public.avis_photo_retirer(p_id text, p_ticket text) returns void
language sql security definer set search_path = public as $$
  delete from public.avis_photos f using public.avis a
   where f.id = p_id and a.id = f.avis_id and a.ticket_hash = public.avis_h(p_ticket) and auth.uid() is not null $$;

do $$ declare f text; begin
  foreach f in array array['avis_photo_pret()', 'avis_photo_ajouter(text,text,text,text)', 'avis_photo_lire(text,text)', 'avis_photo_retirer(text,text)'] loop
    execute 'revoke all on function public.' || f || ' from public, anon';
    execute 'grant execute on function public.' || f || ' to authenticated';
  end loop;
  foreach f in array array['avis_json(public.avis)', 'avis_purge()'] loop
    execute 'revoke all on function public.' || f || ' from public, anon, authenticated';
  end loop;
end $$;

-- Effacement chaque nuit, si l'extension pg_cron est activée (sinon il se fait à l'ouverture des avis)
do $$ begin
  if exists(select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('loktara_avis_photos', '23 3 * * *', 'select public.avis_purge()');
  end if;
exception when others then raise notice 'pg_cron non utilisé : %', sqlerrm;
end $$;

-- Vérification : doit afficher « true, true, true »
select to_regclass('public.avis_photos') is not null
         and not has_table_privilege('authenticated', 'public.avis_photos', 'select') as table_fermee,
       has_function_privilege('authenticated', 'public.avis_photo_ajouter(text,text,text,text)', 'execute')
         and not has_function_privilege('anon', 'public.avis_photo_lire(text,text)', 'execute') as fonctions_ok,
       not exists(select 1 from information_schema.columns where table_schema = 'public' and table_name = 'avis_photos'
                  and column_name ~ 'user|email|nom|ticket') as anonyme_ok;
